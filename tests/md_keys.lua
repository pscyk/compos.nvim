-- Exercise both Markdown surfaces in scratch buffers, without a daemon.
local api = vim.api
local actions = require('compos.actions')
local keys = require('compos.md_keys')
local display = require('compos.md_display')
vim.g.mapleader = ' '
require('compos.layout').status = function() end

local function config(bindings)
  return require('compos.config').resolve({ markdown = { keys = bindings } })
end
assert(keys.get(nil, 'ask') == 'g!')
assert(keys.get(config({ ask = false }), 'ask') == false)
assert(keys.get(config(false), 'menu') == false)
keys.validate(nil)
keys.validate(false)
keys.validate(keys.defaults)
keys.validate({ ask = 'g+', task = 'g!' })
for _, bad in ipairs({
  true,
  { missing = 'gT' },
  { menu = '' },
  { menu = string.rep('b', 51) },
  { task = true },
  { copy = '<fake-key>' },
  { ask = 'g+' },
  { task = 'g!' .. 't' },
  { task = 'gK' },
  { redo = '<C-m>' },
  { apply = 'gb' },
  { apply = '[w' },
  { peek = ']w' },
  { task = 'g' },
  { ask = 'iw' },
  { ask = 'a' },
  { task = '<leader>m', menu = '<Space>m' },
}) do
  local ok, err = pcall(keys.validate, bad)
  assert(not ok and err:find('markdown.keys', 1, true), vim.inspect(bad))
end

local function mapped(key, mode)
  local m = vim.fn.maparg(key, mode or 'n', false, true)
  return m.buffer == 1 and m.callback or nil
end

local function press(key)
  api.nvim_feedkeys(vim.keycode(key), 'mx', false)
end

local original = api.nvim_get_current_buf()
local function surface(pane, bindings)
  local b = api.nvim_create_buf(false, true)
  api.nvim_set_current_buf(b)
  local doc = {
    pane = pane,
    buf = b,
    win = api.nvim_get_current_win(),
    gid = 'test',
    name = 'note.md',
    path = '/tmp/note.md',
    lines = { 'Whole paragraph' },
    rows = { { kind = 'text', source = 1, first = 1, last = 1 } },
    first = { 1 },
    unchecked = {},
    ambiguous = {},
    task_map = {},
  }
  api.nvim_buf_set_lines(b, 0, -1, false, doc.lines)
  local s = {
    tab = pane == 'board' and 'Overview' or 'Files',
    file = { path = doc.path, text = doc.lines[1] },
    dash_info = { md_path = doc.path },
    dash_md = doc.lines[1],
    md_doc = doc,
    wins = { [pane] = doc.win },
    buffers = { [pane] = b },
    page = api.nvim_get_current_tabpage(),
    items = {},
    group = { id = doc.gid },
    config = config(bindings),
    active = function()
      return true
    end,
    message = function(self, text)
      self.notice = text
    end,
  }
  actions.maps(s, b, pane)
  actions.view_maps(s, b, pane)
  return s, doc
end

local custom = {
  ask = '<leader>aq',
  task = 'gT',
  menu = 'g%',
  edit = 'gE',
  peek = false,
  link = 'gL',
  apply = 'gY',
  discard = 'gZ',
  copy = false,
}
keys.validate(custom)
local s, doc = surface('detail', custom)
assert(mapped(custom.ask) and mapped(custom.ask, 'x') and mapped('gT') and mapped('gT', 'x'))
assert(not mapped('g!', 'x') and not mapped('g+') and not mapped('K') and not mapped('gx'))
assert(mapped('gL') and not mapped('gs') and not mapped('d'))
assert(not mapped('i', 'x') and not mapped('a', 'x') and not mapped('i', 'o'))
local footer = api.nvim_eval_statusline(display.footer(doc, 200, s.config), { maxwidth = 200 }).str
assert(footer:find('g% actions', 1, true) and footer:find('gT task') and not footer:find('peek'), footer)

local selected
actions.ask_markdown = function(_, selection)
  selected = selection.text
end
for _, sequence in ipairs({ '<leader>aqiw', 'viw<leader>aq' }) do
  selected = nil
  press(sequence)
  assert(
    vim.wait(250, function()
      return selected == 'Whole'
    end),
    tostring(selected)
  )
end
local task_title
vim.ui.input = function(opts)
  task_title = opts.default
end
press('viwgT')
assert(
  vim.wait(250, function()
    return task_title == 'Whole'
  end),
  tostring(task_title)
)

local menu
vim.ui.select = function(items, opts)
  menu = {}
  for _, choice in ipairs(items) do
    menu[choice.command] = vim.trim(opts.format_item(choice))
  end
end
press('g%')
assert(menu.task:find('^gT ') and menu.peek:find('^Peek') and menu.copy:find('^Yank'))
vim.ui.input = function(_, callback)
  callback('A different line')
end
press('gE')
assert(doc.patch)
local review = display.footer(doc, 200, s.config)
assert(review:find('gY') and review:find('gZ') and not review:find('gy'))
press('gE')
assert(s.notice:find('gY apply') and s.notice:find('gZ discard'), s.notice)
press('g%')
assert(menu.apply:find('^gY ') and menu.discard:find('^gZ '))
press('gZ')
assert(not doc.patch)

-- Leave a user replacement untouched while removing both of our mappings.
local replacement = function() end
vim.keymap.set('n', 'gT', replacement, { buffer = doc.buf })
s.tab = 'Tasks'
actions.view_maps(s, doc.buf, doc.pane)
assert(mapped('gT') == replacement and not mapped('gT', 'x'))
assert(not mapped(custom.ask) and not mapped(custom.ask, 'x') and mapped('d'))
s.tab = 'Files'
actions.view_maps(s, doc.buf, doc.pane)
assert(mapped('gT') == replacement and mapped('gT', 'x'))

s, doc = surface('board', custom)
assert(mapped('gK') and not mapped('K') and mapped('gL') and not mapped('gx') and mapped('gs'))
s.dash_text_mode = false
actions.view_maps(s, doc.buf, doc.pane)
assert(mapped('K') and not mapped('gK') and not mapped('gL') and mapped('gx'))

s, doc = surface('board', { peek = 'gH', link = false })
assert(mapped('gK') and not mapped('K') and not mapped('gx'))
press('gH')
assert(doc.peek and doc.peek.lines[1][1]:find('gH close'))
press('gH')
assert(not doc.peek)

s, doc = surface('board', false)
for _, key in pairs(keys.defaults) do
  assert(not mapped(key) and not mapped(key, 'x'), key)
end
assert(mapped('i') and mapped('<CR>') and mapped('gK'))
doc.patch = { source = 1 }
doc.rows[1].checked = false
assert(keys.review(s.config) == '   Enter actions')
assert(display.footer(doc, 100, s.config):find('Enter'))
menu = nil
press('<CR>')
assert(menu and menu.apply:find('^Apply edit') and menu.discard:find('^Discard edit'))
api.nvim_set_current_buf(original)
assert(not mapped('gT') and not mapped(custom.ask, 'x'))
print('Markdown shortcut configuration and cleanup passed')
