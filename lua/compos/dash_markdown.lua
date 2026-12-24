-- Interactive native Markdown renderer for the Overview AI Dashboard.
-- Turns Workspace Dashboard/dashboard.md into a scrollable, foldable, clickable
-- Palantir-Obsidian cockpit buffer with aligned tables / responsive cards, KPI
-- strips, callouts, progress bars, inline links (web + workspace files), and
-- safe workspace-contained inline Retina images via compos.media.
local uv = vim.uv
local text = require('compos.view_text')
local files = require('compos.files')
local tasks = require('compos.tasks')
local checklist = require('compos.checklist')
local designer = require('compos.designer')
local M = {}

local MAX_AUTO_IMAGES = 6

local function present(v)
  return type(v) == 'string' and v:find('%S') ~= nil
end

local function percent_decode(s)
  return (
    s:gsub('%%(%x%x)', function(hex)
      local b = tonumber(hex, 16)
      if not b or b == 0 or b == 10 or b == 13 then
        return '%' .. hex
      end
      return string.char(b)
    end)
  )
end

local function is_raster(path)
  if type(path) ~= 'string' then
    return false
  end
  local ext = (path:match('%.(%w+)$') or ''):lower()
  return ext == 'png' or ext == 'jpg' or ext == 'jpeg'
end

