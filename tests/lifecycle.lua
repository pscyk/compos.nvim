-- nvim --headless -u NONE -i NONE -n --cmd 'set rtp^=.' -l tests/lifecycle.lua
-- The daemon and navigation storage are mocked. Actual tabs, mappings and
-- autocommands exercise Neovim's close, resize and callback ordering.
local api = vim.api
local compos = require('compos')
local controller = require('compos.controller')
local layout = require('compos.layout')
local tasks = require('compos.tasks')
local chats = require('compos.chats')
local state = require('compos.state')
require('compos.rpc').request = function()
  error('Unexpected daemon request')
end
state.load = function()
  return { groups = {} }
end
state.save = function()
  return true
end

local jobs = { id = 'grp:one', name = 'Openings', dir = '' }
local other = { id = 'grp:two', name = 'Practice', dir = '' }
local groups = { jobs, other }
local roles = {
  { id = 'a', title = 'Pending', project = 'applications', state = 'todo' },
  { id = 'b', title = 'Earlier', project = 'applications', state = 'done', applied = true },
  { id = 'c', title = 'Later', project = 'applications', state = 'done', applied = true },
}
local thread = { id = 'chat:one', title = 'Original', state = 'done' }
tasks.list = function(cb)
  cb(nil, groups)
end
tasks.list_tasks = function(id, cb)
  cb(nil, id == jobs.id and roles or {})
end
chats.list = function(_, cb)
  cb(nil, { thread })
end
chats.read = function(_, id, cb)
  cb(nil, { id = id, text = 'Transcript' })
end

vim.cmd('runtime plugin/compos.lua')
vim.o.columns, vim.o.lines = 185, 42
local original = api.nvim_get_current_tabpage()
-- Capture the controller to advance polling explicitly between timer ticks.
local session, new = nil, controller.new
controller.new = function(opts)
  session = new(opts)
  return session
end
compos.setup({ refresh_ms = 60000, chat_ms = 30000 })
controller.new = new

local function press(pane, key)
  assert(layout.focus(session, pane), 'Missing pane ' .. pane)
  local map = vim.fn.maparg(key, 'n', false, true)
  assert(map.callback, 'Missing key ' .. key .. ' in ' .. pane)
  map.callback()
  vim.cmd('stopinsert')
end

local function wait_for(label, predicate)
  assert(vim.wait(1000, predicate, 5), label)
end

local function detached()
  wait_for('Dashboard still attached', function()
    return not session.page and not session.timer
  end)
  for _, w in ipairs(api.nvim_list_wins()) do
    assert(not vim.b[api.nvim_win_get_buf(w)].compos_pane, 'Orphaned Compos window')
  end
end

-- A group can contain applications even when its name is not Job Applications.
compos.open(jobs.name, 'Applied')
assert(session.tab == 'Applied' and session.task.id == 'b')
-- Use real Normal-mode keys. Detail should be ordinary read-only text,
-- including numeric counts, until Backspace explicitly returns to Board.
local function normal(keys)
  api.nvim_feedkeys(vim.keycode(keys), 'mx', false)
end
local function detail_motions()
  local tab, selected = session.tab, vim.deepcopy(session.selected)
  press('board', '<CR>')
  local w = session.wins.detail
  assert(api.nvim_get_current_win() == w)
  local line = assert(
    vim.iter(ipairs(api.nvim_buf_get_lines(session.buffers.detail, 0, -1, false))):find(function(_, text)
      return #text >= 7
    end)
  )
  api.nvim_win_set_cursor(w, { line, 3 })
  for _, move in ipairs({ { 'l', 4 }, { 'h', 3 }, { '2l', 5 }, { '3h', 2 } }) do
    normal(move[1])
    assert(api.nvim_get_current_win() == w, 'Detail lost focus after ' .. move[1])
    assert(api.nvim_win_get_cursor(w)[2] == move[2], 'Wrong column after ' .. move[1])
    assert(session.tab == tab and vim.deep_equal(session.selected, selected))
  end
  normal('<BS>')
  assert(api.nvim_get_current_win() == session.wins.board)
