-- The global pane never sends a message or approves an action on its own.
local api = vim.api
local layout, controller = require('compos.layout'), require('compos.controller')
local state, tasks, chats = require('compos.state'), require('compos.tasks'), require('compos.chats')
local c = require('compos')
local jobs = { id = 'grp:jobs', name = 'Job Applications', dir = '' }
local lab = { id = 'grp:lab', name = 'Research', dir = '' }
local review = {
  id = 'review',
  title = 'Check receipt',
  project = 'applications',
  state = 'review',
  status = 'Verify submission: Attempted once. Next: Check for a receipt. Do not submit again.',
}
local broken = {
  id = 'broken',
  title = 'Form helper',
  project = 'applications',
  state = 'blocked',
  status = 'Blocked: No connection. Next: Check Firefox.',
}
local fit =
  { id = 'fit', title = 'Check fit only', project = 'applications', state = 'done', applied = false }
local parent = {
  id = 'lab',
  title = 'Report',
  project = 'work',
  state = 'blocked',
  status = 'Blocked on your answer: Which day?',
}
local q = { id = 'lab', kind = 'blocked', question = 'Which day?', revision = 'q1', todos = {} }
local alert =
  { group = lab.id, id = 'lab', kind = 'question', revision = 'one', title = 'Report', detail = 'Which day?' }
local rows = {
  {
    group = jobs.id,
    id = broken.id,
    kind = 'blocked',
    revision = 'error',
    title = broken.title,
    detail = broken.status,
  },
  {
    group = jobs.id,
    id = review.id,
    kind = 'review',
    revision = 'hold',
    title = review.title,
    detail = review.status,
  },
  alert,
}
local permission = {
  id = 'chat:fake',
  title = 'Printer',
  state = 'blocked',
  kind = 'permission',
  attention = true,
  permission = { title = 'Check printer', allow = true, deny = true, revision = string.rep('a', 64) },
}
local function unexpected()
  error('Unexpected write')
end
require('compos.rpc').request = unexpected
state.load = function()
  return { groups = {} }
end
state.save = function() end
local paused, resume, duplicate
tasks.list = function(cb)
  cb(nil, { jobs, lab })
end
tasks.list_tasks = function(group, cb)
  local function call()
    cb(
      nil,
      group == jobs.id and { review, broken, fit } or { parent },
      group == jobs.id and {} or { q },
      vim.deepcopy(rows)
    )
  end
  if paused then
    resume = call
  else
    call()
  end
end
chats.list = function(group, cb)
  cb(nil, group == lab.id and (duplicate and { permission, permission } or { permission }) or {})
end
chats.read = function(_, id, cb)
  assert(id == permission.id)
  cb(nil, permission)
end
chats.send = unexpected
chats.assign = unexpected
require('compos.permissions').respond = unexpected
local old, s = controller.new
controller.new = function(cfg)
  s = old(cfg)
  return s
end
vim.o.columns, vim.o.lines = 178, 48
vim.cmd('runtime plugin/compos.lua')
c.setup({ question_notifications = false, refresh_ms = 60000 })
controller.new = old
local function press(k)
  local map = vim.fn.maparg(k, 'n', false, true)
  assert(map.callback, k)
  map.callback()
  vim.cmd('stopinsert')
end
local function content(pane)
  return table.concat(api.nvim_buf_get_lines(s.buffers[pane], 0, -1, false), '\n')
end
local function focused(pane)
  return s.wins[pane] == api.nvim_get_current_win()
end
vim.cmd('ComposJobs')
assert(focused('board') and layout.valid(s, 'inbox'))
assert(s.counts.Review == 1 and s.counts.Closed == 1 and s.counts.Blocked == 1 and s.counts.Pending == 0)
assert(s.counts.Inbox == 3 and s.counts.NeedsYou == 2 and content('inbox'):find('Research'))
assert(content('inbox'):find('Verify receipt') and content('inbox'):find('TECHNICAL'))
press('gB')
assert(
  s.tab == 'Blocked' and content('detail'):find('Check Firefox') and content('detail'):find('No connection')
)
s:change_tab('Review')
assert(content('detail'):find('NEXT STEP') and content('detail'):find('Do not submit again'))
press('f')
assert(not s.composing and s.error:find('receipt'))
press('gb')
assert(focused('inbox'))
press('<CR>')
assert(
  focused('detail')
    and s.group.id == lab.id
    and s.task.id == q.id
    and content('detail'):find('NEEDS YOUR ANSWER')
)
press('i')
assert(s.composing and s.compose.question.id == q.id)
api.nvim_buf_set_lines(s.buffers.composer, 0, -1, false, { 'unsent answer' })
press('q')
press('gb')
press('j')
press('<CR>')
assert(focused('detail') and s.group == jobs and s.tab == 'Review' and s.task.id == review.id)
press('gb')
press('k')
press('<CR>')
press('i')
assert(content('composer') == 'unsent answer')
press('q')
press('gb')
paused = true
press('<CR>')
press('q')
assert(not layout.valid(s, 'inbox') and focused('board'))
press('i')
assert(s.composing)
paused = false
resume()
assert(focused('composer') and s.composing and content('composer') == 'unsent answer')
press('q')
vim.cmd('ComposInbox')
assert(focused('inbox'))
-- Removing a row under the cursor cannot silently redirect Enter.
table.remove(rows, 3)
s:refresh(true)
assert(not s.inbox_pick)
press('<CR>')
assert(focused('inbox') and s.group == lab)
press('j')
assert(s.inbox_pick and s:current('inbox').id == s.inbox_pick)
local item = {
  group = lab.id,
  kind = 'permission',
  id = permission.id,
  title = permission.title,
  detail = 'Check printer',
  revision = 'p',
}
table.insert(rows, item)
s:refresh(true)
press('gg')
duplicate = true
press('<CR>')
assert(not s.permission_card and s.error:find('unique'))
duplicate = false
paused = true
press('<CR>')
item.revision = 'second'
paused = false
resume()
assert(not s.permission_card and s.error:find('changed'))
press('<CR>')
assert(s.permission_card and s.chat.id == permission.id)
press('<Esc>')
assert(vim.wait(600, function()
  return not s.permission_card
end))
for _, cols in ipairs({ 112, 80, 190 }) do
  vim.o.columns = cols
  layout.resize(s)
  s:render()
  assert(layout.valid(s, 'inbox'))
  for _, line in ipairs(api.nvim_buf_get_lines(s.buffers.inbox, 0, -1, false)) do
    assert(vim.fn.strdisplaywidth(line) <= api.nvim_win_get_width(s.wins.inbox))
  end
end
press('gb')
press('q')
assert(focused('board') and not layout.valid(s, 'inbox'))
rows = {}
s:refresh(true)
assert(s.counts.NeedsYou == 0 and s.counts.Inbox == 0 and not layout.valid(s, 'inbox'))
c.close()
vim.cmd('ComposInbox')
assert(focused('inbox') and content('inbox'):find('Nothing waiting'))
c.close()
print(
  'Global inbox: cross-workspace navigation, no focus theft, no stale actions and unchanged drafts passed'
)