local function resolve_local_target(group, base_dir, raw)
  if type(raw) ~= 'string' or not group then
    return nil
  end
  local clean = vim.trim(raw):gsub('^<', ''):gsub('>$', '')
  clean = clean:gsub('#.*$', ''):gsub('%?.*$', '')
  if
    clean == ''
    or clean == 'null'
    or clean:find('://', 1, true)
    or clean:find('[%c]')
    or clean:find('\\', 1, true)
    or clean:match('^%a:[/\\]')
  then
    return nil
  end
  clean = percent_decode(clean)
  if clean:find('[%c]') then
    return nil
  end
  local roots = designer.roots(group)
  if #roots == 0 then
    return nil
  end
  local candidates = {}
  if clean:sub(1, 1) == '/' then
    candidates[#candidates + 1] = clean
  else
    if present(base_dir) then
      candidates[#candidates + 1] = vim.fs.normalize(vim.fs.joinpath(base_dir, clean))
    end
    for _, rg in ipairs(roots) do
      candidates[#candidates + 1] = vim.fs.normalize(vim.fs.joinpath(rg.dir, clean))
    end
  end
  for _, cand in ipairs(candidates) do
    for _, rg in ipairs(roots) do
      local resolved = files.resolve(rg, cand)
      if resolved and resolved == cand then
        local st = uv.fs_lstat(resolved)
        if st and st.type == 'file' and uv.fs_realpath(resolved) == resolved then
          return resolved, is_raster(resolved)
        end
      end
    end
  end
  return nil
end

local function validate_web_url(raw)
  if type(raw) ~= 'string' then
    return nil
  end
  local target = vim.trim(raw):gsub('^<', ''):gsub('>$', '')
  if #target > 2048 or not tasks.public_link(target) then
    return nil
  end
  local host = target:match('^https://([^/?#]+)')
  return target, host:gsub('^www%.', '')
end

-- Logical blocks can span multiple display rows. Keep the original source
-- range shared unless a particular row has click targets. Frame:wrap clips
-- each mark to the rendered bytes, including wrapping, indentation and UTF-8.
-- Convert its temporary link object to an OSC-8 URL before Frame:paint.
local function record(f, first, section, kind, source, meta)
  if first > #f.lines then
    return
  end
  local block = meta or {}
  block.first, block.last = first, #f.lines
  block.section, block.kind, block.source = section, kind, source
  block.last_source = block.last_source or source
  for row = first, block.last do
    local hits
    for _, span in ipairs(f.spans[row]) do
      local link = span[4]
      if type(link) == 'table' then
        hits = hits or {}
        hits[#hits + 1] = { first = span[1], last = span[2], link = link }
        span[4] = link.url
      end
    end
    local extra = f.md_rows[row]
    if hits then
      extra = extra or {}
      extra.hits = hits
    end
    f.md_rows[row] = extra and vim.tbl_extend('force', block, extra) or block
  end
end

-- Parse inline Markdown links, bold, italic, and code spans into plain display
-- text + byte-offset highlight/OSC-8 marks + extracted clickable links.
local function parse_inline(line, group, base_dir)
  local s = (line or ''):gsub('\t', '  ')
  local out, marks, links = {}, {}, {}
  local pos, size = 1, 0
  local n = #s

  local function emit_plain(chunk)
    if chunk ~= '' then
      out[#out + 1] = chunk
      size = size + #chunk
    end
  end

  local function emit_marked(chunk, face, link)
    if chunk ~= '' then
      marks[#marks + 1] = { size, size + #chunk, face, link }
      out[#out + 1] = chunk
      size = size + #chunk
    end
  end

  while pos <= n do
    local ch = s:sub(pos, pos)
    if ch == '`' then
      local ticks = s:match('^`+', pos)
      local close = s:find(ticks, pos + #ticks, true)
      if close then
        emit_marked(s:sub(pos + #ticks, close - 1), 'Code')
        pos = close + #ticks
      else
        emit_plain(ticks)
        pos = pos + #ticks
      end
    elseif ch == '*' and s:sub(pos, pos + 1) == '**' then
      local close = s:find('**', pos + 2, true)
      if close and close > pos + 2 then
        emit_marked(s:sub(pos + 2, close - 1), 'Title')
        pos = close + 2
      else
        emit_plain('**')
        pos = pos + 2
      end
    elseif ch == '*' and pos < n and s:sub(pos + 1, pos + 1) ~= ' ' then
      local close = s:find('*', pos + 1, true)
      if close and close > pos + 1 and s:sub(close - 1, close - 1) ~= ' ' then
        emit_marked(s:sub(pos + 1, close - 1), 'Violet')
        pos = close + 1
      else
        emit_plain('*')
        pos = pos + 1
      end
    elseif ch == '[' then
      local close_b = s:find(']', pos + 1, true)
      if close_b and s:sub(close_b + 1, close_b + 1) == '(' then
        local close_p = s:find(')', close_b + 2, true)
        if close_p then
          local label = s:sub(pos + 1, close_b - 1)
          local raw_dst = s:sub(close_b + 2, close_p - 1)
          local url, host = validate_web_url(raw_dst)
          if raw_dst:match('^#.+') and #raw_dst <= 2048 and not raw_dst:find('[%c]') then
            local anchor = vim.uri_decode(raw_dst:sub(2))
            if not anchor:find('[%c]') then
              local title = label ~= '' and label or anchor
              links[#links + 1] = { anchor = anchor, title = title }
              emit_marked(title .. ' ↓', 'Link', links[#links])
            else
              emit_plain(label)
            end
          elseif url then
            local disp = (label ~= '' and label or host) .. ' ↗ ' .. host
            links[#links + 1] = { title = label ~= '' and label or host, url = url, host = host }
            emit_marked(disp, 'Link', links[#links])
          else
            local lpath, img = resolve_local_target(group, base_dir, raw_dst)
            if lpath then
              local disp = (label ~= '' and label or vim.fs.basename(lpath)) .. (img and ' ▧' or ' ↗')
              links[#links + 1] = {
                title = label ~= '' and label or vim.fs.basename(lpath),
                path = lpath,
                line = tonumber(raw_dst:match('#L([1-9]%d*)$') or ''),
                is_image = img,
              }
              emit_marked(disp, img and 'Bridge' or 'Cyan', links[#links])
            else
              emit_plain(label)
            end
          end
          pos = close_p + 1
        else
          emit_plain('[')
          pos = pos + 1
        end
      else
        emit_plain('[')
        pos = pos + 1
      end
    else
      local nxt = s:find('[`*%[]', pos + 1)
      if nxt then
        emit_plain(s:sub(pos, nxt - 1))
        pos = nxt
      else
        emit_plain(s:sub(pos))
        break
      end
    end
  end

  return table.concat(out), marks, links
end

local function attach_links_entry(f, first_line, links, label)
  if type(links) ~= 'table' or #links == 0 then
    return
  end
  local entry = {
    kind = 'md_link',
    id = ('link:%d:%s'):format(first_line, links[1].url or links[1].path or links[1].anchor or ''),
    label = label or links[1].title or 'Open link',
    links = links,
    line = first_line,
    last = #f.lines,
  }
  f.entries[#f.entries + 1] = entry
end

local function wrap_inline(f, line, face, indent, group, base_dir)
  local first = #f.lines + 1
  local plain, marks, links = parse_inline(line, group, base_dir)
  f:wrap(plain, face, indent, marks)
  attach_links_entry(f, first, links, plain)
  return links, plain
end

local function status_badge(val)
  local s = (val or ''):lower()
  if s == '' then
    return nil, nil
  end
  if
    s:find('blocked', 1, true)
    or s:find('blocker', 1, true)
    or s:find('failed', 1, true)
    or s:find('rejected', 1, true)
    or s:find('overdue', 1, true)
    or s:find('denied', 1, true)
    or s:find('below', 1, true)
  then
    return '! ' .. val, 'Error'
  end
  if
    s:find('verify', 1, true)
    or s:find('review', 1, true)
    or s:find('draft', 1, true)
    or s:find('pilot', 1, true)
    or s:find('exploratory', 1, true)
    or s:find('pending', 1, true)
    or s:find('stretch', 1, true)
    or s:find('stale', 1, true)
  then
    return '◐ ' .. val, 'Warn'
  end
  if
    s:find('confirmed', 1, true)
    or s:find('verified', 1, true)
    or s:find('accepted', 1, true)
    or s:find('receipt', 1, true)
    or s:find('done', 1, true)
    or s:find('ready', 1, true)
    or s:find('offer', 1, true)
    or s:find('closest', 1, true)
  then
    return '✓ ' .. val, 'Mint'
  end
  if
    s:find('submitted', 1, true)
    or s:find('working', 1, true)
    or s:find('active', 1, true)
    or s:find('interview', 1, true)
    or s:find('scheduled', 1, true)
    or s:find('round', 1, true)
  then
    return '● ' .. val, 'Cyan'
  end
  return '○ ' .. val, 'Dim'
end

local function is_numeric_cell(s)
  local t = vim.trim(s or '')
  return t ~= '' and t:match('^[%+%-−]?[%d,%.%%/$€₹]+$') ~= nil
end

local function split_table_row(line)
  local body = line and line:match('^%s*|(.*)|%s*$')
  if not body or body:find('\\|', 1, true) then
    return nil
  end
  local raw = vim.split(body, '|', { plain = true, trimempty = false })
  local out = {}
  for _, cell in ipairs(raw) do
    out[#out + 1] = vim.trim(cell)
  end
  return out
end

local function parse_table(lines, start_idx, filter, state)
  local header = split_table_row(lines[start_idx])
  local divider = split_table_row(lines[start_idx + 1])
  if not header or #header < 2 or not divider or #divider ~= #header then
    return nil
  end
  for _, part in ipairs(divider) do
    if not part:match('^:?%-+:?$') then
      return nil
    end
  end
  local rows = {}
  local all = filter == '' or lines[start_idx]:lower():find(filter, 1, true)
  local match = state and present(state.match) and state.match:lower()
  local i = start_idx + 2
  while i <= #lines do
    local r = split_table_row(lines[i])
    if not r or #r ~= #header then
      break
    end
    if
      (all or lines[i]:lower():find(filter, 1, true)) and (not match or lines[i]:lower():find(match, 1, true))
    then
      r.source = i
      rows[#rows + 1] = r
    end
    i = i + 1
  end
  if i == start_idx + 2 then
    return nil
  end
  return {
    header = header,
    raw = lines[start_idx],
    source = start_idx,
    rows = rows,
    last = i - 1,
    state = state,
  }
end

local function pad_cell(s, w, right)
  local dw = text.width(s)
  local extra = math.max(0, w - dw)
  if right then
    return string.rep(' ', extra) .. s
  end
  return s .. string.rep(' ', extra)
end

-- A single-line cell has a byte offset determined by the table layout.
local function cell_marks(f, cell, offset)
  local row = #f.lines
  for _, mark in ipairs(cell.marks) do
    local a, b = offset + mark[1], offset + mark[2]
    if b <= #f.lines[row] then
      table.insert(f.spans[row], { a, b, 'Compos' .. mark[3], mark[4] })
    end
  end
end

-- Track the actual byte ranges of the displayed runs, not their widths in
-- screen cells. Adjacent label and value runs belong to the same column.
local function table_line(f, runs)
  f:line(runs)
  local row, offset, cells = #f.lines, #f.pad, {}
  for _, run in ipairs(runs) do
    local stop = math.min(#f.lines[row], offset + #(type(run) == 'table' and run[1] or run))
    if type(run) == 'table' and run.column and stop > offset then
      local prev = cells[#cells]
      if prev and prev.column == run.column and prev.last == offset then
        prev.last = stop
      else
        cells[#cells + 1] = { first = offset, last = stop, column = run.column }
      end
      if run.cell then
        cell_marks(f, run.cell, offset + (run.shift or 0))
      end
    end
    offset = stop
  end
  f.md_rows[row] = { cells = cells }
end

local function wrap_cell(f, cell, prefix, face, indent, column)
  local first = #f.lines + 1
  local shifted = {}
  for _, m in ipairs(cell.marks) do
    shifted[#shifted + 1] = { m[1] + #prefix, m[2] + #prefix, m[3], m[4] }
  end
  f:wrap(prefix .. cell.plain, face, indent, shifted)
  for row = first, #f.lines do
    if #f.lines[row] > #f.pad then
      f.md_rows[row] = { cells = { { first = #f.pad, last = #f.lines[row], column = column } } }
    end
  end
end

local function sort_key(value)
  local body = vim.trim(value):lower()
  local number =
    tonumber((body:gsub('^%$', ''):gsub('^€', ''):gsub('^₹', ''):gsub(',', ''):gsub('%%$', '')))
  if number and number == number then
    return 1, number
  end
  local y, m, d, rest = body:match('^(%d%d%d%d)[/-](%d%d?)[/-](%d%d?)(.*)$')
  if y and tonumber(m) <= 12 and tonumber(d) <= 31 then
    return 2, ('%s-%02d-%02d%s'):format(y, tonumber(m), tonumber(d), rest)
  end
  return 3, body
end

local function sort_rows(rows, state)
  if not state or not rows[1] or not rows[1].cells[state.sort] then
    return
  end
  for _, row in ipairs(rows) do
    row.rank, row.order = sort_key(row.cells[state.sort].plain)
  end
  table.sort(rows, function(a, b)
    if a.rank ~= b.rank then
      return a.rank < b.rank
    end
    if a.order == b.order then
      return a.source < b.source
    end
    if state.descending then
      return a.order > b.order
    end
    return a.order < b.order
  end)
end

local function render_table(f, tbl, group, base_dir, section)
  if #tbl.rows == 0 and not tbl.state then
    return
  end
  local ncols = #tbl.header
  local parsed_rows = {}
  local widths = {}
  local numeric_col = {}
  for c = 1, ncols do
    widths[c] = text.width(tbl.header[c])
    numeric_col[c] = true
  end
  for r_idx, row in ipairs(tbl.rows) do
    local prow = { cells = {}, links = {}, source = row.source }
    for c = 1, ncols do
      local plain, marks, links = parse_inline(row[c], group, base_dir)
      prow.cells[c] = { plain = plain, marks = marks, raw = row[c] }
      for _, l in ipairs(links) do
        prow.links[#prow.links + 1] = l
      end
      widths[c] = math.max(widths[c], text.width(plain))
      if not is_numeric_cell(plain) then
        numeric_col[c] = false
      end
    end
    parsed_rows[r_idx] = prow
  end

  sort_rows(parsed_rows, tbl.state)
  local total_w = 2 + (ncols - 1) * 3
  for c = 1, ncols do
    total_w = total_w + widths[c]
  end

  local compact = total_w <= f.width
  local first_header = #f.lines + 1
  local head_runs, sep_parts = { ' ' }, {}
  for c = 1, ncols do
    if c > 1 then
      head_runs[#head_runs + 1] = { compact and ' │ ' or ' · ', 'Rule' }
    end
    local title = compact and pad_cell(tbl.header[c], widths[c], numeric_col[c]) or tbl.header[c]
    head_runs[#head_runs + 1] = { title, 'Section', column = c }
    if compact then
      sep_parts[#sep_parts + 1] = string.rep('─', widths[c])
    end
  end
  table_line(f, head_runs)
  if compact then
    f:line({ { ' ' .. table.concat(sep_parts, '─┼─'), 'Rule' } })
  end
  if #parsed_rows == 0 then
    f:wrap('No matching rows · clear table filter', 'Muted')
  end
  record(
    f,
    first_header,
    section,
    'table',
    tbl.source,
    { last_source = tbl.last, header = tbl.raw, table_start = tbl.source }
  )

  if compact then
    for _, prow in ipairs(parsed_rows) do
      local first = #f.lines + 1
      local is_total = prow.cells[1].plain:lower():match('^total%f[%A]') ~= nil
      local runs = { ' ' }
      for c = 1, ncols do
        if c > 1 then
          runs[#runs + 1] = { ' │ ', 'Rule' }
        end
        local cell = prow.cells[c]
        local face
        if is_total then
          face = numeric_col[c] and 'Mint' or 'Title'
        elseif c == 1 then
          face = 'Title'
        elseif numeric_col[c] then
          face = 'Cyan'
        elseif #cell.marks > 0 then
          face = cell.marks[1][3]
        end
        local display = pad_cell(cell.plain, widths[c], numeric_col[c])
        runs[#runs + 1] =
          { display, face, column = c, cell = cell, shift = numeric_col[c] and #display - #cell.plain or 0 }
      end
      table_line(f, runs)
      attach_links_entry(f, first, prow.links, prow.cells[1].plain)
      record(f, first, section, 'row', prow.source, { header = tbl.raw, table_start = tbl.source })
    end
    return
  end

  -- Wide prose / multi-field tables: crisp structured Palantir cards.
  local status_col
  for c = 2, ncols do
    local hl = tbl.header[c]:lower()
    if hl:find('status', 1, true) or hl:find('stage', 1, true) or hl:find('fit', 1, true) then
      status_col = c
      break
    end
  end
  for r_idx, prow in ipairs(parsed_rows) do
    if r_idx > 1 then
      f:line({ { '  ' .. string.rep('·', math.min(f.width - 4, 24)), 'Rule' } })
    end
    local first = #f.lines + 1
    local title_cell = prow.cells[1]
    local badge_txt, badge_face
    if status_col and present(prow.cells[status_col].plain) then
      local full_status = prow.cells[status_col].plain
      local segments = vim.split(full_status, ' · ', { plain = true, trimempty = true })
      local chosen = segments[1] or full_status
      for _, seg in ipairs(segments) do
        local sl = seg:lower()
        if
          sl:find('blocked', 1, true)
          or sl:find('verify', 1, true)
          or sl:find('draft', 1, true)
          or sl:find('receipt', 1, true)
          or sl:find('confirmed', 1, true)
          or sl:find('interview', 1, true)
          or sl:find('offer', 1, true)
          or sl:find('submitted', 1, true)
        then
          chosen = seg
          break
        end
      end
      badge_txt, badge_face = status_badge(text.fit(chosen, math.max(12, math.floor(f.width * 0.34))))
    end
    local lead_w = f.width - (badge_txt and (text.width(badge_txt) + 3) or 0)
    if badge_txt and text.width(title_cell.plain) <= lead_w then
      local right_pad = math.max(1, f.width - 2 - text.width(title_cell.plain) - text.width(badge_txt))
      local runs = {
        { '▸ ', badge_face or 'Cyan' },
        {
          title_cell.plain,
          #title_cell.marks > 0 and title_cell.marks[1][3] or 'Title',
          column = 1,
          cell = title_cell,
        },
        string.rep(' ', right_pad),
        { badge_txt, badge_face, column = status_col },
      }
      table_line(f, runs)
    else
      wrap_cell(f, title_cell, '▸ ', 'Title', '', 1)
      if badge_txt then
        table_line(f, { { '  ' .. badge_txt, badge_face, column = status_col } })
      end
    end

    -- Group compact short fields onto one metadata bar, wrap longer fields cleanly.
    local meta_parts, long_fields = {}, {}
    for c = 2, ncols do
      local val = prow.cells[c].plain
      if present(val) and val:lower() ~= 'unverified' then
        if
          text.width(tbl.header[c]) + text.width(val) + 4 <= math.min(44, f.width)
          and #prow.cells[c].marks == 0
        then
          meta_parts[#meta_parts + 1] = { tbl.header[c], val, c }
        else
          long_fields[#long_fields + 1] = { tbl.header[c], prow.cells[c], c }
        end
      end
    end
    if #meta_parts > 0 then
      local line_runs, used = { '  ' }, 2
      for idx, mp in ipairs(meta_parts) do
        local label = mp[1] .. ': '
        local val = mp[2]
        local chunk_w = text.width(label) + text.width(val) + (idx > 1 and 3 or 0)
        if used > 2 and used + chunk_w > f.width then
          table_line(f, line_runs)
          line_runs, used = { '  ' }, 2
        elseif idx > 1 then
          line_runs[#line_runs + 1] = { ' · ', 'Rule' }
          used = used + 3
        end
        line_runs[#line_runs + 1] = { label, 'Muted', column = mp[3] }
        line_runs[#line_runs + 1] =
          { val, mp[3] == status_col and (badge_face or 'Cyan') or 'Cyan', column = mp[3] }
        used = used + text.width(label) + text.width(val)
      end
      if #line_runs > 1 then
        table_line(f, line_runs)
      end
    end
    for _, lf in ipairs(long_fields) do
      wrap_cell(f, lf[2], lf[1]:gsub('\t', '  ') .. ': ', 'Dim', '  ', lf[3])
    end
    attach_links_entry(f, first, prow.links, title_cell.plain)
    record(f, first, section, 'row', prow.source, { header = tbl.raw, table_start = tbl.source })
  end
end

local function emit_progress_bar(f, pct, label)
  pct = math.max(0, math.min(100, pct))
  local slots = math.min(24, math.max(10, math.floor((f.width - 18) * 0.4)))
  local filled = math.floor(slots * (pct / 100) + 0.5)
  local face = pct >= 70 and 'Mint' or pct >= 35 and 'Warn' or 'Error'
  local runs = {
    '  ',
    { string.rep('█', filled), face },
    { string.rep('░', slots - filled), 'Rule' },
    { ('  %.1f%%'):format(pct), face },
  }
  if present(label) then
    runs[#runs + 1] = { '  ' .. label, 'Muted' }
  end
  f:line(runs)
end

local function detect_progress_pct(line)
  local pct = line:match('(%d+%.?%d*)%%')
  if not pct then
    return nil
  end
  local n = tonumber(pct)
  if not n or n < 0 or n > 100 then
    return nil
  end
  if
    line:find('/', 1, true)
    or line:lower():find('confidence', 1, true)
    or line:lower():find('verified', 1, true)
  then
    return n
  end
  return nil
end

local function reserve_inline_image(f, s, slot, path, height)
  local ok_media, media = pcall(require, 'compos.media')
  if not ok_media or not media.available() or not media.check(path) then
    return false
  end
  local desc = {
    slot = slot,
    path = path,
    top = #f.lines + 1,
    height = height,
  }
  f.figures = f.figures or {}
  f.figures[#f.figures + 1] = desc
  if not f.figure then
    f.figure = desc
  end
  for _ = 1, height do
    f:line()
  end
  return true
end

local function emit_image_block(f, s, caption, path, auto_expand, img_counter)
  local key = 'img:' .. path
  local expanded_map = s and s.dash_expanded_images or {}
  local hide_all = s and s.dash_hide_images == true
  local open
  if hide_all then
    open = false
  elseif expanded_map[key] ~= nil then
    open = expanded_map[key]
  else
    open = auto_expand and img_counter.shown < MAX_AUTO_IMAGES
  end
  local first = #f.lines + 1
  local title = present(caption) and caption or vim.fs.basename(path)
  local hint = open and 'Enter collapse · gx full' or 'Enter preview · gx open'
  local is_avatar = path:lower():find('/avatars/', 1, true) ~= nil
  local h = is_avatar and 8 or math.max(10, math.min(18, math.floor((f.height or 30) * 0.45)))
  local entry = {
    kind = 'md_image',
    id = key,
    path = path,
    title = title,
    label = title,
    default_open = auto_expand and img_counter.shown < MAX_AUTO_IMAGES,
    links = { { title = title, path = path, is_image = true } },
    line = first,
  }
  f:pair(
    { title, open and 'Title' or 'Cyan' },
    f.width >= 44 and { hint, 'Muted' } or nil,
    entry,
    false,
    { (open and '▾ ▧ ' or '▸ ▧ '), open and 'Mint' or 'Bridge' }
  )
  if open then
    img_counter.shown = img_counter.shown + 1
    local slot = ('md-img-%d'):format(img_counter.shown)
    if not reserve_inline_image(f, s, slot, path, h) then
      f:line({ { '    [image preview unavailable · gx to open externally]', 'Muted' } })
    end
  end
  entry.last = #f.lines
end

local function callout_meta(raw)
  local kind, rest = raw:match('^%[!(%u+)%]%s*(.*)$')
  if not kind then
    return nil, raw
  end
  local map = {
    NOTE = { 'NOTE', 'Cyan' },
    TIP = { 'TIP', 'Mint' },
    IMPORTANT = { 'IMPORTANT', 'Violet' },
    WARNING = { 'WARNING', 'Warn' },
    CAUTION = { 'CAUTION', 'Error' },
  }
  local m = map[kind] or { kind, 'Cyan' }
  return m, rest
end

local function render_kpi_strip(f, kpis, section, start)
  local runs, used = { ' ' }, 1
  local sep = '  │  '
  local sep_w = text.width(sep)
  local function flush(last)
    f:line(runs)
    record(f, #f.lines, section, 'kpi', start, { last_source = last })
    runs, used, start = { ' ' }, 1, last + 1
  end
  local source = start
  for _, k in ipairs(kpis) do
    local val, lbl = k[1], k[2]
    local w = text.width(val) + 1 + text.width(lbl)
    local add = (#runs > 1 and sep_w or 0) + w
    if #runs > 1 and used + add > f.width then
      flush(source - 1)
      add = w
    elseif #runs > 1 then
      runs[#runs + 1] = { sep, 'Rule' }
    end
    runs[#runs + 1] = { val, val == '0' and 'Muted' or 'Mint' }
    runs[#runs + 1] = { ' ' .. lbl, 'Dim' }
    used = used + add
    source = source + 1
  end
  flush(source - 1)
end

-- Parse before filtering. A filtered fence must never turn example links
-- or checkboxes into actions, even inside a list, quotation or HTML comment.
local function literal_rows(body)
  local src = body .. '\n'
  local parser = vim.treesitter.get_string_parser(src, 'markdown', { injections = { markdown = '' } })
  local root = parser:parse()[1]:root()
  local query = vim.treesitter.query.parse(
    'markdown',
    [[
    [(fenced_code_block) (indented_code_block) (html_block) (minus_metadata) (plus_metadata)] @literal
    (fenced_code_block_delimiter) @delimiter
  ]]
  )
  local mask = {}
  for id, node in query:iter_captures(root, src) do
    local first, _, last, col = node:range()
    if col > 0 then
      last = last + 1
    end
    local level = query.captures[id] == 'delimiter' and 'delimiter' or 'code'
    for row = first + 1, last do
      mask[row] = level
    end
  end
  return mask
end

local function literal_mask(s, body, lines)
  local hash = vim.fn.sha256(body)
  if s.md_literals and s.md_literals.hash == hash then
    return s.md_literals.rows
  end
  local ok, rows = pcall(literal_rows, body)
  if not ok then
    -- Older Neovim installations may lack the Markdown grammar.
    rows = {}
    local fence
    for i, line in ipairs(lines) do
      local marker = line:match('^%s*(```+)') or line:match('^%s*(~~~+)')
      if fence then
        if marker and vim.startswith(marker, fence) and vim.trim(line) == marker then
          fence, rows[i] = nil, 'delimiter'
        else
          rows[i] = 'code'
        end
      elseif marker then
        fence, rows[i] = marker, 'delimiter'
      end
    end
  end
  s.md_literals = { hash = hash, rows = rows }
  return rows
end

local function scan(lines, filter, code)
  local sections, checks = {}, {}
  local headings, ends = {}, {}
  local function close_headings(level, last)
    while #headings > 0 and headings[#headings].level >= level do
      ends[table.remove(headings).source] = last
    end
  end
  local current = { first = 1, matches = true, filter = '' }
  local preamble = current
  for i, line in ipairs(lines) do
    if not code[i] and line:match('^##%s+') then
      current.last = i - 1
      local title = vim.trim(line:gsub('^##%s+', ''))
      local show_all = filter == '' or title:lower():find(filter, 1, true)
      current = {
        key = ('sec:%d:%s'):format(#sections + 1, title:lower()),
        title = title,
        first = i + 1,
        filter = show_all and '' or filter,
        matches = show_all,
        count = 0,
        done = 0,
        non_empty = 0,
      }
      sections[#sections + 1] = current
    end
    if not code[i] then
      local hashes = line:match('^(#+)%s+')
      if hashes then
        close_headings(#hashes, i - 1)
        if #hashes >= 3 then
          headings[#headings + 1] = { level = #hashes, source = i }
        end
      end
      checks[i] = checklist.checked(line)
    end
    if current.title and i >= current.first then
      current.matches = current.matches or line:lower():find(filter, 1, true)
      if present(line) then
        current.non_empty = current.non_empty + 1
      end
      local check = checks[i]
      if check ~= nil then
        current.count = current.count + 1
        if check then
          current.done = current.done + 1
        end
      end
    end
  end
  current.last = #lines
  close_headings(0, #lines)
  return preamble,
    sections,
    { lines = lines, code = code, checks = checks, ends = ends, images = { shown = 0 } }
end

local function render_block_lines(f, s, doc, sec)
  local group, base_dir, lines = s.group, doc.base_dir, doc.lines
  local section, filter = sec.title, sec.filter
  local i = sec.first
  while i <= sec.last do
    local line = lines[i]
    local first, source = #f.lines + 1, i
    local kind, meta = 'text', nil
    local visible = filter == '' or line:lower():find(filter, 1, true)
    if doc.code[i] then
      if visible and doc.code[i] == 'code' then
        kind = 'code'
        f:wrap(line, 'Code', '  │ ')
      end
    elseif line:match('^%s*|') then
      local focused = s.md_table and s.md_table.line == i and s.md_table.path == doc.path and s.md_table
      local tbl = parse_table(lines, i, filter, focused)
      if tbl then
        render_table(f, tbl, group, base_dir, section)
        kind, i = nil, tbl.last
      elseif visible then
        wrap_inline(f, line, nil, '', group, base_dir)
      end
    elseif line:match('^#+%s+') then
      kind, meta = 'heading', { last_source = doc.ends[i] }
      if f.lines[#f.lines] ~= '' and #f.lines > 0 then
        f:line()
        first = #f.lines + 1
      end
      local face = line:match('^#%s+') and 'Title' or 'Cyan'
      wrap_inline(f, line:gsub('^#+%s+', ''), face, '', group, base_dir)
    elseif not visible then
      -- Keep original indices. A filtered-out row occupies no display lines.
    elseif line:match('^%s*$') then
      kind = nil
      if f.lines[#f.lines] ~= '' then
        f:line()
      end
    elseif line:match('^%s*[-*_][-*_%s]+$') and #vim.trim(line) >= 3 then
      f:rule()
    elseif line:match('^!%[.-%]%(.-%)%s*$') then
      kind = 'image'
      local alt, dst = line:match('^!%[(.-)%]%((.-)%)%s*$')
      local lpath, img = resolve_local_target(group, base_dir, dst)
      if lpath and img then
        emit_image_block(f, s, alt, lpath, true, doc.images)
      else
        f:wrap('▧ ' .. (present(alt) and alt or dst), 'Muted')
      end
    elseif line:match('^%s*>') then
      kind = 'quote'
      local body = line:gsub('^%s*>%s?', '')
      local badge, rest = callout_meta(body)
      local face = badge and badge[2] or 'Cyan'
      if badge then
        f:line({ { '┃ ', face }, { badge[1], face } })
      end
      if present(rest) then
        wrap_inline(f, rest, badge and 'Title' or 'Dim', '┃ ', group, base_dir)
      end
    elseif line:match('^%s*[-*+]%s+%*%*[^%*]+%*%*%s+%S') then
      -- Pack consecutive short statistics; each visual line keeps its source range.
      local kpis, j = {}, i
      while j <= sec.last and (filter == '' or lines[j]:lower():find(filter, 1, true)) do
        local v, lbl = lines[j]:match('^%s*[-*+]%s+%*%*([^%*]+)%*%*%s+(.+)$')
        if not v or not lbl or #v > 24 or #lbl > 42 or lbl:find('[', 1, true) then
          break
        end
        kpis[#kpis + 1] = { vim.trim(v), vim.trim(lbl) }
        j = j + 1
      end
      if #kpis >= 2 then
        render_kpi_strip(f, kpis, section, source)
        kind, i = nil, j - 1
      else
        kind = 'item'
        wrap_inline(f, line:gsub('^%s*[-*+]%s+', '• '), nil, '  ', group, base_dir)
      end
    elseif doc.checks[i] ~= nil then
      kind = 'check'
      local indent, body = line:match('^(%s*).-%s+%[[xX ]%]%s+(.*)$')
      indent = text.fit('  ' .. indent:gsub('\t', '  '), math.max(0, f.width - 3))
      meta = { checked = doc.checks[i], marker = #f.pad + #indent }
      local glyph = meta.checked and '☑ ' or '☐ '
      wrap_inline(f, glyph .. body, meta.checked and 'Mint' or nil, indent, group, base_dir)
    elseif line:match('^%s*[-*+]%s+') then
      kind = 'item'
      local indent, body = line:match('^(%s*)[-*+]%s+(.*)$')
      local alt, dst, rest = body:match('^%[(.-)%]%((.-)%)(.*)$')
      local lpath, img = resolve_local_target(group, base_dir, dst)
      if lpath and img then
        kind = 'image'
        emit_image_block(f, s, alt, lpath, false, doc.images)
        local note = vim.trim(rest:gsub('^%.%s*', ''))
        if present(note) then
          wrap_inline(f, note, 'Muted', '    ', group, base_dir)
        end
      else
        wrap_inline(f, '• ' .. body, nil, '  ' .. indent, group, base_dir)
      end
    else
      local _, plain = wrap_inline(f, line, nil, '', group, base_dir)
      local pct = detect_progress_pct(plain)
      if pct then
        emit_progress_bar(f, pct)
      end
    end
    if kind then
      record(f, first, section, kind, source, meta)
    end
    i = i + 1
  end
end

function M.render(f, s, body)
  f.md_rows = {}
  if not present(body) then
    f:line({ { 'No Dashboard/dashboard.md yet · Press gD to design this workspace dashboard.', 'Muted' } })
    return
  end
  local md_path = s.dash_info and s.dash_info.md_path
  local filter = present(s.filter) and s.filter:lower() or ''
  local lines = vim.split((body:gsub('\r\n', '\n')), '\n', { plain = true })
  if lines[#lines] == '' then
    lines[#lines] = nil
  end
  local preamble, sections, doc = scan(lines, filter, literal_mask(s, body, lines))
  doc.path = md_path
  doc.base_dir = present(md_path) and vim.fs.dirname(md_path) or ''
  render_block_lines(f, s, doc, preamble)
  local shown_sections = 0
  for _, sec in ipairs(sections) do
    if sec.matches then
      shown_sections = shown_sections + 1
      if f.lines[#f.lines] ~= '' and #f.lines > 0 then
        f:line()
      end
      local is_closed = filter == '' and (s.dash_collapsed or {})[sec.key] == true
      local first = #f.lines + 1
      local sec_entry = {
        kind = 'md_section',
        id = sec.key,
        title = sec.title,
        label = sec.title,
        line = first,
      }
      local right_txt
      if sec.count > 0 then
        right_txt = ('%d/%d done'):format(sec.done, sec.count)
      elseif is_closed then
        right_txt = ('collapsed · %d lines · Enter'):format(sec.non_empty)
      end
      f:pair(
        { sec.title:upper(), 'PanelHeader' },
        right_txt and { right_txt, is_closed and 'Warn' or 'Muted' } or nil,
        sec_entry,
        false,
        { is_closed and '▸ ' or '▾ ', is_closed and 'Warn' or 'Mint' }
      )
      record(f, first, sec.title, 'section', sec.first - 1, { last_source = sec.last })
      f:rule()
      if not is_closed then
        render_block_lines(f, s, doc, sec)
      end
      sec_entry.last = #f.lines
    end
  end

  if filter ~= '' and shown_sections == 0 and #sections > 0 then
    f:line()
    f:line({ { 'No dashboard sections match /' .. s.filter .. ' · Esc to clear filter', 'Warn' } })
  end
end

M.resolve_local_target = resolve_local_target
return M
