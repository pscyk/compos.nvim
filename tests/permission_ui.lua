-- Simulate the user's global Barbar shortcut and actual queued keystrokes.
-- Run in a throwaway Neovim process only. No real permission is requested.
local api = vim.api
local c = require('compos')
local state = require('compos.state')
local tasks = require('compos.tasks')
local chats = require('compos.chats')
local permissions = require('compos.permissions')
local group = { id = 'grp:perm', name = 'Inbox' }
local other = { id = 'chat:2', state = 'idle', title = 'Unrelated' }
local chat = { id = 'chat:1', title = 'Test PDF' }
local function pending(revision)
  chat.permission = revision
      and { title = 'Remove temporary PDF', revision = revision, allow = true, deny = true }
    or nil
  chat.kind = revision and 'permission' or nil
  chat.state = revision and 'blocked' or 'done'
  chat.attention = revision and true or nil
end
local closed, sent = 0, {}
vim.keymap.set('n', '<C-c>', function()
  closed = closed + 1
end, { desc = 'BufferClose' })
state.load = function()
  return { groups = {} }
end
state.save = function() end
tasks.list = function(cb)
  cb(nil, { group })
end
tasks.list_tasks = function(_, cb)
  cb(nil, {})
end
chats.list = function(_, cb)
  cb(nil, { chat, other })
end
chats.read = function(_, id, cb)
  local row = vim.deepcopy(id == chat.id and chat or other)
  row.text = 'Example transcript'
  cb(nil, row)
end
require('compos.rpc').request = function()
  error('No live RPC allowed')
end
permissions.respond = function(gid, id, p, decision, cb)
  assert(gid == group.id and id == chat.id and chat.permission and chat.permission.revision == p.revision)
  sent[#sent + 1] = decision
  pending(nil)
  cb(nil, { delivery = 'sent', decision = decision })
end
local function keys(k)
  api.nvim_feedkeys(vim.keycode(k), 'mx', false)
end
local function text(w)
  return table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(w), 0, -1, false), '\n')
end
vim.o.columns = 190
vim.o.lines = 46
vim.o.timeoutlen = 100
c.setup({ refresh_ms = 60000, chat_ms = 60000 })
c.open(group.name, 'Agents')
local original = api.nvim_get_current_win()
local function pane(name)
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    if vim.b[api.nvim_win_get_buf(w)].compos_pane == name then
      return w
    end
  end
end
local detail = pane('detail')
assert(pane('board') == original)
keys('<C-c>')
assert(closed == 0 and api.nvim_get_current_win() == original and #sent == 0)
pending('a')
c.refresh()
assert(text(detail):find('Ctrl+C', 1, true))
keys('<C-c>')
assert(text(0):find('Ctrl+Y', 1, true) and text(0):find('Remove temporary PDF'))
vim.wait(200)
keys('<Esc>')
assert(#sent == 0 and api.nvim_get_current_win() == original)
keys('<CR>')
assert(api.nvim_get_current_win() == detail)
keys('<C-c><C-y>')
assert(#sent == 1 and sent[1] == 'allow_once' and api.nvim_get_current_win() == detail)
assert(not text(detail):find('Ctrl+C', 1, true))
pending('b')
c.refresh()
keys('<C-c>')
pending('c')
c.refresh()
keys('<C-y>')
assert(#sent == 1, 'Old approval targeted a replacement request')
keys('<BS>')
keys('<C-c><C-n>')
assert(#sent == 2 and sent[2] == 'reject_once' and closed == 0)
-- An already-open reply draft stays intact while the request is reviewed.
keys('i')
local draft = api.nvim_get_current_win()
assert(draft == pane('composer'))
api.nvim_buf_set_lines(0, 0, -1, false, { 'Do not send' })
pending('d')
c.refresh()
keys('<C-c>')
assert(text(0):find('Ctrl+N', 1, true))
keys('<C-c>')
assert(api.nvim_get_current_win() == draft and text(draft) == 'Do not send' and #sent == 2)
keys('q')
-- Rail cursor may indicate a different chat from the board selection.
api.nvim_set_current_win(pane('rail'))
keys('G<C-c><C-y>')
assert(#sent == 2 and closed == 0)
pending(nil)
c.close()
keys('<C-c>')
assert(closed == 1, 'The global mapping changed')
print('Permission UI tests passed')
