-- Exercise actual task and chat keys with in-memory responses only.
local api = vim.api
local jobs = require('compos.jobs')
local state, tasks, chats = require('compos.state'), require('compos.tasks'), require('compos.chats')
local group = { id = 'grp:owner-test', name = 'Job Applications', dir = '' }
local task = {
  id = 't-000101-000000-001',
  group = group.id,
  project = 'applications',
  title = 'Example application',
  source = 'https://example.org/jobs/42',
  state = 'todo',
}
local one =
  { id = 'chat:946684800:1', title = 'Original', group = group.id, state = 'done', task_id = task.id }
local two = vim.tbl_extend('force', one, { id = 'chat:946684800:2', title = 'Replacement' })
local function ambiguous(job, rows)
  local chat, err = jobs.owner(job, rows)
  assert(not chat and err, vim.inspect({ job, rows }))
end
local function assigned(to)
  return vim.tbl_extend('force', task, { assignee = to })
end
assert(jobs.owner(task, { one }) == one)
assert(jobs.owner(assigned(two.id), { one, two }) == two)
assert(not jobs.owner(task, {}))
ambiguous(task, { one, two })
ambiguous(task, { one, vim.tbl_extend('force', one, { task_id = 'other' }) })
ambiguous(assigned(one.id), { one, vim.deepcopy(one) })
ambiguous(assigned(two.id), { one })
ambiguous(assigned('human'), { one })
ambiguous(assigned(one.id), { vim.tbl_extend('force', one, { state = 'archived' }) })
ambiguous(task, { vim.tbl_extend('force', one, { group = 'grp:foreign' }) })

local rows, sent, menu, s = {}, {}
local c = require('compos.controller')
local new = c.new
c.new = function(config)
  s = new(config)
  return s
end
state.load = function()
  return { groups = {} }
end
state.save = function() end
require('compos.rpc').request = function()
  error('Unexpected RPC')
end
tasks.list = function(cb)
  cb(nil, { group })
end
tasks.list_tasks = function(_, cb)
  cb(nil, { vim.deepcopy(task) }, {}, {})
end
chats.list = function(_, cb)
  cb(nil, vim.deepcopy(rows))
end
chats.read = function(_, id, cb)
  for _, row in ipairs(rows) do
    if row.id == id then
      cb(nil, vim.tbl_extend('force', row, { text = 'Previous conversation' }))
      return
    end
  end
  cb('Missing')
end
chats.assign = function()
  error('Unexpected assignment')
end
chats.send = function(gid, id, text, opts, cb)
  assert(gid == group.id)
  sent[#sent + 1] = { id = id, text = text, opts = opts }
  cb('Test rejected before delivery')
end
vim.ui.select = function(_, _, cb)
  menu = cb
end
local function press(key)
  local m = vim.fn.maparg(key, 'n', false, true)
  assert(m.callback, key)
  m.callback()
  vim.cmd('stopinsert')
end
local function draft()
  assert(s.composing and api.nvim_get_current_win() == s.wins.composer)
  return table.concat(api.nvim_buf_get_lines(s.buffers.composer, 0, -1, false), '\n')
end
local function type_draft(value)
  api.nvim_buf_set_lines(s.buffers.composer, 0, -1, false, { value })
end
vim.o.columns, vim.o.lines = 172, 41
local compos = require('compos')
compos.setup({ refresh_ms = 60000, chat_ms = 60000, question_notifications = false, inbox = false })
compos.jobs()
assert(s.task.id == task.id)

-- A new route appeared between confirmation and action. Neither assignment
-- nor a new chat should be sent. A draft cannot silently change recipients.
press('m')
assert(menu)
rows = { one }
compos.refresh()
menu('Confirm')
assert(not s.composing and s.tab == 'Pending')
press('i')
type_draft('only for the original')
rows = { two }
compos.refresh()
press('<C-s>')
assert(#sent == 0 and draft() == 'only for the original')
press('q')
press('i')
assert(draft() == '')
type_draft('only for replacement')
task.assignee = two.id
compos.refresh()
press('<C-s>')
assert(#sent == 0 and draft() == 'only for replacement')
press('q')
task.assignee = nil
rows = { one }
compos.refresh()
press('i')
assert(draft() == 'only for the original')
press('<C-s>')
assert(#sent == 1 and sent[1].id == one.id and sent[1].opts.expected_assignee == '')
assert(sent[1].text:find(task.id, 1, true))
press('q')

-- Opening a draft without an owner never permits a second worker if
-- another session links this task before Ctrl+S.
rows = {}
compos.refresh()
press('i')
type_draft('unassigned')
rows = { one }
compos.refresh()
press('<C-s>')
assert(#sent == 1 and draft() == 'unassigned')
press('q')
task.assignee = 'human'
compos.refresh()
press('i')
assert(not s.composing and #sent == 1)
task.assignee = one.id
one.state = 'stopped'
compos.refresh()
press('m')
assert(s.tab == 'Agents' and s.chat.id == one.id and not s.composing and #sent == 1)
s:change_tab('Pending', { kind = 'task', id = task.id })
press('i')
assert(s.tab == 'Agents' and s.chat.id == one.id and draft() == '' and #sent == 1)
type_draft('verify saved answers')
press('<C-s>')
assert(#sent == 2 and sent[2].id == one.id and sent[2].opts.from_chat)
assert(sent[2].opts.expected_assignee == one.id and sent[2].text:find(task.id, 1, true))
press('q')
-- Opening from Agents directly uses the same verified task context.
press('i')
assert(draft() == 'verify saved answers')
task.assignee = two.id
rows = { one, two }
compos.refresh()
press('<C-s>')
assert(#sent == 2 and draft() == 'verify saved answers')
press('q')
compos.close()
print('Task owner identity, stale confirmation, relinking and stopped chat routing passed')
