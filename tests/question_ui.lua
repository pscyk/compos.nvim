-- Exercise actual dashboard keys without contacting any workspace or model.
local api = vim.api
local compos, state = require('compos'), require('compos.state')
local tasks, chats, answers = require('compos.tasks'), require('compos.chats'), require('compos.answers')
local workspace = { id = 'grp:test', name = 'Review', dir = '' }
local owner = { id = 'chat:owner', title = 'Example employer', state = 'done', can_resume = true }
local helper =
  { id = 'chat:helper', title = 'Help', state = 'blocked', kind = 'question', message = 'Preferred name?' }
local job =
  { id = 'job', title = owner.title, project = 'applications', assignee = owner.id, state = 'blocked' }
local task = { id = 'q1', state = 'blocked', title = helper.message, tags = { 'question' } }
local q = {
  id = task.id,
  kind = 'filed',
  question = task.title,
  chat = helper.id,
  revision = 'a',
  todos = { job.id },
  options = { { 'Full name', 'Use the full name' } },
}
local pending = { q }
state.load = function()
  return { groups = {} }
end
state.save = function() end
require('compos.rpc').request = function()
  error('Unexpected RPC')
end
tasks.list = function(cb)
  cb(nil, { workspace })
end
tasks.list_tasks = function(_, cb)
  cb(nil, { job, task }, pending)
end
chats.list = function(_, cb)
  cb(nil, { helper, owner })
end
chats.read = function(_, id, cb)
  cb(nil, vim.tbl_extend('force', id == helper.id and helper or owner, { text = '' }))
end
chats.send = function()
  error('Answer became a regular message')
end
local submissions = {}
answers.send = function(gid, ask, text, cb)
  assert(gid == workspace.id and ask.id == q.id)
  table.insert(submissions, { q = ask, text = text, cb = cb })
end
local menu
vim.ui.select = function(choices, opts, cb)
  menu = { choices = choices, cb = cb, prompt = opts.prompt }
end
local function press(key)
  local m = vim.fn.maparg(key, 'n', false, true)
  assert(m.callback, key)
  m.callback()
  vim.cmd('stopinsert')
end
local function pane_text(pane)
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    local b = api.nvim_win_get_buf(w)
    if vim.b[b].compos_pane == pane then
      return table.concat(api.nvim_buf_get_lines(b, 0, -1, false), '\n')
    end
  end
end
local function refresh()
  compos.refresh()
end
vim.o.columns, vim.o.lines = 172, 41
compos.setup({ question_notifications = false })
compos.open(workspace.name, 'Agents')
local detail = pane_text('detail')
assert(detail:find('NEEDS YOUR ANSWER') and detail:find('Use the full name') and detail:find(owner.title))
assert(not detail:find('No messages yet'))
press('i')
assert(vim.wo.statusline:find('ANSWER'))
api.nvim_buf_set_lines(0, 0, -1, false, { 'First name: Example', 'Last name: Person' })
press('<C-s>')
assert(#submissions == 0 and menu.prompt == q.question)
assert(menu.choices[2]:find(owner.title, 1, true) and not menu.choices[2]:find(helper.title, 1, true))
menu.cb(nil)
assert(#submissions == 0 and pane_text('composer'):find('Example'))
press('<C-s>')
api.nvim_buf_set_lines(0, 0, 1, false, { 'Corrected name' })
menu.cb(menu.choices[2])
assert(#submissions == 0)
press('<C-s>')
pending = { vim.tbl_extend('force', q, { revision = 'b' }) }
refresh()
menu.cb(menu.choices[1])
assert(#submissions == 0 and pane_text('composer'):find('Corrected name'))
press('q')
pending = { q }
refresh()
press('i')
assert(pane_text('composer'):find('Corrected name'))
press('<C-s>')
menu.cb(menu.choices[2])
assert(#submissions == 1 and submissions[1].q.resume == owner.id)
assert(submissions[1].text == 'Corrected name\nLast name: Person')
submissions[1].cb('Stale owner')
assert(pane_text('composer'):find('Corrected name'))
press('q')
-- The same question has the same draft on its Tasks row, even if the
-- recorded chat is a helper. Explicit save must not dispatch anything.
press('4')
assert(compos.status().tab == 'Tasks' and compos.status().selected.id == q.id)
press('i')
assert(pane_text('composer'):find('Corrected name'))
press('<CR>')
menu.cb(menu.choices[1])
assert(#submissions == 2 and not submissions[2].q.resume)
pending = {}
task.state = 'done'
helper.kind, helper.message, helper.state = nil, nil, 'done'
submissions[2].cb(nil, { delivery = 'saved', message = 'Answer saved.' })
assert(not pane_text('composer') and pane_text('board'):find('Answer saved'))
press('5')
assert(not pane_text('detail'):find('Preferred name'))
helper.kind, helper.message, helper.state = 'permission', 'Allow?', 'blocked'
refresh()
press('i')
assert(not pane_text('composer') and pane_text('board'):find('desktop Compos'))
helper.kind, helper.message = 'question', q.question
pending = { q, vim.tbl_extend('force', q, { id = 'ambiguous' }) }
refresh()
press('i')
assert(not pane_text('composer') and pane_text('board'):find('exact question'))
compos.close()
print('Question UI tests passed')
