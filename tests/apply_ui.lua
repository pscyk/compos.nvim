-- No model or browser. The only direct triggers are the user's selected
-- job action and an exact apply command on that job's reply surface.
local api = vim.api
local c, controller = require('compos'), require('compos.controller')
local tasks, chats = require('compos.tasks'), require('compos.chats')
local state = require('compos.state')
local g = { id = 'grp:fixtures', name = 'Job Applications', dir = '' }
local t = {
  id = 't-000101-000000-100',
  state = 'todo',
  project = 'applications',
  title = 'Example · Engineer',
  source = 'https://job-boards.greenhouse.io/example/jobs/100',
}
local agent = { id = 'chat:946684800:19', task_id = t.id, state = 'stopped', title = 'Original conversation' }
local captured, workers = {}, {}
require('compos.rpc').request = function()
  error('unexpected RPC')
end
tasks.list = function(cb)
  cb(nil, { g })
end
tasks.list_tasks = function(_, cb)
  cb(nil, { vim.deepcopy(t) }, {}, {})
end
chats.list = function(_, cb)
  cb(nil, vim.deepcopy(workers))
end
chats.read = function(_, _, cb)
  cb(nil, vim.deepcopy(agent))
end
chats.send = function(group, id, body, opts, cb)
  assert(group == g.id)
  captured[#captured + 1] = { id = id, body = body, opts = opts }
  cb('No network in test')
end
state.load = function()
  return { groups = {} }
end
state.save = function() end
vim.ui.select = function()
  error('unexpected final confirmation')
end
local function key(k)
  local m = vim.fn.maparg(k, 'n', false, true)
  assert(m.callback, k)
  m.callback()
  vim.cmd.stopinsert()
end
local old, s = controller.new
controller.new = function(config)
  s = old(config)
  return s
end
vim.o.columns, vim.o.lines = 169, 45
vim.cmd('runtime plugin/compos.lua')
c.setup({ refresh_ms = 60000, chat_ms = 60000, question_notifications = false })
controller.new = old
vim.cmd('ComposJobs')
assert(#captured == 0 and not s.composing)
assert(vim.wo[s.wins.board].statusline:find('apply + submit', 1, true))
key('f')
assert(
  #captured == 1 and not s.composing and captured[1].opts.application == require('compos.prompts').identity(t)
)
assert(captured[1].body:find('background-forms-submit!', 1, true))
assert(captured[1].body:find(t.source, 1, true))
key('F')
assert(s.composing)
assert(table.concat(api.nvim_buf_get_lines(0, 0, -1, false), ' '):find('Do not submit', 1, true))
key('<C-s>')
assert(#captured == 2 and captured[2].opts.draft_only and not captured[2].opts.application)
key('q')
workers = { agent }
t.assignee = agent.id
c.refresh()
vim.cmd('ComposApply')
assert(
  #captured == 3
    and captured[3].id == agent.id
    and captured[3].opts.from_chat
    and captured[3].opts.application
)
key('i')
assert(s.composing)
api.nvim_buf_set_lines(0, 0, -1, false, { 'do not submit' })
key('<C-s>')
assert(#captured == 4 and not captured[4].opts.application)
api.nvim_buf_set_lines(0, 0, -1, false, { 'Submit' })
local source = t.source
t.source = 'https://job-boards.greenhouse.io/example/jobs/200'
c.refresh()
key('<C-s>')
assert(#captured == 4 and s.error:find('posting changed'))
t.source = source
c.refresh()
key('<C-s>')
assert(#captured == 5 and captured[5].opts.application and captured[5].id == agent.id)
key('q')
s:change_tab('Pending')
agent.state = 'working'
c.refresh()
key('f')
assert(#captured == 5)
agent.state = 'stopped'
t.state = 'review'
t.status = 'Verify submission: Receipt missing.'
c.refresh()
s:change_tab('Review')
key('f')
assert(#captured == 5 and s.error:find('receipt'))
t.state = 'done'
t.applied = true
c.refresh()
s:change_tab('Applied')
key('f')
assert(#captured == 5)
c.close()
assert(tasks.public_link('https://job-boards.greenhouse.io/embed/job_app?token=123&for=example'))
assert(not tasks.public_link('https://boards.greenhouse.io/embed/job_app?token=123&for=example&code=abc'))
assert(not tasks.public_link('https://boards.greenhouse.io/embed/job_app?token=xyz&for=example'))
assert(not tasks.public_link('https://example.org/?token=123&for=example'))
print('Explicit Apply, original chat, read-only follow-ups, receipt holds and draft-only actions passed')
