-- Real dashboard, fake RPC. Keep normal buffer editing and Visual mappings
-- out of archive navigation. No user state or model requests.
local api = vim.api
local compos = require('compos')
local chats = require('compos.chats')
local tasks = require('compos.tasks')
local state = require('compos.state')
local controller = require('compos.controller')
state.load = function()
  return { groups = {} }
end
state.save = function() end
require('compos.rpc').request = function()
  error('Unexpected request')
end
local session
local new = controller.new
controller.new = function(opts)
  session = new(opts)
  return session
end

local group = { id = 'grp:1:1', name = 'Archives' }
local function row(id, title, active)
  return { id = id, title = title, group = group.id, state = active and 'idle' or 'archived' }
end
local live = row('chat:1:2', 'Original', true)
local first = row('archive:new.chat', 'New')
local last = row('archive:older.chat', 'Older')
local key = { group = group.id, time = 12, id = first.id }
local tail = ('a line\n'):rep(60) .. 'last line'
local read_count, restore_count, reopened = 0, 0, false
tasks.list = function(cb)
  cb(nil, { group })
end
tasks.list_tasks = function(_, cb)
  cb(nil, {})
end
chats.list = function(_, cb, after)
  if after then
    assert(vim.deep_equal(after, key))
    return cb(nil, { reopened and live or last })
  end
  cb(nil, { first }, key)
end
chats.read = function(_, id, cb)
  read_count = read_count + 1
  if id == live.id then
    cb(nil, vim.tbl_extend('force', live, { text = 'Latest live message' }))
  elseif id == last.id then
    assert(not reopened, 'Tried to reread a reopened log')
    cb(
      nil,
      vim.tbl_extend('force', last, {
        text = tail,
        truncated = true,
        cursor = { offset = 200 },
        original_id = live.id,
      })
    )
  else
    cb(nil, vim.tbl_extend('force', first, { text = 'Recent archive' }))
  end
end
local finish
chats.older = function(gid, chat, cb)
  assert(gid == group.id and chat.id == last.id)
  finish = function()
    cb(nil, {
      id = last.id,
      group = group.id,
      original_id = live.id,
      text = 'Earlier\n' .. ('older\n'):rep(50),
      truncated = false,
    })
  end
end
chats.resume = function(gid, chat, cb)
  assert(gid == group.id and chat.id == last.id and chat.original_id == live.id)
  restore_count = restore_count + 1
  cb(nil, { group = gid, id = live.id, reused = reopened })
end
vim.o.columns, vim.o.lines = 175, 40
vim.cmd('runtime plugin/compos.lua')
compos.setup({ refresh_ms = 60000, chat_ms = 60000 })
compos.open(group.name, 'Agents')
local function selected(id)
  assert(compos.status().selected.id == id, vim.inspect(compos.status()))
end
local function detail()
  return table.concat(api.nvim_buf_get_lines(session.buffers.detail, 0, -1, false), '\n')
end
selected(first.id)
vim.cmd('ComposResume')
assert(restore_count == 0)
vim.cmd('ComposArchives')
selected(last.id)
assert(detail():find(':ComposOlder') and detail():find(':ComposResume'))
vim.cmd('ComposOlder')
vim.cmd('ComposArchives prev')
selected(first.id)
finish()
assert(not detail():find('Earlier'))
vim.cmd('ComposArchives next')
selected(last.id)
local win = session.wins.detail
api.nvim_set_current_win(win)
api.nvim_win_set_cursor(win, { 25, 0 })
require('compos.actions').on_cursor(session, 'detail')
assert(not session.follow)
local at = api.nvim_get_current_line()
vim.cmd('ComposOlder')
finish()
assert(detail():find('Earlier') and detail():find(':ComposLatest') and detail():find('last line'))
assert(api.nvim_get_current_line() == at and api.nvim_win_get_cursor(win)[1] > 65)
local prior = read_count
compos.refresh()
selected(last.id)
assert(read_count == prior and detail():find('Earlier'))
vim.cmd('ComposLatest')
assert(not detail():find('Earlier') and session.follow and read_count > prior)
vim.cmd('ComposArchives first')
selected(first.id)
assert(api.nvim_get_current_win() == win, 'Archive navigation moved focus')
vim.cmd('ComposArchives next')
selected(last.id)
assert(api.nvim_get_current_win() == win, 'Archive navigation moved focus')
assert(restore_count == 0)
-- The desktop reopened it while the archive preview was selected.
session.drafts['private'] = 'unsent'
reopened = true
local reads_before_reopen = read_count
compos.refresh()
selected(last.id)
session:refresh(false)
selected(last.id)
vim.cmd('ComposLatest')
assert(session.chat.original_id == live.id and session.chat.reopened and not session.chat.read_error)
assert(read_count == reads_before_reopen, 'Forced refresh read a reopened archive')
assert(restore_count == 0 and not detail():find('unsent'))
vim.cmd('ComposResume')
selected(live.id)
assert(api.nvim_get_current_win() == win, 'Resume moved focus')
assert(#session.chats == 1 and session.chats[1].id == live.id, 'Removed archive left a phantom row')
assert(restore_count == 1 and session.drafts.private == 'unsent')
assert(detail():find('Latest live message'))
vim.cmd('ComposResume')
assert(restore_count == 1)
compos.close()
print('archive navigation, stale callbacks and explicit resume passed')
