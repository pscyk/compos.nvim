-- Interactive native Markdown renderer for the Overview AI Dashboard.
-- Turns Workspace Dashboard/dashboard.md into a scrollable, foldable, clickable
-- Palantir-Obsidian cockpit buffer with aligned tables / responsive cards, KPI
-- strips, callouts, progress bars, inline links (web + workspace files), and
-- safe workspace-contained inline Retina images via compos.media.
local uv = vim.uv
local text = require('compos.view_text')
local files = require('compos.files')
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
  if #target > 2048 or target:find('[%s%c]') then
    return nil
  end
  local host = target:match('^https?://([^/?#]+)')
  if host and host:match('^[%w%.%-:]+$') then
    return target, host:gsub('^www%.', '')
  end
  return nil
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

  local function emit_marked(chunk, face, url)
    if chunk ~= '' then
      marks[#marks + 1] = { size, size + #chunk, face, url }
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
          if url then
            local disp = (label ~= '' and label or host) .. ' ↗ ' .. host
            emit_marked(disp, 'Link', url)
            links[#links + 1] = { title = label ~= '' and label or host, url = url, host = host }
          else
            local lpath, img = resolve_local_target(group, base_dir, raw_dst)
            if lpath then
              local disp = (label ~= '' and label or vim.fs.basename(lpath)) .. (img and ' ▧' or ' ↗')
              emit_marked(disp, img and 'Bridge' or 'Cyan')
              links[#links + 1] = {
                title = label ~= '' and label or vim.fs.basename(lpath),
                path = lpath,
                is_image = img,
              }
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
    id = ('link:%d:%s'):format(first_line, links[1].url or links[1].path or ''),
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

local function parse_table(lines, start_idx)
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
  local i = start_idx + 2
  while i <= #lines do
    local r = split_table_row(lines[i])
    if not r or #r ~= #header then
      break
    end
    rows[#rows + 1] = r
    i = i + 1
  end
  if #rows == 0 then
    return nil
  end
  return { header = header, rows = rows, last = i - 1 }
end

local function pad_cell(s, w, right)
  local dw = text.width(s)
  local extra = math.max(0, w - dw)
  if right then
    return string.rep(' ', extra) .. s
  end
  return s .. string.rep(' ', extra)
end

local function render_table(f, tbl, group, base_dir)
  local ncols = #tbl.header
  local parsed_rows = {}
  local widths = {}
  local numeric_col = {}
  for c = 1, ncols do
    widths[c] = text.width(tbl.header[c])
    numeric_col[c] = true
  end
  for r_idx, row in ipairs(tbl.rows) do
    local prow = { cells = {}, links = {} }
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

  local total_w = 2 + (ncols - 1) * 3
  for c = 1, ncols do
    total_w = total_w + widths[c]
  end

  -- Compact aligned Unicode table when columns naturally fit the pane width.
  if total_w <= f.width then
    local head_runs = { ' ' }
    local sep_parts = {}
    for c = 1, ncols do
      if c > 1 then
        head_runs[#head_runs + 1] = { ' │ ', 'Rule' }
      end
      head_runs[#head_runs + 1] = { pad_cell(tbl.header[c], widths[c], numeric_col[c]), 'Section' }
      sep_parts[#sep_parts + 1] = string.rep('─', widths[c])
    end
    f:line(head_runs)
    f:line({ { ' ' .. table.concat(sep_parts, '─┼─'), 'Rule' } })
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
        runs[#runs + 1] = { pad_cell(cell.plain, widths[c], numeric_col[c]), face }
      end
      f:line(runs)
      attach_links_entry(f, first, prow.links, prow.cells[1].plain)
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
    if badge_txt and text.width(title_cell.plain) <= math.max(16, lead_w - 2) then
      local right_pad = math.max(1, f.width - 2 - text.width(title_cell.plain) - text.width(badge_txt))
      local runs = {
        { '▸ ', badge_face or 'Cyan' },
        { title_cell.plain, #title_cell.marks > 0 and title_cell.marks[1][3] or 'Title' },
        string.rep(' ', right_pad),
        { badge_txt, badge_face },
      }
      f:line(runs)
      -- Re-apply OSC-8 URL mark if column 1 contained a link.
      if #title_cell.marks > 0 and title_cell.marks[1][4] then
        local row_idx = #f.lines
        local offset = #f.pad + #'▸ '
        for _, m in ipairs(title_cell.marks) do
          if m[4] then
            table.insert(f.spans[row_idx], { offset + m[1], offset + m[2], 'Compos' .. m[3], m[4] })
          end
        end
      end
    else
      f:wrap('▸ ' .. title_cell.plain, 'Title', '', title_cell.marks)
      if badge_txt then
        f:line({ { '  ' .. badge_txt, badge_face } })
      end
    end

    -- Group compact short fields onto one metadata bar, wrap longer fields cleanly.
    local meta_parts, long_fields = {}, {}
    for c = 2, ncols do
      local val = prow.cells[c].plain
      if present(val) and val:lower() ~= 'unverified' then
        if text.width(tbl.header[c]) + text.width(val) + 4 <= 44 and #prow.cells[c].marks == 0 then
          meta_parts[#meta_parts + 1] = { tbl.header[c], val, c == status_col }
        else
          long_fields[#long_fields + 1] = { tbl.header[c], prow.cells[c] }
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
          f:line(line_runs)
          line_runs, used = { '  ' }, 2
        elseif idx > 1 then
          line_runs[#line_runs + 1] = { ' · ', 'Rule' }
          used = used + 3
        end
        line_runs[#line_runs + 1] = { label, 'Muted' }
        line_runs[#line_runs + 1] = { val, mp[3] and (badge_face or 'Cyan') or 'Cyan' }
        used = used + text.width(label) + text.width(val)
      end
      if #line_runs > 1 then
        f:line(line_runs)
      end
    end
    for _, lf in ipairs(long_fields) do
      local prefix = lf[1] .. ': '
      local shifted = {}
      for _, m in ipairs(lf[2].marks) do
        shifted[#shifted + 1] = { m[1] + #prefix, m[2] + #prefix, m[3], m[4] }
      end
      f:wrap(prefix .. lf[2].plain, 'Dim', '  ', shifted)
    end
    attach_links_entry(f, first, prow.links, title_cell.plain)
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

local function render_kpi_strip(f, kpis)
  local runs, used = { ' ' }, 1
  local sep = '  │  '
  local sep_w = text.width(sep)
  for _, k in ipairs(kpis) do
    local val, lbl = k[1], k[2]
    local w = text.width(val) + 1 + text.width(lbl)
    local add = (#runs > 1 and sep_w or 0) + w
    if #runs > 1 and used + add > f.width then
      f:line(runs)
      runs, used = { ' ' }, 1
      add = w
    elseif #runs > 1 then
      runs[#runs + 1] = { sep, 'Rule' }
      used = used + sep_w
    end
    local face = val == '0' and 'Muted' or 'Mint'
    runs[#runs + 1] = { val, face }
    runs[#runs + 1] = { ' ' .. lbl, 'Dim' }
    used = used + text.width(val) + 1 + text.width(lbl)
  end
  if #runs > 1 then
    f:line(runs)
  end
end

local function section_matches(sec, needle)
  if needle == '' then
    return true
  end
  if sec.title:lower():find(needle, 1, true) then
    return true
  end
  for _, line in ipairs(sec.lines) do
    if line:lower():find(needle, 1, true) then
      return true
    end
  end
  return false
end

local function render_block_lines(f, s, lines, group, base_dir, img_counter)
  local i, fence = 1, nil
  while i <= #lines do
    local line = lines[i]
    local marker = line:match('^%s*(```+)') or line:match('^%s*(~~~+)')
    if fence then
      if marker and marker:sub(1, #fence) == fence and line:match('^[%s`~]+$') then
        fence = nil
      else
        f:wrap(line, 'Code', '  │ ')
      end
      i = i + 1
    elseif marker then
      fence = marker
      i = i + 1
    elseif line:match('^%s*$') then
      if f.lines[#f.lines] ~= '' then
        f:line()
      end
      i = i + 1
    elseif line:match('^%s*[-*_][-*_%s]+$') and #vim.trim(line) >= 3 then
      f:rule()
      i = i + 1
    elseif line:match('^###+%s+') then
      local htxt = line:gsub('^###+%s+', '')
      if f.lines[#f.lines] ~= '' then
        f:line()
      end
      wrap_inline(f, htxt, 'Cyan', '', group, base_dir)
      i = i + 1
    elseif line:match('^!%[.-%]%(.-%)%s*$') then
      local alt, dst = line:match('^!%[(.-)%]%((.-)%)%s*$')
      local lpath, img = resolve_local_target(group, base_dir, dst)
      if lpath and img then
        emit_image_block(f, s, alt, lpath, true, img_counter)
      else
        f:wrap('▧ ' .. (present(alt) and alt or dst), 'Muted')
      end
      i = i + 1
    elseif line:match('^%s*|') then
      local tbl = parse_table(lines, i)
      if tbl then
        render_table(f, tbl, group, base_dir)
        i = tbl.last + 1
      else
        wrap_inline(f, line, nil, '', group, base_dir)
        i = i + 1
      end
    elseif line:match('^%s*>') then
      local q_lines = {}
      while i <= #lines and lines[i]:match('^%s*>') do
        q_lines[#q_lines + 1] = lines[i]:gsub('^%s*>%s?', '')
        i = i + 1
      end
      local badge, first_rest = callout_meta(q_lines[1] or '')
      local face = badge and badge[2] or 'Cyan'
      if badge then
        f:line({ { '┃ ', face }, { badge[1], face } })
        if present(first_rest) then
          wrap_inline(f, first_rest, 'Title', '┃ ', group, base_dir)
        end
        for qi = 2, #q_lines do
          if present(q_lines[qi]) then
            wrap_inline(f, q_lines[qi], 'Dim', '┃ ', group, base_dir)
          end
        end
      else
        for _, ql in ipairs(q_lines) do
          if present(ql) then
            wrap_inline(f, ql, 'Dim', '┃ ', group, base_dir)
          end
        end
      end
    elseif line:match('^%s*[%-%*]%s+%*%*[^%*]+%*%*%s+%S') then
      -- Consecutive bold-stat KPI bullets -> crisp horizontal Obsidian KPI strip.
      local kpis, j = {}, i
      while j <= #lines do
        local v, lbl = lines[j]:match('^%s*[%-%*]%s+%*%*([^%*]+)%*%*%s+(.+)$')
        if v and lbl and #v <= 24 and #lbl <= 42 then
          kpis[#kpis + 1] = { vim.trim(v), vim.trim(lbl) }
          j = j + 1
        else
          break
        end
      end
      if #kpis >= 2 then
        render_kpi_strip(f, kpis)
        i = j
      else
        wrap_inline(f, line:gsub('^%s*[%-%*]%s+', '• '), nil, '  ', group, base_dir)
        i = i + 1
      end
    elseif line:match('^%s*[%-%*]%s+%[[xX ]%]%s+') then
      local done = line:match('^%s*[%-%*]%s+%[([xX ])%]')
      local body = line:gsub('^%s*[%-%*]%s+%[[xX ]%]%s+', '')
      local checked = done == 'x' or done == 'X'
      wrap_inline(f, (checked and '✓ ' or '○ ') .. body, checked and 'Mint' or nil, '  ', group, base_dir)
      i = i + 1
    elseif line:match('^%s*[%-%*]%s+') then
      -- Check if bullet leads with a local workspace image link like `- [Caption](../Visuals/plot.png). ...`
      local body = line:gsub('^%s*[%-%*]%s+', '')
      local alt, dst, rest = body:match('^%[(.-)%]%((.-)%)(.*)$')
      local lpath, img = alt and dst and resolve_local_target(group, base_dir, dst)
      if lpath and img then
        emit_image_block(f, s, alt, lpath, false, img_counter)
        local note = vim.trim((rest or ''):gsub('^%.%s*', ''))
        if present(note) then
          wrap_inline(f, note, 'Muted', '    ', group, base_dir)
        end
      else
        wrap_inline(f, '• ' .. body, nil, '  ', group, base_dir)
      end
      i = i + 1
    else
      local _, plain = wrap_inline(f, line, nil, '', group, base_dir)
      local pct = detect_progress_pct(plain)
      if pct then
        emit_progress_bar(f, pct)
      end
      i = i + 1
    end
  end
end

function M.render(f, s, body)
  if not present(body) then
    f:line({ { 'No Dashboard/dashboard.md yet · Press gD to design this workspace dashboard.', 'Muted' } })
    return
  end
  local group = s and s.group
  local md_path = s and s.dash_info and s.dash_info.md_path
  local base_dir = present(md_path) and vim.fs.dirname(md_path)
    or (group and (group.dir ~= '' and group.dir or group.home))
    or ''
  local raw_lines = vim.split((body:gsub('\r\n', '\n')), '\n', { plain = true })
  local filter = present(s and s.filter) and s.filter:lower() or ''
  local collapsed = (s and s.dash_collapsed) or {}
  local img_counter = { shown = 0 }

  -- Split document into preamble (above first `##`) + collapsible `##` sections.
  local title_line, preamble, sections = nil, {}, {}
  local current_sec, in_fence = nil, nil
  for _, line in ipairs(raw_lines) do
    local marker = line:match('^%s*(```+)') or line:match('^%s*(~~~+)')
    if in_fence then
      if marker and marker:sub(1, #in_fence) == in_fence and line:match('^[%s`~]+$') then
        in_fence = nil
      end
      if current_sec then
        current_sec.lines[#current_sec.lines + 1] = line
      else
        preamble[#preamble + 1] = line
      end
    elseif marker then
      in_fence = marker
      if current_sec then
        current_sec.lines[#current_sec.lines + 1] = line
      else
        preamble[#preamble + 1] = line
      end
    elseif not title_line and not current_sec and line:match('^#%s+') then
      title_line = vim.trim(line:gsub('^#%s+', ''))
    elseif line:match('^##%s+') then
      local heading = vim.trim(line:gsub('^##%s+', ''))
      local key = ('sec:%d:%s'):format(#sections + 1, heading:lower())
      current_sec = { key = key, title = heading, lines = {} }
      sections[#sections + 1] = current_sec
    elseif current_sec then
      current_sec.lines[#current_sec.lines + 1] = line
    else
      preamble[#preamble + 1] = line
    end
  end

  if present(title_line) then
    f:line({ { title_line, 'Title' } })
  end
  if #preamble > 0 then
    render_block_lines(f, s, preamble, group, base_dir, img_counter)
  end

  local shown_sections = 0
  for _, sec in ipairs(sections) do
    if section_matches(sec, filter) then
      shown_sections = shown_sections + 1
      if f.lines[#f.lines] ~= '' then
        f:line()
      end
      local is_closed = filter == '' and collapsed[sec.key] == true
      local non_empty = 0
      for _, l in ipairs(sec.lines) do
        if present(l) then
          non_empty = non_empty + 1
        end
      end
      local first = #f.lines + 1
      local sec_entry = {
        kind = 'md_section',
        id = sec.key,
        title = sec.title,
        label = sec.title,
        line = first,
      }
      local right_txt = is_closed and ('collapsed · %d lines · Enter'):format(non_empty)
        or (f.width >= 54 and 'Enter/za fold' or nil)
      f:pair(
        { sec.title:upper(), 'PanelHeader' },
        right_txt and { right_txt, is_closed and 'Warn' or 'Muted' } or nil,
        sec_entry,
        false,
        { is_closed and '▸ ' or '▾ ', is_closed and 'Warn' or 'Mint' }
      )
      f:rule()
      if not is_closed then
        local body_lines = sec.lines
        if filter ~= '' and not sec.title:lower():find(filter, 1, true) then
          local kept = {}
          for _, l in ipairs(sec.lines) do
            if l:lower():find(filter, 1, true) or l:match('^###+%s+') or l:match('^%s*|') then
              kept[#kept + 1] = l
            end
          end
          body_lines = kept
        end
        render_block_lines(f, s, body_lines, group, base_dir, img_counter)
      end
      sec_entry.last = #f.lines
    end
  end

  if filter ~= '' and shown_sections == 0 then
    f:line()
    f:line({ { 'No dashboard sections match /' .. s.filter .. ' · Esc to clear filter', 'Warn' } })
  end
end

return M
