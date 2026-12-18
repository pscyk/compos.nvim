-- Exercise the event hooks with real Compos records and a count-only probe.
-- No live browser, account, chat provider or visible notification.
local rpc, tasks = require('compos.rpc'), require('compos.tasks')
local function call(f, ...)
  local args, done, problem, output = { ... }
  args[#args + 1] = function(err, ...)
    done, problem, output = true, err, { ... }
  end
  f(unpack(args))
  assert(
    vim.wait(18000, function()
      return done
    end, 15),
    'daemon timed out'
  )
  assert(not problem, problem)
  return unpack(output)
end
local function eval(expr)
  return call(rpc.request, expr)
end
local str = rpc.str
assert(vim.env.COMPOS_NVIM_SOCKET and rpc.socket() == vim.env.COMPOS_NVIM_SOCKET)
local home = assert(vim.uv.fs_realpath(eval('(compos-home)')))
assert(
  (home:match('^/private/tmp/') or home:match('^/tmp/'))
    and home == vim.uv.fs_realpath(assert(vim.env.COMPOS_HOME))
)
local dir = home .. '/inbox'
local mock = dir .. '/indicator'
if not vim.uv.fs_stat(dir) then
  assert(vim.uv.fs_mkdir(dir, 448))
  local src = 'lua/compos/support/'
  for _, file in ipairs({ 'inbox.scm', 'alerts.scm' }) do
    assert(vim.uv.fs_copyfile(src .. file, dir .. '/' .. file))
  end
  vim.fn.writefile({
    '#!/bin/sh',
    '[ "$1" = --launch ] || exit 1',
    'echo received >> "$(dirname "$2")/../signal.log"',
    'echo started',
  }, mock)
  assert(vim.uv.fs_chmod(mock, 448))
else
  assert(table.concat(vim.fn.readfile(mock), '\n'):find('signal.log', 1, true), 'test helper required')
end
local function reload()
  assert(eval('(begin (load "inbox/alerts.scm") (boundp \'compos-inbox-rows))'))
end
local function state()
  local f = dir .. '/attention.json'
  if not vim.uv.fs_stat(f) then
    return
  end
  local t = vim.json.decode(table.concat(vim.fn.readfile(f), ''))
  assert(vim.tbl_count(t) == 4 and t.permissions and t.reviews and t.questions and t.revision)
  assert(bit.band(vim.uv.fs_stat(f).mode, 63) == 0)
  return t
end
local function wait_for(label, check)
  local result
  assert(
    vim.wait(6000, function()
      local s = state()
      if s and check(s) then
        result = s
        return true
      end
    end, 30),
    label .. ' ' .. vim.inspect(state())
  )
  return result
end
local function signals()
  local f = home .. '/signal.log'
  return vim.fn.filereadable(f) == 1 and #vim.fn.readfile(f) or 0
end
reload()
assert(eval('(begin (compos-inbox-refresh! #f) #t)'))
local initial = wait_for('initial counts', function()
  return true
end)
local root = assert(vim.uv.fs_mkdtemp(home .. '/inbox_test.XXXXXXXX'))
local g = call(tasks.create, 'Inbox test ' .. vim.fs.basename(root), root)
local other =
  call(tasks.create, 'Other ' .. vim.fs.basename(root), assert(vim.uv.fs_mkdtemp(home .. '/more.XXXXXXXX')))
local t = call(tasks.create_task, g.id, { title = 'Device issue', project = 'applications' })
-- Force the original candidate to collide with an existing task. A
-- notification for the later task must never open the previous one.
assert(eval('(compos-inbox-unique-id (lambda () ' .. str(t.id) .. '))') == t.id .. '-2')
assert(eval("(if (advice--find 'todo--new-id 'compos-inbox-id) #t #f)"))
local function snap()
  local _, _, rows = call(tasks.list_tasks, other.id)
  return vim.tbl_filter(function(x)
    return x.group == g.id
  end, assert(rows))
end
call(tasks.update, g.id, t.id, { state = 'blocked', status = 'Blocked: Network. Next: Reconnect.' })
assert(#snap() == 1 and snap()[1].kind == 'blocked')
local function block(question)
  return eval('(begin (todo-block ' .. str(t.id) .. ' ' .. str(question) .. ') #t)')
end
local before = signals()
block('Which day?')
local asked = wait_for('question', function(s)
  return s.questions == initial.questions + 1 and s.revision ~= initial.revision
end)
assert(#snap() == 1 and snap()[1].kind == 'question')
-- A fresh Compos boot can still be initializing shell commands when the
-- editor socket appears. Require actual delivery, not just a written JSON file.
assert(
  vim.wait(12000, function()
    return signals() > before
  end, 30),
  'The isolated notification executable did not receive a launch'
)
local n = signals()
-- Logging the same reason again must not repeat the alert.
call(tasks.update, g.id, t.id, { note = 'Irrelevant progress' })
assert(eval('(begin (compos-inbox-refresh! #f) #t)'))
assert(state().revision == asked.revision and n == signals())
block('Which week?')
local changed = wait_for('replacement', function(s)
  return s.revision ~= asked.revision
end)
call(tasks.update, g.id, t.id, { state = 'todo' })
local clear = wait_for('resolved', function(s)
  return s.questions == initial.questions
end)
assert(changed.revision == clear.revision and #snap() == 0)
call(tasks.update, g.id, t.id, { state = 'review', status = 'Review: Check. Next: Choose.' })
local review = wait_for('review', function(s)
  return s.reviews == initial.reviews + 1
end)
local q = eval(
  '(questions-ask! "A specific choice?" (list \'group ' .. str(g.id) .. " 'todos (list " .. str(t.id) .. ')))'
)
wait_for('independent request', function(s)
  return s.questions == initial.questions + 1 and s.reviews == initial.reviews + 1
end)
assert(#snap() == 2, 'A question cannot hide a separate review')
call(tasks.update, g.id, q, { state = 'done' })
call(tasks.update, g.id, t.id, { state = 'done' })
wait_for('cleared', function(s)
  return s.questions == initial.questions and s.reviews == initial.reviews
end)
assert(#snap() == 0 and not vim.json.encode(state()):find('specific choice', 1, true))
-- A daemon reboot with no requests must clear a pre-existing badge.
if initial.questions + initial.permissions + initial.reviews == 0 then
  assert(
    eval(
      [[(begin
    (set! *compos-inbox-keys* '())
    (write-private-file! compos-inbox-file (json-encode (list 'questions 99 'permissions 0 'reviews 0 'revision "stale"))) #t)]]
    )
  )
  reload()
  wait_for('stale count after restart', function(s)
    return s.questions == 0
  end)
end
print('Global task questions, reviews, reminder deduplication and resolution passed')
