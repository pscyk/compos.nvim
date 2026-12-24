-- Exercise the real Compos task store and chat runtime, using only a local
-- stub connector in the disposable home created by scripts/test-daemon.sh.
local uv = vim.uv
local rpc = require('compos.rpc')
local function call(fn, ...)
  local args, done, err, value = { ... }
  args[#args + 1] = function(e, result)
    assert(not done, 'Repeated backend callback')
    done, err, value = true, e, result
  end
  fn(unpack(args))
  assert(
    vim.wait(15000, function()
      return done
    end, 5),
    'Compos timed out'
  )
  assert(not err, err)
  return value
end

local socket = assert(vim.env.COMPOS_NVIM_SOCKET, 'A disposable daemon is required')
local resolved = assert(uv.fs_realpath(socket))
local root = vim.fs.dirname(vim.fs.dirname(resolved))
assert(root:match('/compos%-nvim%-test%.[%w]+$') and vim.fs.dirname(root) == uv.fs_realpath('/tmp'))
assert(resolved == root .. '/state/sock' and rpc.socket() == socket and uv.fs_lstat(socket).type == 'socket')
assert(uv.fs_realpath(vim.env.HOME) == root .. '/user', 'Refusing the real user home')
assert(uv.fs_realpath(vim.env.COMPOS_HOME) == root .. '/home')
assert(uv.fs_realpath(call(rpc.request, '(compos-home)')) == root .. '/home')
assert(uv.fs_realpath(call(rpc.request, '(expand-path "~")')) == root .. '/user')

local tasks, chats, compos = require('compos.tasks'), require('compos.chats'), require('compos')
local context = require('compos.md_context')
local work = assert(uv.fs_mkdtemp(root .. '/markdown.XXXXXX'))
vim.env.XDG_STATE_HOME = work .. '/state'
assert(vim.startswith(vim.fn.stdpath('state'), work .. '/'), 'Isolate Neovim state')
local group = call(tasks.create, 'Markdown ' .. vim.fs.basename(work), work)
local stub = 'offline-md-' .. vim.fs.basename(work)
-- Stub every potential model route, including turn-end summaries.
assert(call(rpc.request, [[(begin
  (set! chat-compact-percent 0)
  (set-symbol-value! 'chat-summary-turn! (lambda (b) #t))
  (let ((g ]] .. rpc.str(group.id) .. [[) (stub ]] .. rpc.str(stub) .. [[))
    (define-connector! stub '(backend "stub" script (((type chunk text "Synthetic Markdown reply")))))
    (write-file! (group-config-file g)
      (group-config--defaults-text (list 'cwd (group-cwd g) 'llm (list 'connector stub))))
    (group-config-load! g)
    (and (equal? (plist-get (llm-chat-bundle g) 'connector) stub)
         (equal? (plist-get (connector-config stub) 'backend) "stub"))))]]))

local path = work .. '/Dashboard/dashboard.md'
local bullet, title = '- [ ] Rerun the baseline', 'Compare two baseline results'
vim.fn.mkdir(work .. '/Dashboard', 'p')
assert(vim.fn.writefile({ '# Trial', '## Next', bullet, '- [ ] Another item' }, path) == 0)
local controller = require('compos.controller')
local s
local function wait(check)
  local ok = vim.wait(15000, function()
    return s.error or (s.online and not s.writing and not s.refreshing and not s.md_saving and check())
  end, 10)
  assert(ok and not s.error, s.error or vim.inspect(compos.status()))
end
local function open(line)
  local new = controller.new
  controller.new = function(opts)
    s = new(opts)
    return s
  end
  compos.setup({ refresh_ms = 60000, chat_ms = 60000, inbox = false, question_notifications = false })
  controller.new = new
  compos.open(group.id, 'Overview')
  wait(function()
    return s.md_doc and s.md_doc.first[line]
  end)
  assert(context.goto_row(s.md_doc, s.md_doc.first[line]))
end
local function press(key)
  local map = vim.fn.maparg(key, 'n', false, true)
  assert(map.callback, 'Missing ' .. key)
  map.callback()
end
local function only_task()
  local rows = call(tasks.list_tasks, group.id)
  assert(#rows == 1 and rows[1].project == 'tasks' and rows[1].title == title, vim.inspect(rows))
  return rows[1]
end

vim.o.columns, vim.o.lines = 193, 45
open(3)
local inputs = 0
vim.ui.input = function(opts, cb)
  inputs = inputs + 1
  assert(inputs == 1 and opts.default == 'Rerun the baseline')
  cb(title)
end
press('g+')
wait(function()
  return s.md_doc and s.md_doc.task_map[3]
end)
local task = only_task()
assert(
  task.notes:find('From Dashboard/dashboard.md:3', 1, true) and task.notes:find(bullet, 1, true),
  task.notes
)
assert(s.md_doc.task_map[3].id == task.id and not s.md_doc.task_map[4])
compos.close()
open(3)
assert(s.md_doc.task_map[3] and s.md_doc.task_map[3].id == task.id, 'Missing backlink after reload')
press('g+')
assert(inputs == 1 and s.task.id == task.id and s.tab == 'Open')
press('q')
assert(s.tab == 'Overview' and context.at(s.md_doc).source == 3)

for _, change in ipairs({ { '<CR>', true }, { 'u', false } }) do
  press(change[1])
  wait(function()
    return context.at(s.md_doc).checked == change[2]
  end)
  assert(vim.fn.readfile(path)[3] == (change[2] and '- [x] Rerun the baseline' or bullet))
  assert(s.md_doc.task_map[3].id == task.id and only_task().state == 'todo')
end

-- Count actual calls as well as durable records. A second assign call is
-- still a regression even if the backend happens to return the same chat.
local pending, confirmations, assignments = nil, 0, 0
local assign = chats.assign
chats.assign = function(gid, id, state, cb)
  assignments = assignments + 1
  assert(gid == group.id and id == task.id and state == 'todo')
  return assign(gid, id, state, cb)
end
vim.ui.select = function(choices, opts, callback)
  assert(vim.deep_equal(choices, { 'Cancel', 'Confirm' }) and opts.prompt:find(title, 1, true))
  pending, confirmations = callback, confirmations + 1
end
press('gm')
pending('Cancel')
assert(#call(chats.list, group.id) == 0 and only_task().state == 'todo')
-- A refresh while the prompt is open must invalidate the old location.
press('gm')
assert(vim.fn.writefile({ '# Trial', '## Next', '- [ ] Another item', bullet }, path) == 0)
s:refresh_dashboard(true)
s:render()
pending('Confirm')
assert(assignments == 0 and #call(chats.list, group.id) == 0)
compos.close()
open(4)
assert(not s.md_doc.task_map[3] and s.md_doc.task_map[4].id == task.id)
press('gm')
assert(confirmations == 3 and assignments == 0)
pending('Confirm')
wait(function()
  return s.tab == 'Agents' and s.chat and s.chat.id
end)
local owner = only_task().assignee
assert(owner == s.chat.id and s.chat.connector == stub and s.chat.task_id == task.id)
-- The claim is recorded before the stub completes its asynchronous turn.
local reply
for _ = 1, 100 do
  reply = call(chats.read, group.id, owner)
  if
    reply.state ~= 'working'
    and reply.turns == 1
    and reply.text:find('Synthetic Markdown reply', 1, true)
  then
    break
  end
  vim.wait(35)
end
assert(reply.turns == 1 and reply.text:find('Synthetic Markdown reply', 1, true), 'Missing offline reply')
assert(reply.text:find('You are assigned todo ' .. task.id, 1, true))
assert(reply.text:find(bullet, 1, true) and not reply.text:find('Another item', 1, true))
press('q')
assert(s.tab == 'Overview' and context.at(s.md_doc).source == 4)
compos.close()
open(4)
press('gm')
assert(confirmations == 3 and assignments == 1 and s.tab == 'Agents' and s.chat.id == owner)
assert(#call(chats.list, group.id) == 1 and only_task().assignee == owner)
assert(call(chats.read, group.id, owner).turns == 1, 'Reopening an agent dispatched another message')
compos.close()
print('Markdown task, durable backlink, independent checkbox and offline agent ownership passed')
