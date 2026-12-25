-- Normal mode belongs to Vim. App bindings are opt-in, so a package can
-- bind k to unload or d to delete without taking those keys from Neovim.
local api = vim.api
local bridge = require('compos.app_rpc')
local text = require('compos.view_text')
local render = require('compos.app_render')
local M = {}

local function focus(s)
  local win = api.nvim_get_current_win()
  local p = s.panes[win]
  if p and api.nvim_win_get_buf(win) == p.buf then
    return p
  end
end

local function open(s, p, item)
  if not item then
    return
  end
  if item.click then
    return s:invoke(p, 'click', { click = item.click })
  end
  if item.url then
    local _, err = vim.ui.open(item.url)
    if err then
      s:message(err)
    end
  elseif item.key then
    s:invoke(p, 'key', { key = item.key })
  end
end

local function row_action(a)
  return a.anchor or (a.click and vim.startswith(a.click, 'list:'))
end

function M.has_controls(view)
  for _, a in ipairs(view.actions) do
    if not row_action(a) then
      return true
    end
  end
  return false
end

local function under(p)
  if not p or not p.view then
    return
  end
  local cursor = api.nvim_win_get_cursor(p.win)
  return render.hit(p.view, cursor[1], cursor[2])
end

-- The same row can host several independent links or filter tabs. Highlight
-- exactly the byte span Enter would activate, leaving the app selection intact.
local focus_ns = api.nvim_create_namespace('compos-app-focus')
function M.highlight(p, active)
  if not p or not p.view then
    return
  end
  local action = active and under(p) or nil
  if action and row_action(action) then
    action = nil
  end
  if p.highlight == action then
    return
  end
  p.highlight = action
  if api.nvim_buf_is_loaded(p.buf) then
    api.nvim_buf_clear_namespace(p.buf, focus_ns, 0, -1)
    if action then
      api.nvim_buf_set_extmark(p.buf, focus_ns, action.line - 1, action.col, {
        end_col = action.finish,
        hl_group = 'ComposAppFocus',
        priority = 200,
      })
    end
  end
  if api.nvim_win_is_valid(p.win) and api.nvim_win_get_buf(p.win) == p.buf then
    vim.wo[p.win].cursorline = not action
  end
end

function M.key(s, key)
  local p = focus(s)
  if p and key ~= '' and not key:find('%c') then
    s:invoke(p, 'key', { key = key })
  end
end

