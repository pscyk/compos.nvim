-- A LiveView lives in one window. Keep Neovim's normal mode around it,
-- and borrow Insert mode as a literal keyboard without editing the screen.
local api = vim.api
local M = {}

local special = {
  CR = 'Enter',
  BS = 'Backspace',
  Del = 'Delete',
  Tab = 'Tab',
  Space = 'Space',
  Up = 'ArrowUp',
  Down = 'ArrowDown',
  Left = 'ArrowLeft',
  Right = 'ArrowRight',
  Home = 'Home',
  End = 'End',
  PageUp = 'PageUp',
  PageDown = 'PageDown',
  ['S-Tab'] = 'Shift+Tab',
  ['S-CR'] = 'Shift+Enter',
  ['C-CR'] = 'Control+Enter',
  ['M-CR'] = 'Alt+Enter',
  ['C-Space'] = 'Control+Space',
}

local function position(win)
  local m = vim.fn.getmousepos()
  if m.winid ~= win then
    return
  end
  local info = vim.fn.getwininfo(win)[1]
  local w, h = info.width - info.textoff, info.height
  local x, y = m.wincol - 1 - info.textoff, m.winrow - 1 - info.winbar
  if x >= 0 and x < w and y >= 0 and y < h then
    return { type = 'mouse', x = (x + 0.5) / w, y = (y + 0.5) / h }
  end
end

local function mouse_maps(map, win, send)
  local press
  local function pointer(action, button, count)
    return function()
      local pos = position(win)
      if action == 'down' then
        -- Commit a click only on release. A press alone (for example on
        -- the way out of a window) must not activate a remote control.
        press = pos
        if press then
          press.button, press.count = button, count
        end
      elseif press and press.button == button then
        if action == 'move' and pos then
          if not press.action then
            press.action = 'down'
            send(press)
          end
          pos.action, pos.button = 'move', button
          press = pos
          send(pos)
        elseif action == 'up' then
          local dragging = press.action ~= nil
          if dragging or (pos and pos.x == press.x and pos.y == press.y) then
            pos = pos or { type = 'mouse', x = press.x, y = press.y }
            pos.action, pos.button = dragging and 'up' or 'click', button
            pos.count = press.count
            send(pos)
          end
          press = nil
        end
      end
    end
  end
  for _, name in ipairs({ 'Left', 'Middle', 'Right' }) do
    local button = name:lower()
    -- Neovim changes the keycode for repeated clicks. Do not let the
    -- second click select the invisible placeholder text.
    for n = 1, 4 do
      local prefix = '<' .. (n > 1 and n .. '-' or '') .. name
      map(prefix .. 'Mouse>', pointer('down', button, n > 1 and n or nil))
      map(prefix .. 'Drag>', pointer('move', button))
      map(prefix .. 'Release>', pointer('up', button))
    end
  end
  for dir, delta in pairs({ Up = { 0, -100 }, Down = { 0, 100 }, Left = { -100, 0 }, Right = { 100, 0 } }) do
    map('<ScrollWheel' .. dir .. '>', function()
      local pos = position(win)
      if pos then
        pos.action, pos.dx, pos.dy = 'wheel', delta[1], delta[2]
        send(pos)
      end
    end)
  end
  return function()
    press = nil
  end
end

