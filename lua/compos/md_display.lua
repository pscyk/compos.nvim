-- Cursor-local controls. The marks belong to the preview, never the file.
local api = vim.api
local source = require('compos.md_context')
local text = require('compos.view_text')
local keys = require('compos.md_keys')
local ns = api.nvim_create_namespace('compos.markdown.cursor')
local live_ns = api.nvim_create_namespace('compos.markdown.work')
local jobs = require('compos.jobs')
local M = {}

local function literal(value)
  return (text.clean(value):gsub('%%', '%%%%'))
end

local names = {
  check = 'CHECK',
  row = 'ROW',
  table = 'TABLE',
  heading = 'HEADING',
  section = 'SECTION',
  image = 'FIGURE',
  code = 'CODE',
  quote = 'QUOTE',
  item = 'ITEM',
  kpi = 'METRICS',
  text = 'TEXT',
}

function M.footer(doc, width, config)
  local item, col = source.at(doc)
  local number = item and item.source
  local title = item and (names[item.kind] or 'TEXT') or 'MARKDOWN'
  local enter = 'actions'
  if item then
    if source.hit(item, col) then
      enter = 'open'
    elseif item.checked ~= nil then
      enter = item.checked and 'reopen' or 'check'
    elseif doc.pane == 'board' and (item.kind == 'section' or item.kind == 'image') then
      enter = item.kind == 'image' and 'image' or 'fold'
    elseif item.kind == 'row' then
      enter = 'cell'
    elseif #source.links(doc, item) > 0 then
      enter = 'open'
    end
  end
  local hints = {}
  local function add(command, label, fixed)
    local key = fixed or keys.get(config, command)
    if key then
      hints[#hints + 1] = { key, label or command }
    end
  end
  if doc.patch then
    title = doc.patch.conflict and 'CHANGED' or 'REVIEW'
    if not doc.patch.conflict then
      add('apply')
    end
    add('copy', 'yank')
    add('discard')
    add('menu', 'actions', keys.get(config, 'menu') or 'Enter')
  else
    if item then
      add('enter', enter, 'Enter')
      add('ask', 'ask', 'i')
      local linked = doc.task_map[item.source]
      if linked then
        add('agent', linked.assignee and 'agent' or 'assign')
      end
      add('task', linked and 'open task' or 'task')
      add('peek', doc.peek and 'close' or 'peek')
    end
    add('menu', 'actions')
    if not item then
      add('outline')
      add('ask', 'ask motion')
    end
    if item and item.table_start and doc.pane == 'board' then
      add('sort')
      add('filter')
    elseif #doc.unchecked > 0 then
      add('next', 'next open')
    end
    if item then
      add('edit')
    end
  end
  local place = number and ('L' .. number) or ''
  local right = place
  if item and item.section and width >= 76 then
    right = text.fit(item.section, math.min(24, math.floor(width * 0.22))) .. '  ' .. place
  end
  local bar = { '%#ComposStatusActive# ', title, ' ' }
  local used = #title + 3 + text.width(right)
  for _, h in ipairs(hints) do
    local cells = text.width(h[1]) + text.width(h[2]) + 3
    if used + cells <= width then
      bar[#bar + 1] = '%#ComposStatusKey# ' .. literal(h[1]) .. '%#ComposStatus# ' .. h[2] .. ' '
      used = used + cells
    end
  end
  bar[#bar + 1] = '%#ComposStatus#%=%#ComposStatusDim#' .. literal(right) .. ' '
  return table.concat(bar)
end

local function drawer(doc, line, contents)
  local rows = {}
  local width = api.nvim_win_get_width(doc.win)
  for _, spec in ipairs(contents) do
    rows[#rows + 1] = {
      { '  │ ', 'ComposMint' },
      { text.fit(text.clean(spec[1]), math.max(1, width - 6)), 'Compos' .. spec[2] },
    }
  end
  local pos = vim.fn.screenpos(doc.win, line, 1)
  local top = api.nvim_win_get_position(doc.win)[1]
  local above = pos.row > 0
    and pos.row - top + #rows >= api.nvim_win_get_height(doc.win)
    and pos.row - top > #rows
  api.nvim_buf_set_extmark(
    doc.buf,
    ns,
    line - 1,
    0,
    { virt_lines = rows, virt_lines_above = above, priority = 140 }
  )
end

function M.clear(doc)
  if api.nvim_buf_is_valid(doc.buf) then
    api.nvim_buf_clear_namespace(doc.buf, ns, 0, -1)
    api.nvim_buf_clear_namespace(doc.buf, live_ns, 0, -1)
  end
end

local function work_state(t, owner)
  if
    t.state == 'blocked'
    or t.stalled
    or (owner and (owner.attention or owner.state == 'blocked' or owner.permission))
  then
    return 'needs you', 'BadgeError'
  elseif t.state == 'review' then
    return 'review', 'BadgeWarn'
  elseif t.state == 'done' then
    return 'done', 'BadgeMint'
  elseif owner then
    return text.clean(owner.state), 'BadgeCyan'
  else
    return t.state == 'todo' and 'open' or text.clean(t.state), 'ZoomPill'
  end
end

-- These are daemon-backed badges, not values inferred from Markdown.
local function work(s, doc)
  api.nvim_buf_clear_namespace(doc.buf, live_ns, 0, -1)
  local width = api.nvim_win_get_width(doc.win)
  for n, t in pairs(doc.task_map) do
    local row = doc.first[n]
    if row then
      local label, color = work_state(t, jobs.owner(t, s.chats))
      local badge = ' ↳ ' .. label .. ' '
      local raw = api.nvim_buf_get_lines(doc.buf, row - 1, row, false)[1]
      if raw and text.width(raw) + text.width(badge) + 2 <= width then
        api.nvim_buf_set_extmark(doc.buf, live_ns, row - 1, 0, {
          virt_text = { { badge, 'Compos' .. color } },
          virt_text_pos = 'right_align',
          priority = 115,
        })
      end
    end
  end
end

local function evidence(s, doc, item)
  local lines = vim.list_slice(doc.peek.lines)
  local t = doc.task_map[item.source]
  if t then
    local owner, problem = jobs.owner(t, s.chats)
    local status = work_state(t, owner)
    table.insert(lines, 2, { status .. ' · ' .. t.title, 'Mint' })
    if owner then
      table.insert(
        lines,
        3,
        { 'Agent · ' .. text.clean(owner.title) .. keys.hint(s.config, 'agent', 'open'), 'Cyan' }
      )
    elseif problem then
      table.insert(lines, 3, { problem, 'Warn' })
    end
    if t.status and t.status ~= '' then
      table.insert(lines, 3, { t.status, 'Dim' })
    end
    for _, q in ipairs(s.questions or {}) do
      if q.task == t.id or q.id == t.id then
        table.insert(lines, 3, { '! ' .. text.clean(q.question) .. '   gb inbox', 'Warn' })
        break
      end
    end
  end
  return lines
end

function M.update(s, doc, redraw)
  local item, col = source.at(doc)
  local hit = source.hit(item, col)
  local cell
  for _, span in ipairs(item and item.cells or {}) do
    if span.first <= col and col < span.last then
      cell = span
      break
    end
  end
  if
    not redraw
    and doc.focus == item
    and doc.hit == hit
    and doc.saved_patch == doc.patch
    and doc.cell == cell
  then
    return
  end
  doc.focus, doc.hit, doc.saved_patch, doc.cell = item, hit, doc.patch, cell
  api.nvim_buf_clear_namespace(doc.buf, ns, 0, -1)
  if redraw then
    work(s, doc)
  end
  local patch = doc.patch
  if patch then
    local at = doc.first[patch.source] or (patch.conflict and api.nvim_win_get_cursor(doc.win)[1])
    if at then
      local prompt = (patch.conflict and 'Source changed' or ('Review  ·  ' .. patch.label))
        .. keys.review(s.config, patch.conflict)
      drawer(doc, doc.rows[at] and doc.rows[at].last or at, {
        { prompt, patch.conflict and 'Warn' or 'Title' },
        { '− ' .. patch.old_value, 'DiffDel' },
        { '+ ' .. patch.new_value, 'DiffAdd' },
      })
    end
  end
  if item then
    local first, last = item.first, item.last
    if doc.pane == 'board' and api.nvim_win_get_width(doc.win) >= 30 then
      api.nvim_buf_set_extmark(doc.buf, ns, first - 1, 0, {
        virt_text = { { '▎', 'ComposMint' } },
        virt_text_pos = 'overlay',
        priority = 125,
      })
    end
    if cell and not hit and cell.last > cell.first then
      local row = api.nvim_win_get_cursor(doc.win)[1]
      api.nvim_buf_set_extmark(
        doc.buf,
        ns,
        row - 1,
        cell.first,
        { end_col = cell.last, hl_group = 'ComposCell', priority = 128 }
      )
    end
    if doc.peek and doc.peek.source ~= item.source then
      doc.peek = nil
    end
    if doc.peek and not patch then
      drawer(doc, last, evidence(s, doc, item))
    end
  else
    doc.peek = nil
  end
  if not redraw then
    require('compos.layout').status(s, doc.pane)
  end
end

return M
