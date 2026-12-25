-- Run in a headless editor (-c, not -l) so Neovim initializes the mouse.
local input = require('compos.live_input')
local api = vim.api
local function keys(sequence)
  api.nvim_feedkeys(vim.keycode(sequence), 'mtx', false)
end
local function eq(want, got)
  assert(vim.deep_equal(want, got), vim.inspect({ expected = want, got = got }))
end

vim.o.mouse, vim.o.laststatus = 'a', 2
local base = api.nvim_get_current_win()
vim.cmd('topleft vnew')
local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
vim.bo.buftype, vim.bo.modifiable, vim.bo.readonly = 'nofile', false, true
vim.wo.winbar, vim.wo.number = 'Compos Live', true
local requests, modes, local_actions = {}, {}, {}
local function action(name)
  return function()
    local_actions[#local_actions + 1] = name
  end
end

local callbacks = {
  send = function(m)
    requests[#requests + 1] = m
  end,
  mode = function(on)
    modes[#modes + 1] = on
  end,
  close = action('close'),
  open_commands = action('commands'),
  refresh = action('refresh'),
  help = action('help'),
}
local global_paste = vim.paste
local handle = input.attach(buf, callbacks)
local function check(...)
  local expected = {}
  for _, value in ipairs({ ... }) do
    expected[#expected + 1] = type(value) == 'string' and { type = 'key', key = value } or value
  end
  eq(expected, requests)
  requests = {}
end

keys('hjkl[t]t[w]w<Tab><S-Tab><CR>rU27/<Esc>')
check(
  'ArrowLeft',
  'ArrowDown',
  'ArrowUp',
  'ArrowRight',
  'ArrowLeft',
  'ArrowRight',
  'Alt+Shift+ArrowLeft',
  'Alt+Shift+ArrowRight',
  'Tab',
  'Shift+Tab',
  'Enter',
  'r',
  'U',
  '2',
  '7',
  '/',
  'Escape'
)
keys('?<F2><M-x><F5>')
eq({ 'help', 'commands', 'commands', 'refresh' }, local_actions)
check()

-- Arbitrary literal text, including keys which are commands in Normal mode.
local ascii, expected = {}, {}
for code = 32, 126 do
  local ch = string.char(code)
  ascii[#ascii + 1] = ch
  expected[#expected + 1] = ch == ' ' and 'Space' or ch == '+' and 'Shift+Equal' or ch
end
api.nvim_feedkeys('i' .. table.concat(ascii) .. vim.keycode('<Esc>'), 'mtx', false)
check(unpack(expected))
keys('<F6>éज😀<BS><Del><M-x><C-c><C-y><S-CR><C-CR><S-Left><F6>j')
check(
  { type = 'text', text = 'é' },
  { type = 'text', text = 'ज' },
  { type = 'text', text = '😀' },
  'Backspace',
  'Delete',
  'Alt+x',
  'Control+c',
  'Control+y',
  'Shift+Enter',
  'Control+Enter',
  'Shift+ArrowLeft',
  'ArrowDown'
)
eq({ true, false, true, false }, modes)
eq({ '' }, api.nvim_buf_get_lines(buf, 0, -1, false))
assert(vim.bo.readonly and not vim.bo.modifiable and not vim.bo.modified)

-- An incoming minibuffer asks to capture just before the user's first key.
handle.capture(true)
handle.capture(true)
keys('quit<Esc>j')
check('q', 'u', 'i', 't', 'ArrowDown')
eq({ true, false, true, false, true, false }, modes)
assert(vim.paste == global_paste)
vim.fn.setreg('a', 'a\nline\n', 'v')
vim.fn.setreg('"', '<CR>q', 'v')
local reads = 0
local function clipboard()
  reads = reads + 1
  return { 'external' }
end
vim.g.clipboard = {
  name = 'isolated test',
  copy = { ['+'] = function() end, ['*'] = function() end },
  paste = { ['+'] = clipboard, ['*'] = clipboard },
}
vim.o.clipboard = 'unnamedplus'
keys('p"ap')
check({ type = 'paste', text = '<CR>q' }, { type = 'paste', text = 'a\nline\n' })
eq(0, reads)
vim.o.clipboard = ''

-- The real mouse reports screen rows including a winbar and columns
-- including a gutter. Only the inner rectangle maps to browser pixels.
vim.cmd.redraw()
local info = vim.fn.getwininfo(win)[1]
local w, h = info.width - info.textoff, info.height
local function mouse(button, what, x, y)
  api.nvim_input_mouse(
    button,
    what,
    '',
    0,
    info.winrow - 1 + info.winbar + y,
    info.wincol - 1 + info.textoff + x
  )
  local key = vim.fn.getchar(0)
  assert(type(key) == 'string', 'expected a mouse event')
  return key
end
local function dispatch(...)
  api.nvim_feedkeys(mouse(...), 'mtx', false)
end
local function at(action_name, x, y, button)
  return { type = 'mouse', action = action_name, x = (x + 0.5) / w, y = (y + 0.5) / h, button = button }
end
vim.o.mousetime = 4000
dispatch('left', 'press', 0, 0)
check()
dispatch('left', 'release', 0, 0)
check(at('click', 0, 0, 'left'))
dispatch('left', 'press', 0, 0)
dispatch('left', 'release', 0, 0)
local double_click = at('click', 0, 0, 'left')
double_click.count = 2
check(double_click)
eq('n', api.nvim_get_mode().mode)
for _, button in ipairs({ 'right', 'middle' }) do
  dispatch(button, 'press', 3, 1)
  dispatch(button, 'release', 3, 1)
  check(at('click', 3, 1, button))
end
dispatch('left', 'press', 2, 2)
dispatch('left', 'drag', 4, 5)
dispatch('left', 'release', w - 1, h - 1)
check(at('down', 2, 2, 'left'), at('move', 4, 5, 'left'), at('up', w - 1, h - 1, 'left'))
dispatch('wheel', 'down', 3, 4)
local wheel = at('wheel', 3, 4)
wheel.dx, wheel.dy = 0, 100
check(wheel)
dispatch('left', 'press', 0, -1)
dispatch('left', 'release', 0, -1)
dispatch('left', 'press', -1, 0)
dispatch('left', 'release', -1, 0)
dispatch('left', 'press', 1, 1)
dispatch('left', 'release', 7, 1)
check()
api.nvim_feedkeys('i' .. mouse('wheel', 'up', 3, 4) .. vim.keycode('<Esc>'), 'mtx', false)
wheel.dy = -100
check(wheel)

-- Native window commands must keep working. Never deliver an old drag,
-- a callback from a hidden tab, or a key pressed in a duplicate window.
dispatch('left', 'press', 3, 3)
keys('i<C-w>l')
eq(base, api.nvim_get_current_win())
eq(false, modes[#modes])
handle.capture(true)
eq(false, modes[#modes])
keys('<C-w>h')
eq(win, api.nvim_get_current_win())
dispatch('left', 'release', 3, 3)
vim.cmd('split')
keys('ijq')
check()
vim.cmd('close')
eq(win, api.nvim_get_current_win())
keys('k')
check('ArrowUp')

local replacement = action('new mapping')
vim.keymap.set('n', 'r', replacement, { buffer = buf })
keys('q')
eq('close', local_actions[#local_actions])
handle.capture(true)
handle.detach()
keys('r')
eq('new mapping', local_actions[#local_actions])
eq(1, #api.nvim_buf_get_keymap(buf, 'n'))
eq(0, #api.nvim_buf_get_keymap(buf, 'i'))
check()
assert(vim.paste == global_paste)
print('Live keyboard, literal text, register paste, mouse and input lifetime passed')