function M.attach(buf, callbacks)
  local win = api.nvim_get_current_win()
  assert(api.nvim_win_get_buf(win) == buf, 'Attach Compos input in the live window')
  local attached, capturing = true, false
  local owned, events = {}, {}
  local function active()
    return attached and api.nvim_get_current_win() == win and api.nvim_get_current_buf() == buf
  end
  local function mode(enabled)
    if capturing ~= enabled then
      capturing = enabled
      callbacks.mode(enabled)
    end
  end
  local function capture(enabled)
    if not active() or capturing == enabled then
      return
    end
    -- A late browser prompt cannot interrupt a local :command or operator.
    if enabled and api.nvim_get_mode().mode ~= 'n' then
      return
    end
    mode(enabled)
    if enabled then
      vim.cmd.startinsert()
      -- :startinsert takes effect after the next command when called by
      -- an asynchronous prompt. Consume a no-op before any queued keys
      -- so a literal initial q cannot be mistaken for the close shortcut.
      api.nvim_feedkeys(vim.keycode('<Cmd><CR>'), 'ni', false)
    else
      vim.cmd.stopinsert()
    end
  end
  local function map(modes, lhs, fn, expr)
    local function run()
      if active() then
        return fn()
      end
      return expr and '' or nil
    end
    owned[run] = true
    vim.keymap.set(modes, lhs, run, { buffer = buf, silent = true, nowait = true, expr = expr })
  end
  local function key(value)
    return function()
      callbacks.send({ type = 'key', key = value })
    end
  end
  local function both(lhs, fn)
    map({ 'n', 'i' }, lhs, fn)
  end
  local cancel_mouse = mouse_maps(both, win, callbacks.send)
  local function on(event, fn)
    events[#events + 1] = api.nvim_create_autocmd(event, { buffer = buf, callback = fn })
  end
  on('InsertCharPre', function()
    if active() and capturing and vim.v.char ~= '' then
      local char = vim.v.char
      vim.v.char = ''
      callbacks.send({ type = 'text', text = char })
    end
  end)
  on('InsertLeave', function()
    mode(false)
  end)
  on({ 'WinLeave', 'BufLeave' }, function()
    cancel_mouse()
    capture(false)
  end)

  for name, value in pairs(special) do
    both('<' .. name .. '>', key(value))
  end
  -- ASCII uses keydown (the daemon's bindings). InsertCharPre catches
  -- composed text and Unicode. Do not allow editor snippets or autopairs
  -- to reinterpret ASCII while the browser owns the keyboard.
  for code = 33, 126 do
    local c = string.char(code)
    local action = key(c == '+' and 'Shift+Equal' or c)
    local lhs = '<Char-' .. code .. '>'
    map('i', lhs, action)
    if not ('hijklpq?[]:"'):find(c, 1, true) then
      map('n', lhs, action)
    end
  end
  for code = 97, 122 do
    local c = string.char(code)
    map('i', '<M-' .. c .. '>', key('Alt+' .. c))
    map('i', '<M-' .. c:upper() .. '>', key('Alt+Shift+' .. c))
    -- Ctrl-I and Ctrl-M share terminal encodings with Tab and Return.
    if not ('imw'):find(c, 1, true) then
      map('i', '<C-' .. c .. '>', key('Control+' .. c))
    end
  end
  for _, name in ipairs({ 'Left', 'Right', 'Up', 'Down' }) do
    for prefix, modifier in pairs({ S = 'Shift', C = 'Control', M = 'Alt' }) do
      map('i', '<' .. prefix .. '-' .. name .. '>', key(modifier .. '+Arrow' .. name))
    end
  end
  for lhs, value in pairs({
    h = 'ArrowLeft',
    j = 'ArrowDown',
    k = 'ArrowUp',
    l = 'ArrowRight',
    ['[t'] = 'ArrowLeft',
    [']t'] = 'ArrowRight',
    ['[w'] = 'Alt+Shift+ArrowLeft',
    [']w'] = 'Alt+Shift+ArrowRight',
    ['<Esc>'] = 'Escape',
  }) do
    map('n', lhs, key(value))
  end
  map('i', '<Esc>', function()
    return '<Esc>'
  end, true)
  map('i', '<C-w>', function()
    return '<Esc><C-w>'
  end, true)
  map('n', 'i', function()
    capture(true)
  end)
  both('<F6>', function()
    capture(not capturing)
  end)
  both('<F5>', callbacks.refresh)
  both('<F2>', callbacks.open_commands)
  map('n', '<M-x>', callbacks.open_commands)
  map('n', '?', callbacks.help)
  map('n', 'p', function()
    -- Never evaluate the expression register or infer a system clipboard.
    local text = vim.fn.getreg(vim.v.register, 1)
    if text ~= '' then
      callbacks.send({ type = 'paste', text = text })
    end
  end)
  local function detach()
    if not attached then
      return
    end
    cancel_mouse()
    capture(false)
    attached = false
    for _, id in ipairs(events) do
      pcall(api.nvim_del_autocmd, id)
    end
    if api.nvim_buf_is_valid(buf) then
      for _, m in ipairs({ 'n', 'i' }) do
        for _, binding in ipairs(api.nvim_buf_get_keymap(buf, m)) do
          if owned[binding.callback] then
            vim.keymap.del(m, binding.lhs, { buffer = buf })
          end
        end
      end
    end
  end
  map('n', 'q', function()
    detach()
    callbacks.close()
  end)
  return { capture = capture, detach = detach }
end

return M