local function picker(s)
  local p = focus(s)
  if not p then
    return
  end
  local items, seen = {}, {}
  local function add(tag, label, action)
    if not seen[tag] then
      items[#items + 1] = { label = label, action = action }
      seen[tag] = true
    end
  end
  for _, a in ipairs(p.view and p.view.actions or {}) do
    if not row_action(a) and (a.click or a.url) then
      local key = a.click or a.url
      add(key, text.clean(a.label or key) .. (a.key and '  ·  ' .. a.key or ''), a)
    end
  end
  for _, pair in ipairs(p.row.keys or {}) do
    local key, cmd = pair[1], pair[2]
    if key and cmd then
      add(cmd, text.clean(cmd) .. '  ·  ' .. text.clean(key), { key = key })
    end
  end
  if not next(items) then
    return s:message('No pane actions. Use :ComposPick commands or :ComposKey')
  end
  local before = require('compos.app_panes').target(p)
  vim.ui.select(items, {
    prompt = 'Compos · ' .. text.clean(p.row.name),
    format_item = function(i)
      return i.label
    end,
    snacks = { auto_confirm = false },
  }, function(i)
    if not i then
      return
    end
    vim.schedule(function()
      if not s:visible() or focus(s) ~= p then
        return
      end
      local now = require('compos.app_panes').target(p)
      if not bridge.same(before, now) then
        return s:message('This app action changed. Choose it again.')
      end
      open(s, p, i.action)
    end)
  end)
end
M.picker = picker

function M.prompt(s)
  local mb = s.snapshot and s.snapshot.prompt
  if type(mb) ~= 'table' or not s:visible() or s.answering then
    return
  end
  local name = text.clean(mb.prompt or 'Compos')
  local function answer(choice, value)
    if s.answering ~= mb then
      return
    end
    s.answering = nil
    if not s:visible() or s.snapshot.prompt ~= mb then
      return
    end
    s:invoke(
      nil,
      'answer',
      { choice = choice, text = value, prompt = mb.prompt, input = mb.input, stamp = mb.stamp }
    )
  end
  s.answering = mb
  local function enter()
    vim.ui.input({ prompt = name, default = type(mb.input) == 'string' and mb.input or '' }, function(input)
      answer(input == nil and 'cancel' or 'submit', input)
    end)
  end
  local items = {}
  if type(mb.candidates) == 'table' then
    for _, item in ipairs(mb.candidates) do
      local label = type(item) == 'table' and item.label or type(item) == 'string' and item
      if type(label) == 'string' then
        items[#items + 1] = { label = label, hint = type(item) == 'table' and item.hint }
      end
    end
  end
  if #items == 0 then
    return enter()
  end
  items[#items + 1] = { custom = true, label = 'Enter text…' }
  vim.ui.select(items, {
    prompt = name,
    snacks = { auto_confirm = false },
    format_item = function(i)
      return text.clean(i.label) .. (type(i.hint) == 'string' and '  ' .. text.clean(i.hint) or '')
    end,
  }, function(item)
    if not item then
      return answer('cancel')
    end
    if item.custom then
      return enter()
    end
    answer('pick', item.label)
  end)
end

local function jump(s, rows, dir)
  local p = focus(s)
  if not p or not p.view then
    return
  end
  local pos = api.nvim_win_get_cursor(p.win)
  local targets = {}
  if rows then
    for _, ln in pairs(p.view.rows) do
      targets[#targets + 1] = { line = ln, col = 0 }
    end
  else
    for _, a in ipairs(p.view.actions) do
      if not row_action(a) then
        targets[#targets + 1] = a
      end
    end
  end
  -- Spans are emitted in painting order (nested controls first), which
  -- can differ from the order in which the cursor encounters them.
  table.sort(targets, function(a, b)
    if a.line ~= b.line then
      return a.line < b.line
    end
    return a.col < b.col
  end)
  for i = 1, #targets do
    local a = targets[dir > 0 and i or #targets - i + 1]
    if dir * (a.line - pos[1]) > 0 or (a.line == pos[1] and not rows and dir * (a.col - pos[2]) > 0) then
      api.nvim_win_set_cursor(p.win, { a.line, a.col })
      s:motion()
      return
    end
  end
end

function M.attach(s, buf, readonly)
  local function map(key, fn, label)
    vim.keymap.set('n', key, function()
      if s:visible() and focus(s) then
        return fn()
      end
    end, { buffer = buf, silent = true, desc = 'Compos ' .. label })
  end
  map('g.', function()
    picker(s)
  end, 'app actions')
  map('<F5>', function()
    s:refresh(true)
  end, 'refresh app')
  if not readonly then
    return
  end
  map('<CR>', function()
    local p = focus(s)
    local a = under(p)
    if a and not (a.click and vim.startswith(a.click, 'list:')) then
      return open(s, p, a)
    end
    M.key(s, 'RET')
  end, 'activate control or row')
  map(']a', function()
    jump(s, false, 1)
  end, 'next control')
  map('[a', function()
    jump(s, false, -1)
  end, 'previous control')
  map(']r', function()
    jump(s, true, 1)
  end, 'next record')
  map('[r', function()
    jump(s, true, -1)
  end, 'previous record')
  map(']t', function()
    M.key(s, '<right>')
  end, 'next app view')
  map('[t', function()
    M.key(s, '<left>')
  end, 'previous app view')
  map('gx', function()
    open(s, focus(s), under(focus(s)))
  end, 'open link or control')
  -- Preserve Vim selection, dragging and winbar clicks. Only a real
  -- button under the pointer has a different left-click action.
  vim.keymap.set('n', '<LeftMouse>', function()
    local m = vim.fn.getmousepos()
    local p = s.panes[m.winid]
    local a = p and p.view and render.hit(p.view, m.line, m.column - 1)
    if not s:visible() or not a or row_action(a) then
      return '<LeftMouse>'
    end
    local version = p.row.version
    vim.schedule(function()
      if
        not s:visible()
        or s.panes[m.winid] ~= p
        or p.row.version ~= version
        or not api.nvim_win_is_valid(m.winid)
        or api.nvim_win_get_buf(m.winid) ~= p.buf
        or render.hit(p.view, m.line, m.column - 1) ~= a
      then
        return
      end
      api.nvim_set_current_win(m.winid)
      api.nvim_win_set_cursor(m.winid, { m.line, m.column - 1 })
      open(s, p, a)
    end)
    return '<Ignore>'
  end, { buffer = buf, expr = true, silent = true, desc = 'Compos activate button' })
end

return M
