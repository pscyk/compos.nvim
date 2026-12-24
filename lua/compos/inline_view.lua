-- Only virtual lines belong to this view. The source anchor and the native
-- Compos conversation have separate lifetimes.
local api = vim.api
local text = require('compos.view_text')
local ns = api.nvim_create_namespace('compos.inline.view')
local M = {}

local states = {
  starting = { 'Starting', 'ComposCyan' },
  working = { 'Working', 'ComposCyan' },
  complete = { 'Reply', 'ComposAccent' },
  blocked = { 'Needs you', 'ComposWarn' },
  failed = { 'Failed', 'ComposError' },
  stopping = { 'Stopping', 'ComposWarn' },
  cancelled = { 'Cancelled', 'ComposMuted' },
}

-- Clip bytes before wrapping a long stream. Never hand a partial UTF-8
-- sequence to the display or copy the entire response on each refresh.
local function excerpt(s, limit, tail)
  if type(s) ~= 'string' then
    return '', false
  end
  if #s <= limit then
    return s, false
  end
  if tail then
    return (s:sub(-limit):gsub('^[\128-\191]+', '')), true
  end
  while limit > 0 and s:byte(limit + 1) >= 128 and s:byte(limit + 1) < 192 do
    limit = limit - 1
  end
  return s:sub(1, limit), true
end

local function clean(s)
  return text.clean(s:gsub('\27%[[0-9;?]*[a-zA-Z]', ''):gsub('\194[\128-\159]', ''):gsub('\t', '  '))
end

local function label(s)
  return vim.trim(clean(excerpt(s, 512)))
end

local function body(view, width, count)
  local tail = view.state == 'working' or view.state == 'stopping'
  local source, notice = view.text, nil
  if view.state == 'blocked' then
    source, notice = view.question or view.message or view.error or source, 'ComposWarn'
  elseif view.state == 'failed' then
    source, notice = view.error or source, 'ComposError'
  end
  local raw, clipped = excerpt(source, math.min(16384, width * count * 8 + 128), tail)
  -- Keep only the visible hard lines before wrapping to cells. A flood of
  -- blank lines must be as cheap to render as a long paragraph.
  local lines = vim.split(raw:gsub('\r\n', '\n'), '\n', { plain = true })
  while lines[#lines] == '' do
    lines[#lines] = nil
  end
  -- The rail supplies the margin that normal Compos panes add themselves.
  local frame = text.frame(width, count)
  frame.pad, frame.width = '', width
  local colors, fence = {}, nil
  local first = tail and math.max(1, #lines - count + 1) or 1
  for j = first, math.min(#lines, first + count - 1) do
    local color = notice or 'Normal'
    local line = clean(lines[j])
    local delim = line:match('^%s*(```)') or line:match('^%s*(~~~)')
    if not notice and delim and (not fence or fence == delim) then
      color = 'ComposMuted'
      fence = not fence and delim or nil
    elseif fence then
      color = 'ComposCode'
    elseif not notice and line:match('^#+%s+') then
      color = 'ComposAccent'
    end
    local start = #frame.lines + 1
    frame:wrap(line)
    for i = start, #frame.lines do
      colors[i] = color
    end
    if not tail and #frame.lines > count then
      break
    end
  end
  local rows = {}
  local start = tail and math.max(1, #frame.lines - count + 1) or 1
  for i = start, math.min(#frame.lines, start + count - 1) do
    rows[#rows + 1] = { frame.lines[i], colors[i] }
  end
  return rows, clipped or #lines > count or #frame.lines > count
end

function M.lines(view, width)
  width = math.max(1, width)
  local budget = math.min(40, math.max(3, view.max_lines or 10))
  local style = states[view.state] or states.failed
  local hint = view.collapsed and '' or label(view.hint)
  local cols = width - (width >= 8 and text.width('│ ') or 0)
  local content, clipped = {}, false
  if not view.collapsed then
    content, clipped = body(view, cols, budget - 1 - (hint ~= '' and 1 or 0))
  end
  local rows = {}
  local function line(rail, color, chunks)
    local row = {}
    if width >= 8 then
      row[1] = { rail .. ' ', color }
    end
    local left = cols
    for _, chunk in ipairs(chunks) do
      -- Hide optional metadata as a unit instead of showing half a model name.
      if left <= 0 or (chunk[3] and text.width(chunk[1]) > left) then
        break
      end
      local part = text.fit(chunk[1], left)
      if part ~= '' then
        row[#row + 1] = { part, chunk[2] }
        left = left - text.width(part)
      end
    end
    rows[#rows + 1] = #row > 0 and row or { { ' ', 'Normal' } }
  end

  local header = {}
  local function add(value, face, optional)
    if value ~= '' then
      header[#header + 1] = { (#header > 0 and '  ' or '') .. value, face, optional }
    end
  end
  if cols >= 34 then
    add('Compos', 'ComposAccent')
  end
  add(style[1], style[2])
  if view.stale then
    add('Source changed', 'ComposWarn')
  end
  if view.truncated then
    add('Partial reply', 'ComposWarn')
  elseif clipped then
    add('More lines', 'ComposMuted')
  end
  if type(view.turn) == 'number' and view.turn > 1 then
    add('#' .. view.turn, 'ComposMuted')
  end
  add(text.fit(label(view.title), math.max(14, math.floor(cols / 2))), 'ComposDim')
  if not view.collapsed then
    add(label(view.model), 'ComposMuted', true)
    add(label(view.effort), 'ComposMuted', true)
    add(label(view.connector), 'ComposMuted', true)
  end

  line(view.collapsed and '›' or '╭', style[2], header)
  for _, chunk in ipairs(content) do
    line('│', 'ComposMuted', { chunk })
  end
  if hint ~= '' then
    -- Keep complete key/action pairs when the split is narrow.
    local fit = text.fit(hint, cols)
    local whole = fit ~= hint and fit:match('^(.+)  +')
    line('╰', 'ComposMuted', { { whole and (vim.trim(whole) .. ' …') or fit, 'ComposDim' } })
  end
  return rows
end

function M.clear(buf)
  if api.nvim_buf_is_loaded(buf) then
    api.nvim_buf_del_extmark(buf, ns, 1)
  end
end

function M.render(buf, row, view)
  if not api.nvim_buf_is_loaded(buf) or vim.bo[buf].buftype ~= '' then
    return
  end
  if not row or row < 0 or row >= api.nvim_buf_line_count(buf) then
    return M.clear(buf)
  end
  -- A single extmark is shared across all windows displaying the buffer.
  local width = vim.o.columns
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local info = vim.fn.getwininfo(win)[1]
    if info and info.width > 0 then
      width = math.min(width, info.width - info.textoff)
    end
  end
  require('compos.style').setup()
  local lines = M.lines(view, width)
  local old = api.nvim_buf_get_extmark_by_id(buf, ns, 1, { details = true })
  if old[1] == row and old[2] == 0 and vim.deep_equal(old[3].virt_lines, lines) then
    return 1
  end
  return api.nvim_buf_set_extmark(buf, ns, row, 0, {
    id = 1,
    virt_lines = lines,
    priority = 140,
    undo_restore = false,
  })
end

return M
