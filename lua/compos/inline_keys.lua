-- Editable files never inherit board navigation keys. Only attach to a
-- buffer opened through Compos or explicitly used for an inline request.
local api = vim.api
local M = {}
local names = {
  ask = '<Plug>(ComposInlineAsk)',
  line = '<Plug>(ComposInlineLine)',
  menu = '<Plug>(ComposInlineReply)',
}
local bindings = {}

function M.resolve(opts)
  if opts == false then
    return false
  end
  assert(opts == nil or type(opts) == 'table', 'inline.keys must be a table or false')
  local defaults = { ask = 'g!', line = 'g!!', menu = 'g.' }
  if opts and opts.ask ~= nil then
    -- The repeated operator belongs to the default ask gesture only.
    defaults.line = opts.ask == 'g!' and 'g!!' or false
  end
  opts = vim.tbl_extend('force', defaults, opts or {})
  local used = {}
  for action, key in pairs(opts) do
    local path = 'inline.keys.' .. tostring(action)
    assert(names[action], 'Unknown option ' .. path)
    if key ~= false then
      assert(
        type(key) == 'string' and vim.trim(key) ~= '' and not key:find('%c'),
        path .. ' must be a key or false'
      )
      for token in key:gmatch('<[^<>]+>') do
        assert(vim.keycode(token) ~= token, path .. ' contains an invalid key ' .. token)
      end
      local lhs = vim.keycode(key)
      assert(#lhs <= 50 and not lhs:match('^%d'), path .. ' must be a valid non-count key')
      assert(not used[lhs], path .. ' duplicates another inline mapping')
      used[lhs] = true
    end
  end
  for _, action in ipairs({ 'ask', 'line' }) do
    if opts[action] and opts.menu then
      local lhs, menu = vim.keycode(opts[action]), vim.keycode(opts.menu)
      assert(
        not (vim.startswith(lhs, menu) or vim.startswith(menu, lhs)),
        'inline.keys.' .. action .. ' overlaps inline.keys.menu'
      )
    end
  end
  return opts
end

local function active(buf, mode, lhs)
  for _, map in ipairs(api.nvim_buf_get_keymap(buf, mode)) do
    if (map.lhsraw or vim.keycode(map.lhs)) == vim.keycode(lhs) then
      return map
    end
  end
end

function M.clear(buf)
  if api.nvim_buf_is_valid(buf) then
    for _, key in ipairs(bindings[buf] or {}) do
      local found = active(buf, key.mode, key.lhs)
      if found and found.rhs == key.rhs and found.desc == key.desc then
        vim.keymap.del(key.mode, key.lhs, { buffer = buf })
      end
    end
  end
  bindings[buf] = nil
end

function M.menu(buf)
  for _, key in ipairs(bindings[buf] or {}) do
    if key.rhs == names.menu then
      local found = active(buf, key.mode, key.lhs)
      if found and found.rhs == key.rhs then
        return key.lhs
      end
    end
  end
  return ':ComposReply'
end

function M.attach(buf, keys)
  if bindings[buf] or not keys then
    return
  end
  local pending = {}
  local function bind(mode, action, desc)
    local lhs = keys[action]
    if not lhs then
      return
    end
    local raw = vim.keycode(lhs)
    for _, list in ipairs({ api.nvim_get_keymap(mode), api.nvim_buf_get_keymap(buf, mode) }) do
      for _, map in ipairs(list) do
        local other = map.lhsraw or vim.keycode(map.lhs)
        if vim.startswith(raw, other) or vim.startswith(other, raw) then
          return
        end
      end
    end
    pending[#pending + 1] = { lhs = lhs, mode = mode, rhs = names[action], desc = 'Compos inline ' .. desc }
  end
  bind('n', 'ask', 'ask about a motion')
  bind('x', 'ask', 'ask about selected text')
  bind('n', 'line', 'ask about these lines')
  bind('n', 'menu', 'reply actions')
  bindings[buf] = pending
  for _, key in ipairs(pending) do
    vim.keymap.set(key.mode, key.lhs, key.rhs, { buffer = buf, silent = true, desc = key.desc })
  end
end

return M
