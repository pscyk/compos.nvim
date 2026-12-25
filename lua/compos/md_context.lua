-- A Markdown cursor points at the source document, not the last dashboard
-- command above it. Keep this index in the view session, never on disk.
local api = vim.api
local M = {}

function M.surface(s, pane)
  if pane == 'board' then
    return require('compos.overview').is_markdown_mode(s)
      and s.dash_info.md_path
      and s.dash_md
      and s.dash_info.md_path
  elseif pane == 'detail' and s.tab == 'Files' and not s.chat and s.file then
    if require('compos.preview_text').markdown(s.file) then
      return s.file.path
    end
  end
end

function M.active(s, pane)
  local doc = s.md_doc
  if
    doc
    and doc.pane == pane
    and s.group
    and s.group.id == doc.gid
    and doc.path == M.surface(s, pane)
    and s.wins[pane] == doc.win
    and api.nvim_win_is_valid(doc.win)
    and api.nvim_win_get_buf(doc.win) == doc.buf
  then
    return doc
  end
end

function M.at(doc, row)
  local pos = api.nvim_win_get_cursor(doc.win)
  return doc.rows[row or pos[1]], pos[2], row or pos[1]
end

local function index(doc, rows)
  doc.rows, doc.first, doc.targets, doc.headings, doc.unchecked = rows, {}, {}, {}, {}
  local total = 0
  for n = 1, api.nvim_buf_line_count(doc.buf) do
    local item = rows[n]
    if item and item.first == n then
      doc.first[item.source] = n
      doc.targets[#doc.targets + 1] = n
      if item.kind == 'heading' or item.kind == 'section' then
        doc.headings[#doc.headings + 1] = n
      elseif item.kind == 'check' then
        total = total + 1
        if not item.checked then
          doc.unchecked[#doc.unchecked + 1] = n
        end
      end
    end
  end
  doc.total = total
end

function M.goto_row(doc, n, col)
  if not n or not doc.rows[n] then
    return false
  end
  api.nvim_win_set_cursor(doc.win, { n, col or 0 })
  return true
end

-- Capture before painting. Screen rows can move when a table becomes cards,
-- the panel is resized or an agent inserts a paragraph above the cursor.
function M.anchor(s, pane)
  local doc = M.active(s, pane)
  if not doc then
    return
  end
  local item, col, row = M.at(doc)
  if item then
    -- A workspace bookmark must not retain a document's buffers or task list.
    return {
      gid = doc.gid,
      path = doc.path,
      pane = pane,
      source = item.source,
      raw = doc.lines[item.source],
      local_change = doc.local_change,
      col = col,
      offset = row - item.first,
    }
  end
end

local function restore(doc, a)
  if not a or a.path ~= doc.path or a.gid ~= doc.gid then
    return
  end
  local line = a.source
  local raw = a.raw
  if doc.lines[line] ~= raw and not a.local_change then
    -- Only use a unique exact match when a save moved the target.
    local found
    for _, row in ipairs(doc.targets) do
      local i = doc.rows[row].source
      if doc.lines[i] == raw then
        if found then
          return
        end
        found = i
      end
    end
    if not found then
      return
    end
    line = found
  end
  local row = doc.first[line]
  if row then
    local target = math.min(doc.rows[row].last, row + a.offset)
    local pos = api.nvim_win_get_cursor(doc.win)
    if pos[1] ~= target or pos[2] ~= a.col then
      M.goto_row(doc, target, a.col)
    end
  end
end

-- A line number is a hint, never an identity. Reconnect a moved task by a
-- unique quote. A changed checkbox still belongs to its task.
local function fingerprint(line)
  return (vim.trim(line):gsub('^([*+%-]%s+)%[[xX ]%]', '%1[ ]'))
end

local function backlinks(doc, tasks)
  local map, by_text, ambiguous = {}, nil, {}
  local prefix = 'From ' .. doc.name .. ':'
  for _, t in ipairs(tasks or {}) do
    local notes = t.notes or ''
    if t.project == 'tasks' and vim.startswith(notes, prefix) then
      local n = tonumber(notes:sub(#prefix + 1):match('^(%d+)'))
      local quote, second = notes:match('\n\n> ([^\n]*)\n?>? ?([^\n]*)')
      if n and quote then
        local key = fingerprint(quote)
        if
          second
          and quote:match('^%s*|')
          and second:match('^%s*|')
          and not second:match('^%s*|[%s|:%-]+|%s*$')
        then
          key = fingerprint(second)
        end
        if not by_text then
          by_text = {}
          for i, line in ipairs(doc.lines) do
            local id = fingerprint(line)
            if by_text[id] then
              by_text[id] = -1
            else
              by_text[id] = i
            end
          end
        end
        local source = by_text[key]
        if source and source > 0 then
          if map[source] then
            ambiguous[source] = true
          end
          map[source] = t
        elseif source == -1 and doc.lines[n] and fingerprint(doc.lines[n]) == key then
          ambiguous[n] = true
        end
      end
    end
  end
  for n in pairs(ambiguous) do
    map[n] = nil
  end
  return map, ambiguous
end

function M.attach(s, pane, rows, anchor)
  local path = M.surface(s, pane)
  local old = s.md_doc
  if not path or not s.group then
    if old and old.pane == pane then
      require('compos.md_display').clear(old)
      s.md_doc = nil
    end
    return
  end
  local snapshot = pane == 'board' and s.dash_md or s.file.text
  if not snapshot then
    return
  end
  local doc = old
  if
    not doc
    or doc.text ~= snapshot
    or doc.path ~= path
    or doc.gid ~= s.group.id
    or doc.pane ~= pane
    or doc.buf ~= s.buffers[pane]
  then
    if old then
      require('compos.md_display').clear(old)
    end
    local group = require('compos.designer').root_group(s.group, path)
    local rel = group and vim.fs.relpath(group.dir, path) or vim.fs.basename(path)
    doc = {
      path = path,
      name = rel,
      gid = s.group.id,
      pane = pane,
      buf = s.buffers[pane],
      text = snapshot,
      lines = vim.split(snapshot, '\n', { plain = true }),
    }
    if old and old.gid == doc.gid and old.path == path and old.patch then
      doc.patch = old.patch
      doc.patch.conflict = doc.patch.conflict or snapshot ~= old.text
    end
    s.md_doc = doc
  end
  doc.win = s.wins[pane]
  doc.filtered = pane == 'board' and ((s.filter or '') ~= '' or s.md_table ~= nil)
  if pane == 'board' or rows then
    index(doc, rows or {})
  elseif not doc.rows then
    index(doc, require('compos.md_files').index(s.group, path, snapshot))
  end
  if doc.tasks ~= s.tasks or not doc.task_map then
    doc.tasks = s.tasks
    doc.task_map, doc.ambiguous = backlinks(doc, s.tasks)
  end
  if s.workspace_anchor and s.workspace_anchor.pane == pane then
    anchor, s.workspace_anchor = s.workspace_anchor, nil
  end
  restore(doc, anchor)
  require('compos.md_display').update(s, doc, true)
end

function M.jump(doc, list, direction)
  if not list or #list == 0 then
    return false
  end
  local at = api.nvim_win_get_cursor(doc.win)[1]
  if direction > 0 then
    for _, n in ipairs(list) do
      if n > at then
        return M.goto_row(doc, n)
      end
    end
    return M.goto_row(doc, list[1])
  end
  for i = #list, 1, -1 do
    if list[i] < at then
      return M.goto_row(doc, list[i])
    end
  end
  return M.goto_row(doc, list[#list])
end

local function slug(s)
  return vim
    .trim(s)
    :lower()
    :gsub('[%p]', function(c)
      return (c == '_' or c == '-') and c or ''
    end)
    :gsub('%s+', '-')
end

function M.anchor_link(doc, target)
  local seen = {}
  for _, row in ipairs(doc.headings) do
    local item = doc.rows[row]
    local key = slug(doc.lines[item.source]:gsub('^#+%s*', ''))
    local count = seen[key] or 0
    seen[key] = count + 1
    if (count == 0 and key or key .. '-' .. count) == slug(target) then
      return M.goto_row(doc, row)
    end
  end
end

function M.hit(item, col)
  for _, hit in ipairs(item and item.hits or {}) do
    if hit.first <= col and col < hit.last then
      return hit.link
    end
  end
end

function M.links(doc, item)
  local links, seen = {}, {}
  for n = item.first, item.last do
    for _, h in ipairs(doc.rows[n] and doc.rows[n].hits or {}) do
      local k = h.link.url
        or (h.link.path and (h.link.path .. '#' .. tostring(h.link.line or '')))
        or h.link.anchor
      if k and not seen[k] then
        seen[k] = true
        links[#links + 1] = h.link
      end
    end
  end
  return links
end

-- Collect only selected source blocks, once each. In a sorted or filtered
-- view a displayed range is not necessarily a contiguous range on disk.
function M.bound(value)
  if #value > 4000 then
    return value:sub(1, 3970):gsub('[\194-\244][\128-\191]*$', '') .. '\n… excerpt truncated'
  end
  return value
end

function M.capture(doc, first, last, exact)
  local chunks, indices, seen = {}, {}, {}
  local function add(source)
    if not seen[source] and doc.lines[source] then
      seen[source] = true
      indices[#indices + 1] = source
      chunks[#chunks + 1] = doc.lines[source]
    end
  end
  local target
  -- Selecting a table header or section after filtering must never quote
  -- the hidden rows. Walk what is visible, in the displayed sort order.
  local start = doc.rows[first]
  if
    start
    and first == last
    and not exact
    and doc.filtered
    and (start.kind == 'table' or start.kind == 'heading' or start.kind == 'section')
  then
    for _, n in ipairs(doc.targets) do
      local entry = doc.rows[n]
      if n > first and entry.source > start.source and entry.source <= start.last_source then
        last = entry.last
      end
    end
    exact = true
  end
  for row = first, last do
    local m = doc.rows[row]
    if m and not seen[m.source] then
      target = target or m
      local block = m.kind == 'section' or m.kind == 'heading' or m.kind == 'table'
      local finish = (first == last and not exact or not block) and m.last_source or m.source
      for i = m.source, finish or m.source do
        add(i)
      end
    end
  end
  if not target then
    return
  end
  local label = doc.name .. ':' .. indices[1]
  if #indices > 1 then
    local contiguous = true
    for i = 2, #indices do
      if indices[i] ~= indices[i - 1] + 1 then
        contiguous = false
        break
      end
    end
    label = label
      .. (
        contiguous and '-' .. indices[#indices]
        or ',' .. table.concat(vim.list_slice(indices, 2, 8), ',') .. (#indices > 8 and '…' or '')
      )
  end
  if target.header and target.kind == 'row' and not seen[target.table_start] then
    table.insert(chunks, 1, target.header)
  end
  local excerpt = table.concat(chunks, '\n')
  local duplicate = 0
  for n = 1, target.source do
    if doc.lines[n] == doc.lines[target.source] then
      duplicate = duplicate + 1
    end
  end
  local identity =
    vim.fn.sha256(vim.json.encode({ doc.gid, doc.name, target.section or '', excerpt, duplicate }))
  return {
    ref = label,
    section = target.section,
    source = target.source,
    id = identity,
    raw = doc.lines[target.source],
    text = M.bound(vim.trim(excerpt)),
    kind = target.kind,
  }
end

return M