end
detail_motions()
normal('lh')
assert(session.tab == 'Applied')
normal(']t')
assert(session.tab == 'Review')
normal('[t')
assert(session.tab == 'Applied')

-- The entire question batch makes one notification even if the filtered
-- board has no matching rows. Only successful, visible snapshots count.
local notices = {}
local old_notify, old_list = package.loaded.notify, tasks.list_tasks
package.loaded.notify = {
  notify = function(body, _, opts)
    assert(opts.timeout >= 4000 and opts.hide_from_history)
    table.insert(notices, body)
  end,
}
local one = { id = 'one', question = 'Which day?', task = 'a' }
local two = { id = 'two', question = 'Which time?', task = 'a' }
local open = { one, one, two }
tasks.list_tasks = function(id, cb)
  cb(nil, roles, open)
end
local win = api.nvim_get_current_win()
session:refresh(true)
assert(#notices == 1 and notices[1]:find('2 questions') and notices[1]:find('2  Pending'))
assert(api.nvim_get_current_win() == win and session.tab == 'Applied')
open = { two, one }
session:refresh(true)
open = nil
session:refresh(true)
open = { one, two }
session:refresh(true)
assert(#notices == 1)
open = {}
session:refresh(true)
open = { two }
api.nvim_set_current_tabpage(original)
session:refresh(true)
assert(#notices == 1)
api.nvim_set_current_tabpage(session.page)
session:refresh(true)
assert(#notices == 2 and notices[2]:find(two.question, 1, true))
open = { two, { id = 'one', question = 'New prompt?', task = 'a' } }
local old_chats = chats.list
chats.list = function(_, cb)
  cb('offline')
end
session:refresh(true)
assert(#notices == 2)
chats.list = old_chats
session:refresh(true)
assert(#notices == 3 and notices[3]:find('New prompt?', 1, true))
tasks.list_tasks, package.loaded.notify = old_list, old_notify

-- Repeated polls must leave unchanged window-local status bars alone.
-- OptionSet also fires when the same string is assigned a second time.
local writes = 0
local observe = api.nvim_create_autocmd('OptionSet', {
  pattern = 'statusline',
  callback = function()
    writes = writes + 1
  end,
})
session:render()
session:render()
assert(writes == 0, 'A refresh rewrote unchanged status bars: ' .. writes)
session:change_tab('Agents')
assert(vim.wo[session.wins.detail].statusline:find(' CHAT '))
assert(vim.wo[session.wins.detail].winbar:find('summary'))
detail_motions()
local after_switch = writes
session:render()
assert(writes == after_switch, 'An unchanged chat rewrote its bar')
session:change_tab('Applied')
assert(vim.wo[session.wins.detail].statusline:find('edit'))
assert(vim.wo[session.wins.detail].winbar == '')
api.nvim_del_autocmd(observe)
press('board', 'j')
assert(session.task.id == 'c')
session:switch(other)
session:switch(jobs)
assert(session.tab == 'Applied' and session.task.id == 'c', 'Lost selection on group switch')

-- A delayed group lookup must not let a prompt escape to the old workspace.
local list_tasks, old_poll = tasks.list_tasks
tasks.list_tasks = function(_, cb)
  old_poll = cb
end
session:refresh(true)
tasks.list_tasks = list_tasks
local list, pending = tasks.list, {}
tasks.list = function(cb)
  pending[#pending + 1] = cb
end
compos.open(other.name)
press('board', 'r')
assert(#pending == 1, 'Refresh replaced an in-flight target')
press('board', 'C')
assert(not session.composing, 'Opened a draft for the previous workspace')
session:write(function()
  error('Wrong workspace for write')
end)
pending[1]('Temporary outage')
assert(not session.online)
old_poll(nil, roles)
assert(not session.online, 'Old workspace poll made a failed target writable')
session:write(function()
  error('Stale poll enabled a write')
end)
compos.refresh()
session.next_connect = 0
session:tick()
assert(#pending == 2, 'Started overlapping reconnects')
pending[2](nil, groups)
assert(session.online and session.group.id == other.id and not session.error)

-- Keep a folder request through reconnect. Do not open UI on another tab.
local prompts = 0
vim.ui.input = function(_, cb)
  prompts = prompts + 1
  cb(nil)
end
compos.folder(vim.uv.os_tmpdir())
pending[3]('Another outage')
session.next_connect = 0
session:tick()
api.nvim_set_current_tabpage(original)
pending[4](nil, groups)
assert(prompts == 0, 'Prompt interrupted an unrelated tab')
api.nvim_set_current_tabpage(session.page)
wait_for('Folder prompt was lost on reconnect', function()
  return prompts == 1
end)
tasks.list = list

-- Read a real detail buffer through the public keys. An old response may
-- arrive after collapse or after the entire chat has been replaced.
local output, call_count = nil, 0
local previous_reader = chats.read
chats.read = function(_, id, cb)
  cb(nil, {
    id = id,
    text = 'preview',
    parts = {
      { 'user', 'assignment body', 'agent', 0 },
      { 'prose', string.rep('A long paragraph before the tools. ', 12), 15 },
      { 'tool', 'first tool', '1', 'done', 46 },
      { 'tool', 'second tool', '2', 'done', 2100 },
      { 'tool', 'failed call', '3', 'failed', 5 },
      { 'prose', 'Final answer', 609 },
    },
  })
end
chats.tool_result = function(_, _, id, cb)
  assert(id == '1')
  output, call_count = cb, call_count + 1
end
local function detail()
  return table.concat(api.nvim_buf_get_lines(session.buffers.detail, 0, -1, false), '\n')
end
local function focus_item(kind)
  assert(layout.focus(session, 'detail'))
  for _, e in ipairs(session.items.detail) do
    if e.kind == kind then
      api.nvim_win_set_cursor(0, { e.line, 0 })
      require('compos.actions').on_cursor(session, 'detail')
      return
    end
  end
  error('Missing entry ' .. kind)
end
session:change_tab('Agents')
assert(detail():find('2 tool calls') and detail():find('failed call') and not detail():find('46ms'))
focus_item('notice')
press('detail', 'za')
assert(detail():find('│ assignment body'))
press('detail', '<CR>')
focus_item('calls')
press('detail', '<CR>')
assert(detail():find('first tool') and call_count == 0)
focus_item('tool')
press('detail', 'za')
assert(detail():find('Loading result'))
press('detail', 'za')
output(nil, { text = 'obsolete' })
assert(not detail():find('obsolete'))
press('detail', '<CR>')
output(
  nil,
  { text = [[{"_meta":null,"content":[{"text":"alpha\nbeta","type":"text"}],"structuredContent":null}]] }
)
wait_for('Tool result', function()
  return detail():find('│ alpha')
end)
assert(detail():find('│ alpha') and detail():find('│ beta') and not detail():find('structuredContent'))
session:read_chat()
assert(detail():find('│ beta') and call_count == 2)
for _, size in ipairs({ 82, 185 }) do
  vim.o.columns = size
  vim.cmd('doautocmd VimResized')
  wait_for('Reflow', function()
    return session.small == (size < 96)
  end)
  assert(
    api.nvim_get_current_win() == session.wins.detail and vim.fn.getline('.'):find('first tool'),
    'Lost tool focus on reflow'
  )
end
api.nvim_win_set_cursor(0, { vim.fn.line('.') + 2, 0 })
press('detail', 'za')
assert(not detail():find('│ beta') and vim.fn.getline('.'):find('first tool'))
press('detail', 'za')
session:change_tab('Applied')
output(nil, { text = 'wrong chat' })
chats.read = previous_reader
assert(not detail():find('wrong chat') and not session.opened_tools)

-- A poll may replace the selected row while a user is typing.
session:change_tab('Agents')
press('board', 'i')
api.nvim_buf_set_lines(0, 0, -1, false, { 'Unsent reply' })
local first = thread
thread = { id = 'chat:two', title = 'Replacement', state = 'idle' }
session:refresh(true)
assert(not session.composing and session.chat.id == thread.id)
press('board', 'i')
assert(vim.fn.getline(1) == '', 'Reply leaked to a different chat')
press('composer', 'q')
thread = first
session:refresh(true)
press('board', 'i')
assert(vim.fn.getline(1) == 'Unsent reply', 'Lost original reply')

-- An uncertain send retains the draft but polling never retries it.
local sends, reply, late_read = 0
chats.send = function(gid, id, text, _, cb)
  assert(gid == other.id and id == first.id and text == 'Unsent reply')
  sends = sends + 1
  reply = cb
end
press('composer', '<C-s>')
reply('Compos timed out. Result unknown.')
assert(session.error and session.composing and vim.fn.getline(1) == 'Unsent reply')
session:tick()
assert(sends == 1 and not session.writing, 'Retried an uncertain send')

-- A successful reply also clears a draft reopened during the request.
press('composer', '<C-s>')
press('composer', 'q')
press('board', 'i')
assert(vim.fn.getline(1) == 'Unsent reply')
reply(nil, { id = first.id, delivery = 'sent' })
assert(not session.composing, 'Already acknowledged draft is still displayed')
press('board', 'i')
assert(vim.fn.getline(1) == '', 'Reopening recovered an acknowledged message')
api.nvim_buf_set_lines(0, 0, -1, false, { 'Unsent reply' })
press('composer', '<C-s>')
press('composer', 'q')
press('board', 'i')
api.nvim_buf_set_lines(0, 0, -1, false, { 'Another draft' })
reply(nil, { id = first.id, delivery = 'sent' })
assert(session.composing and vim.fn.getline(1) == 'Another draft', 'Late acknowledgement erased an edit')
api.nvim_buf_set_lines(0, 0, -1, false, { 'Unsent reply' })

-- Closing the tab during a send should neither reopen it nor resend a draft.
chats.read = function(_, _, cb)
  late_read = cb
end
session:read_chat()
press('composer', '<C-s>')
assert(sends == 4)
vim.cmd('tabclose')
detached()
late_read(nil, { id = first.id, text = 'Stale transcript' })
reply(nil, { id = first.id, delivery = 'sent' })
assert(not compos.status().active and not session.writing)
assert(not session.chat or session.chat.text ~= 'Stale transcript')
compos.open(other.name, 'Agents')
press('board', 'i')
assert(vim.fn.getline(1) == '', 'Sent reply came back as an unsent draft')
press('composer', 'q')

-- The detail split moves below a narrow board, then back alongside it.
vim.o.columns = 82
vim.cmd('doautocmd VimResized')
wait_for('Narrow layout', function()
  return session.small
end)
press('board', '<CR>')
assert(vim.fn.winlayout()[1] == 'col')
vim.o.columns = 185
vim.cmd('doautocmd VimResized')
wait_for('Wide layout', function()
  return not session.small
end)
assert(vim.fn.winlayout()[1] == 'row')

-- Native window commands can remove the board without :ComposClose.
assert(layout.focus(session, 'board'))
vim.cmd('quit')
detached()
assert(api.nvim_get_current_tabpage() == original)
compos.open(jobs.name)
vim.cmd('enew')
local replacement = api.nvim_get_current_buf()
api.nvim_buf_set_lines(replacement, 0, -1, false, { 'Keep this edit' })
detached()
assert(api.nvim_get_current_buf() == replacement and vim.fn.getline(1) == 'Keep this edit')
assert(api.nvim_tabpage_is_valid(original))

-- Cleanup triggered in the background must leave the current tab alone.
compos.open(jobs.name)
local board = session.wins.board
api.nvim_set_current_tabpage(original)
api.nvim_win_close(board, true)
detached()
assert(api.nvim_get_current_tabpage() == original)
assert(
  vim.bo[replacement].modified and api.nvim_buf_get_lines(replacement, 0, 1, false)[1] == 'Keep this edit'
)
print('compos.nvim lifecycle tests passed')
