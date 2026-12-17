-- Run only against a disposable daemon. This test creates real groups and todos.
local tasks = require('compos.tasks')
local rpc = require('compos.rpc')
local sock = assert(vim.env.COMPOS_NVIM_SOCKET, 'Use a disposable COMPOS_NVIM_SOCKET')
assert(rpc.socket() == sock and vim.uv.fs_realpath(sock), 'Invalid test socket')

local function call(fn, ...)
  local args = { ... }
  local finished, failure, result
  table.insert(args, function(err, value)
    assert(not finished, 'Multiple callbacks')
    finished, failure, result = true, err, value
  end)
  fn(unpack(args))
  assert(
    vim.wait(15000, function()
      return finished
    end, 5),
    'Timeout'
  )
  return failure, result
end
local function ok(...)
  local err, result = call(...)
  assert(not err, err)
  return result
end
local function rejected(pattern, ...)
  local err, result = call(...)
  assert(not result and err and err:lower():find(pattern, 1, true), vim.inspect({ err, result }))
end

local home = vim.uv.fs_realpath(ok(rpc.request, '(compos-home)'))
assert(
  home
    and (
      home:match('^/private/tmp/')
      or home:match('^/tmp/')
      or vim.startswith(home, vim.uv.fs_realpath(vim.uv.os_tmpdir()) .. '/')
    ),
  'Refusing a non-temporary Compos home'
)
local root = assert(vim.uv.fs_mkdtemp('/tmp/compos-tasks.XXXXXXXX'))
local name = 'Tasks Spec ' .. vim.fs.basename(root)
local suffix = vim.fs.basename(root)
local directory = root .. '/नमस्ते "quoted"'
assert(vim.uv.fs_mkdir(directory, 448))
local frame = '(list (current-buffer) (active-window) (window-list))'
local before = ok(rpc.request, frame)
local g = ok(tasks.create, name, directory)
assert(g.dir == vim.uv.fs_realpath(directory) and g.name == name)
assert(ok(tasks.create, name, directory).id == g.id)
assert(ok(tasks.create, name .. ' alias', directory .. '/').id == g.id)
rejected('name', tasks.create, name, root)
local other = ok(tasks.create, name .. ' other', root)
assert(vim.tbl_contains(
  vim.tbl_map(function(x)
    return x.id
  end, ok(tasks.list)),
  g.id
))
assert(#ok(tasks.list_tasks, g.id) == 0)

local url = 'https://jobs.ashbyhq.com/demo/' .. suffix
local title = [[Use "quotes") (+ 2 2) · test]]
local job = ok(tasks.create_task, g.id, {
  title = title,
  project = 'applications',
  source = url,
  notes = 'test\n## TODO forged\n#+state: cancelled\nDEADLINE: <2099-01-02>',
})
assert(job.title == title and job.state == 'todo' and not job.deadline)
rejected(
  'already tracked',
  tasks.create_task,
  g.id,
  { title = title, source = url .. '/application?utm_source=test' }
)
rejected('already tracked', tasks.create_task, other.id, { title = title, source = url .. '#listing' })
rejected('different workspace', tasks.update, other.id, job.id, { note = 'cross-group' })
rejected('different workspace', tasks.create_task, other.id, { title = 'Wrong parent', parent = job.id })
rejected('changed', tasks.update, g.id, job.id, { state = 'doing', expected_state = 'waiting' })
rejected('one-line', tasks.create_task, g.id, { title = 'Two\n## TODO forged' })
rejected('https', tasks.create_task, g.id, { title = title, source = 'file:///tmp/example' })
rejected('https', tasks.create_task, g.id, { title = title, source = 'https://user:pass@example.org/job' })
for _, key in ipairs({
  'access_token',
  'api_key',
  'x-api-key',
  '%74oken',
  'secret_key',
  'authCode',
  'session_id',
  'X-Amz-Signature',
  '%2574oken',
  'api%5fkey',
}) do
  rejected(
    'https',
    tasks.create_task,
    g.id,
    { title = title, source = 'https://example.org/job?' .. key .. '=private' }
  )
