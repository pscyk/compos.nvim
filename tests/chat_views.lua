-- Neovim windows, mappings and status formatting. No model requests.
local api = vim.api
local c = require('compos')
local bar = require('compos.chatbar')
local tasks = require('compos.tasks')
local chats = require('compos.chats')
local state = require('compos.state')
state.load = function()
  return { groups = {} }
end
state.save = function() end
require('compos.rpc').request = function()
  error('Unexpected daemon call')
end

local group = { id = 'grp:views', name = 'Views', dir = '/tmp/project' }
local first = {
  id = 'chat:one',
  title = 'Build 100% 完了',
  state = 'done',
  model = 'test-model',
  effort = 'medium',
  connector = 'jobs-codex',
}
local second = { id = 'chat:two', title = 'Empty chat', state = 'idle' }
tasks.list = function(cb)
  cb(nil, { group })
end
tasks.list_tasks = function(_, cb)
  cb(nil, {})
end
chats.list = function(_, cb)
  cb(nil, { first, second })
end
local sample = {
  text = 'fixture',
  turns = 1,
  bytes = 2048,
  summary = 'A saved summary',
  parts = {
    { 'user', 'Check results', false, 0 },
    { 'prose', 'Reviewing the report.', 15 },
    { 'tool', 'scan files', 'one', 'done', 21 },
    { 'tool', 'read file', 'two', 'done', 54 },
    { 'prose', 'All checks passed.', 77 },
    { 'meta', 'turn 1.5s', 100 },
  },
}
chats.read = function(_, id, cb)
  if id == first.id then
    cb(nil, vim.tbl_extend('force', first, sample))
  else
    cb(nil, vim.tbl_extend('force', second, { text = '', turns = 0, default_model = 'group-default' }))
  end
end
vim.o.columns, vim.o.lines = 183, 40
vim.cmd('runtime plugin/compos.lua')
c.setup({ refresh_ms = 60000, chat_ms = 60000 })
c.open(group.name, 'Agents')
local function pane(name)
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if vim.b[api.nvim_win_get_buf(win)].compos_pane == name then
      return win
    end
  end
end
local win = assert(pane('detail'))
local board = assert(pane('board'))
local function body()
  return table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false), '\n')
end
local function keys(k)
  api.nvim_feedkeys(vim.keycode(k), 'mx', false)
end
local function rendered(format, width, header)
  return api.nvim_eval_statusline(format, { winid = win, maxwidth = width, use_winbar = header }).str
end
local function footer()
  return rendered(vim.wo[win].statusline, api.nvim_win_get_width(win), false)
end
assert(c.status().chat_view == 'info')
local line = footer()
for _, token in ipairs({ 'CHAT', 'LLM test-model', 'medium', 'LANE jobs-codex', '2.0 kB' }) do
  assert(line:find(token, 1, true), line)
end
assert(not line:find('DETAIL') and not line:find('MODE'))
local top = rendered(vim.wo[win].winbar, api.nvim_win_get_width(win), true)
assert(top:find(first.title, 1, true) and top:find('1 turn') and top:find('summary  info  log'), top)
assert(body():find('2 tool calls') and body():find('read file') and not body():find('scan files'))
keys('<CR>')
keys(']v')
assert(api.nvim_get_current_win() == win and c.status().chat_view == 'log')
assert(body():find('scan files') and body():find('read file') and not body():find('2 tool calls'))
keys(']v')
assert(c.status().chat_view == 'summary')
assert(body():find('Check results') and body():find('A saved summary'))
assert(not body():find('All checks') and not body():find('read file') and not body():find('turn 1'))
keys('[v')
assert(c.status().chat_view == 'log')
vim.cmd('ComposView summary')
require('compos').refresh()
assert(body():find('A saved summary') and footer():find('2.0 kB'))
keys('<BS>j')
assert(c.status().chat_view == 'info' and footer():find('group%-default %(default%)'))
assert(not footer():find('test%-model') and body():find('No messages yet'))
keys('k')
assert(c.status().chat_view == 'summary')
sample.summary = nil
sample.bytes = 3072
c.refresh()
assert(body():find('REPLY EXCERPT') and body():find('All checks passed'))
assert(footer():find('3.0 kB'))
keys('i')
local draft = api.nvim_get_current_win()
api.nvim_buf_set_lines(0, 0, -1, false, { 'unsent' })
vim.cmd('ComposView log')
assert(api.nvim_get_current_win() == draft and vim.fn.getline(1) == 'unsent')
assert(vim.wo[draft].statusline:find('DRAFT') and body():find('scan files'))
vim.cmd('stopinsert')
keys('q')
keys('[t')
assert(vim.wo[win].winbar == '' and vim.wo[win].statusline:find('DETAIL'))
assert(api.nvim_get_current_win() == board)
-- Archived chat summaries must only use the portable text.
local f = require('compos.view_text').frame(72, 20)
require('compos.transcript').render(f, {
  text = '### You\nQuestion\n### Assistant\nHidden prose\n### Status\nStored update\n### You\n',
}, nil, 'summary')
local archive = table.concat(f.lines, '\n')
assert(archive:find('Question') and archive:find('Stored update') and not archive:find('Hidden prose'))
local unsafe = '%{1+1}'
local fake = {
  group = group,
  chat = {
    id = 'a',
    title = unsafe,
    model = unsafe,
    connector = unsafe,
    cwd = unsafe,
    turns = 12,
    state = 'done',
  },
}
for _, width in ipairs({ 24, 39, 40, 58, 80, 155 }) do
  local h = rendered(bar.header(fake, width), width, true)
  local f = rendered(bar.footer(fake, width), width, false)
  assert(f:find(unsafe, 1, true) and f:find('CHAT'), f)
  if width >= 40 then
    assert(h:find('summary  info  log') and h:find(unsafe, 1, true), h)
  end
end
c.close()
print('Chat view tests passed')
