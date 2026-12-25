-- Only the extra document actions are configurable here. Pane navigation
-- and Vim's native text objects stay available with every key set.
local api = vim.api
local M = {}

M.defaults = {
  ask = 'g!',
  task = 'g+',
  agent = 'gm',
  peek = 'K',
  menu = 'g.',
  edit = 'g=',
  apply = 'ga',
  discard = 'gX',
  copy = 'gy',
  file = 'gf',
  outline = 'go',
  next = ']x',
  previous = '[x',
  redo = '<C-r>',
  sort = 'gs',
  filter = 'gS',
  link = 'gx',
  mouse = '<RightMouse>',
}

function M.get(config, name)
  local keys = config and config.markdown and config.markdown.keys
  if keys == false or (keys and keys[name] == false) then
    return false
  end
  return (keys and keys[name]) or M.defaults[name]
end

function M.hint(config, name, label)
  local key = M.get(config, name)
  return key and ('   ' .. key .. ' ' .. label) or ''
end

function M.review(config, conflict)
  local action = conflict and 'copy' or 'apply'
  local hints = M.hint(config, action, conflict and 'yank suggestion' or 'apply')
    .. M.hint(config, 'discard', 'discard')
  if not M.get(config, action) or not M.get(config, 'discard') then
    hints = '   Enter actions' .. hints
  end
  return hints
end

-- These mappings are shared by one or both document surfaces. Check both
-- prefix directions because the pane mappings are installed with nowait.
local fixed = [=[
  q <Tab> <S-Tab> ? z Z <C-w> gO gD gV gG gA gp M <C-c> <CR> <BS> o gb gB gw
  [w ]w [t ]t [a ]a [v ]v h j k l H G gg <Down> <Up> <LeftMouse> E / <Esc> + u i C e
  [p ]p P [f ]f gK X I [[ ]]
  a c d f F m N r R s v V <C-v> x y 0 1 2 3 4 5 6 7 8 9
]=]

local function overlaps(a, b)
  return vim.startswith(a, b) or vim.startswith(b, a)
end

function M.validate(keys)
  if keys == nil or keys == false then
    return
  end
  assert(type(keys) == 'table', 'markdown.keys must be a table or false')
  for name, key in pairs(keys) do
    local path = 'markdown.keys.' .. tostring(name)
    assert(M.defaults[name], 'Unknown option ' .. path)
    if key ~= false then
      assert(
        type(key) == 'string' and vim.trim(key) ~= '' and not key:find('%c'),
        path .. ' must be a key or false'
      )
      for token in key:gmatch('<[^<>]+>') do
        assert(vim.keycode(token) ~= token, path .. ' has an invalid key ' .. token)
      end
      local lhs = vim.keycode(key)
      assert(#lhs <= 50, path .. ' exceeds the Neovim mapping limit of 50 bytes')
      for reserved in fixed:gmatch('%S+') do
        assert(not overlaps(lhs, vim.keycode(reserved)), path .. ' conflicts with ' .. reserved)
      end
    end
  end
  local used = {}
  for name, default in pairs(M.defaults) do
    local key = keys[name]
    if key ~= false then
      local lhs = vim.keycode(key or default)
      for other, owner in pairs(used) do
        assert(
          not overlaps(lhs, other),
          'markdown.keys.' .. name .. ' conflicts with markdown.keys.' .. owner
        )
      end
      used[lhs] = name
    end
  end
end

-- A plugin or user can replace a mapping while the preview is open.
-- Delete only our own callbacks, including Visual mappings.
function M.clear(s, buf)
  local owned = s.md_bindings and s.md_bindings[buf]
  if not owned then
    return
  end
  for _, mode in ipairs({ 'n', 'x' }) do
    for _, map in ipairs(api.nvim_buf_get_keymap(buf, mode)) do
      if owned[map.callback] then
        vim.keymap.del(mode, map.lhs, { buffer = buf })
      end
    end
  end
  s.md_bindings[buf] = nil
end

function M.bind(s, buf, pane, bind, dashboard_links)
  local context = require('compos.md_context')
  local actions = require('compos.md_actions')
  if pane == 'detail' then
    for key, step in pairs({ ['[['] = -1, [']]'] = 1 }) do
      bind(key, function()
        local doc = context.active(s, pane)
        if doc then
          context.jump(doc, doc.headings, step)
        end
      end, 'jump to Markdown heading')
    end
  end
  for _, key in ipairs({ 'zz', 'zt', 'zb' }) do
    bind(key, function()
      vim.cmd.normal({ args = { key }, bang = true })
    end, 'position viewport')
  end

  local owned, existing = {}, {}
  s.md_bindings = s.md_bindings or {}
  s.md_bindings[buf] = owned
  local function map(mode, command, callback, expr)
    local key = M.get(s.config, command)
    if not key then
      return
    end
    existing[mode] = existing[mode] or api.nvim_buf_get_keymap(buf, mode)
    local lhs = vim.keycode(key)
    for _, other in ipairs(existing[mode]) do
      if overlaps(lhs, other.lhsraw or vim.keycode(other.lhs)) then
        return
      end
    end
    vim.keymap.set(mode, key, callback, {
      buffer = buf,
      expr = expr,
      silent = true,
      nowait = true,
      desc = 'Compos Markdown ' .. command .. (mode == 'x' and ' about selection' or ''),
    })
    owned[callback] = true
  end
  for command in pairs(M.defaults) do
    local table_action = command == 'sort' or command == 'filter'
    if command ~= 'ask' and command ~= 'mouse' and (not table_action or pane == 'board') then
      map('n', command, function()
        local doc = context.active(s, pane)
        if command == 'link' and pane == 'board' then
          if doc then
            local item, col = context.at(doc)
            if item and actions.link(s, doc, item, col) then
              return
            end
          end
          return dashboard_links(s)
        end
        if doc then
          actions.run(s, doc, command)
        end
      end)
    end
  end
  for _, command in ipairs({ 'ask', 'task' }) do
    map('x', command, function()
      require('compos.md_operator').visual(s, pane, command)
    end)
  end
  map('n', 'ask', function()
    return require('compos.md_operator').begin(s, pane)
  end, true)
  map('n', 'mouse', function()
    local mouse = vim.fn.getmousepos()
    local doc = context.active(s, pane)
    if doc and mouse.winid == doc.win and doc.rows[mouse.line] then
      api.nvim_win_set_cursor(doc.win, { mouse.line, math.max(0, mouse.column - 1) })
      actions.run(s, doc, 'menu')
    end
  end)
end

return M