end
assert(tasks.public_link('https://example.org/job?jobId=123&utm_source=example'))
assert(not tasks.public_link('https://example.org/#access_token=value'))
assert(not tasks.valid_id('id") (error "untrusted'))
assert(not tasks.valid_id('unsafe\nname'))
rejected('missing', tasks.update, g.id, 'unknown', { note = 'test' })
rejected('confirmation', tasks.mark_applied, g.id, job.id, '  ')
local reviewed = ok(tasks.update, g.id, job.id, {
  state = 'done',
  expected_state = 'todo',
  note = 'Fit check complete',
  status = 'No application submitted.',
})
assert(not reviewed.applied and reviewed.notes:find('Fit check complete', 1, true))
assert(#ok(tasks.list_tasks, g.id) == 1)
for _, line in ipairs({
  'Applicant reported submitting the application.',
  'Portal confirmed application already received.',
}) do
  assert(ok(tasks.update, g.id, job.id, { status = line }).applied)
end
for _, line in ipairs({
  'Research complete. Not submitted.',
  'The portal has not confirmed application received.',
  "Portal hasn't confirmed application already received.",
  'Applicant never reported submitting the application.',
  'Unconfirmed application received.',
}) do
  assert(not ok(tasks.update, g.id, job.id, { status = line }).applied, line)
end
rejected('changed', tasks.mark_applied, g.id, job.id, 'stale confirmation', 'todo')
assert(not ok(tasks.list_tasks, g.id)[1].notes:find('stale confirmation', 1, true))
local confirmed = ok(tasks.mark_applied, g.id, job.id, 'User confirmed')
assert(confirmed.applied and ok(tasks.list_tasks, g.id)[1].applied)
local reopened = ok(tasks.update, g.id, job.id, { state = 'todo', expected_state = 'done' })
assert(not reopened.applied and reopened.state == 'todo')
local closed =
  ok(tasks.update, g.id, job.id, { state = 'done', status = 'No submission.', expected_state = 'todo' })
assert(not closed.applied and closed.notes:find('User confirmed', 1, true))
assert(ok(tasks.mark_applied, g.id, job.id, 'Second confirmation', 'done').applied)
ok(tasks.update, g.id, job.id, { state = 'todo', expected_state = 'done' })
local child = ok(tasks.create_task, g.id, { title = 'Follow up', project = 'outreach', parent = job.id })
assert(child.parent == job.id and not child.applied)
rejected('application', tasks.mark_applied, g.id, child.id, 'test')
-- A user may reopen a job to inspect it. The employer receipt still
-- describes the same application when they close the task again.
local function reclose(notes)
  local t =
    ok(tasks.create_task, g.id, { title = 'Receipt fixture', project = 'applications', notes = notes })
  ok(tasks.update, g.id, t.id, { state = 'done' })
  assert(not ok(tasks.update, g.id, t.id, { state = 'todo' }).applied)
  return ok(tasks.update, g.id, t.id, { state = 'done' })
end
local received = reclose('Employer portal confirmed Application already received for Engineer.')
assert(received.applied, 'Employer receipt disappeared on re-close')
assert(not ok(tasks.update, g.id, received.id, { status = 'No submission.' }).applied)
assert(not reclose('The employer portal has not confirmed application received.').applied)
assert(not reclose('User reported submitting the application.').applied)
-- A blocked parent covered by a filed question counts only once. Compos
-- also distinguishes ordinary blocked work from an explicit todo-block.
local parent = ok(tasks.create_task, g.id, { title = 'Sample company' })
local manual = ok(tasks.create_task, g.id, { title = 'Ordinary blocker' })
ok(tasks.update, g.id, manual.id, { state = 'blocked' })
local function questions()
  local done, failure, open
  tasks.list_tasks(g.id, function(err, _, snapshot)
    done, failure, open = true, err, snapshot
  end)
  assert(vim.wait(5000, function()
    return done
  end, 10))
  assert(not failure and type(open) == 'table', failure or 'Missing question list')
  return open
end
local parent_id = rpc.str(parent.id)
ok(rpc.request, '(begin (todo-block ' .. parent_id .. ' "Which time?" "test") #t)')
local blocked = questions()
assert(#blocked == 1 and blocked[1].task == parent.id and blocked[1].question == 'Which time?')
local function ask(gid, prompt)
  return ok(
    rpc.request,
    '(questions-ask! '
      .. rpc.str(prompt)
      .. " (list 'group "
      .. rpc.str(gid)
      .. [[ 'chat "chat:fixture:1" 'by "test" 'todos (list ]]
      .. parent_id
      .. ')))'
  )
end
local first = ask(g.id, 'First choice?')
assert(first == ask(g.id, 'First choice?'))
local second = ask(g.id, 'Second choice?')
ask(other.id, 'Wrong workspace?')
local filed = questions()
assert(#filed == 2)
for _, q in ipairs(filed) do
  assert((q.id == first or q.id == second) and q.task == parent.id)
end

assert(vim.deep_equal(before, ok(rpc.request, frame)), 'Compos desktop changed')
print('compos.nvim task integration passed')
