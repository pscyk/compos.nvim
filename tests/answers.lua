-- Disposable daemon only. All model turns below use an offline stub connector.
local rpc = require('compos.rpc')
local tasks = require('compos.tasks')
local chats = require('compos.chats')
local answers = require('compos.answers')
local str = rpc.str

local function call(fn, ...)
  local args, done, err, value, extra = { ... }
  table.insert(args, function(reason, response, more)
    assert(not done)
    done, err, value, extra = true, reason, response, more
  end)
  fn(unpack(args))
  assert(
    vim.wait(18000, function()
      return done
    end, 5),
    'RPC timeout'
  )
  return err, value, extra
end

local function ok(...)
  local why, value, extra = call(...)
  assert(not why, why)
  return value, extra
end

local function reject(pattern, ...)
  local err, value = call(answers.send, ...)
  assert(err and not value and err:lower():find(pattern, 1, true), tostring(err))
end

local function eval(code)
  return ok(rpc.request, code)
end

assert(vim.env.COMPOS_NVIM_SOCKET and rpc.socket() == vim.env.COMPOS_NVIM_SOCKET)
local home = vim.uv.fs_realpath(eval('(compos-home)'))
assert(
  home
    and (
      home:match('^/private/tmp/')
      or home:match('^/tmp/')
      or vim.startswith(home, vim.uv.fs_realpath(vim.uv.os_tmpdir()) .. '/')
    ),
  'Test daemon only'
)
local dir = assert(vim.uv.fs_mkdtemp(home .. '/answers.XXXXXXXX'))
local name = 'Answers ' .. vim.fs.basename(dir)
local frame = '(list (current-buffer) (active-window) (window-list))'
local before = eval(frame)
local g = ok(tasks.create, name, dir).id
local other = ok(tasks.create, name .. ' other', assert(vim.uv.fs_mkdtemp(home .. '/other.XXXXXXXX'))).id
local job = ok(tasks.create_task, g, { title = 'Role' })
local foreign = ok(tasks.create_task, other, { title = 'Other role' })
local function question(id)
  local _, rows = ok(tasks.list_tasks, g)
  for _, q in ipairs(rows) do
    if q.id == id then
      return q
    end
  end
end
local function task(id)
  return eval('(todo-get ' .. str(id) .. ')')
end
local function ask(prompt, ref, chat)
  local id = eval(
    '(questions-ask! '
      .. str(prompt)
      .. " (list 'group "
      .. str(g)
      .. " 'chat "
      .. str(chat)
      .. " 'todos (list "
      .. str(ref)
      .. [[) 'by "fixture" 'options '(("Yes" "go") ("No" "wait"))))]]
  )
  return assert(question(id))
end

eval('(begin (todo-block ' .. str(job.id) .. ' "Your name?" "test") #t)')
local q = assert(question(job.id))
assert(q.kind == 'blocked' and not q.chat and #q.revision == 64)
reject('plain text', g, q, ' ')
reject('plain text', g, q, 'OK\n## TODO unsafe')
reject('plain text', g, q, 'OK\n#+state: done')
reject('different workspace', other, q, 'wrong workspace')
local text = 'First name: Ada\nLast name: Lovelace'
local result = ok(answers.send, g, q, text)
assert(result.delivery == 'saved' and not result.chat)
assert(task(job.id).state == 'todo' and task(job.id).notes:find(text, 1, true))
assert(not question(q.id))
reject('changed', g, q, 'twice')

local wrong = ask('Wrong link?', foreign.id, 'chat:orphan:' .. name)
reject('different workspace', g, wrong, 'do not copy')
assert(question(wrong.id) and not (task(foreign.id).notes or ''):find('do not copy', 1, true))

local pending = ask('Approval?', job.id, 'chat:orphan:' .. name)
assert(pending.kind == 'filed' and pending.options[1][1] == 'Yes')
local stale = vim.tbl_extend('force', pending, { question = 'Different prompt?' })
reject('changed', g, stale, 'No')
reject('changed', g, vim.tbl_extend('force', pending, { chat = 'chat:wrong:1' }), 'No')
reject('invalid', g, vim.tbl_extend('force', pending, { kind = 'permission' }), 'Allow')
ok(tasks.update, g, pending.id, { note = 'Option: Later | reschedule' })
reject('changed', g, pending, 'No')
pending = assert(question(pending.id))
local file = str(task(job.id).file)
assert(
  eval(
    '(begin (buffer-create '
      .. file
      .. ') (buffer-append! '
      .. file
      .. ' "unsaved") (todo--via-buffer? '
      .. file
      .. '))'
  )
)
reject('pending edits', g, pending, 'No')
eval('(begin (buffer-mark-saved! ' .. file .. ') (buffer-kill! ' .. file .. ') #t)')
assert(question(pending.id))
assert(ok(answers.send, g, pending, 'No').delivery == 'saved')
assert(task(pending.id).state == 'done' and task(job.id).notes:find('No', 1, true))
assert(not question(pending.id))
reject('changed', g, pending, 'twice')

-- A filed question can point at a blank desktop helper, while its task
-- still belongs to a different chat. Only the confirmed task owner may
-- receive it, and desktop context or a queued attachment must not ride.
local connector = 'answers-stub-' .. vim.fs.basename(dir)
assert(eval([[(begin (set! chat-compact-percent 0)
  (set-symbol-value! 'chat-summary-turn! (lambda (b) #t))
  (define-connector! ]] .. str(connector) .. [[
   '(backend "stub" script (((type chunk text "Ready")) ((type chunk text "Resumed"))))) #t)]]))
assert(eval('(let ((target ' .. str(g) .. ') (stub ' .. str(connector) .. [[))
  (write-file! (group-config-file target)
    (group-config--defaults-text (list 'cwd (group-cwd target) 'llm (list 'connector stub))))
  (group-config-load! target)
  (let ((c (plist-get (llm-chat-bundle target) 'connector)))
    (and (equal? c stub) (equal? (plist-get (connector-config c) 'backend) "stub"))))]]))
local owner = ok(chats.send, g, false, 'Start', { title = name .. ' agent' })
local helper = eval('(chat-stable-id! (group-chat-make! ' .. str(g) .. '))')
assert(owner.connector == connector and helper ~= owner.id)
local b = '(chat-buffer ' .. str(owner.id) .. ')'
local function idle(n)
  for _ = 1, 80 do
    if
      eval(
        '(let ((b '
          .. b
          .. ")) (and (eq? (agent-status (agent-slug-of b)) 'idle) (= (chat-turn-count b) "
          .. n
          .. ')))'
      )
    then
      return
    end
    vim.wait(25)
  end
  error('Stub did not settle')
end
idle(1)
local function assign(id)
  eval('(begin (todo-update ' .. str(job.id) .. " (list 'assignee " .. str(id) .. ')) #t)')
end
assign(owner.id)
local question1 = ask('Save without waking?', job.id, helper)
assert(ok(answers.send, g, question1, 'Save').delivery == 'saved')
idle(1)
local linked = ask('Resume the job?', job.id, helper)
assert(linked.chat == helper and linked.todos[1] == job.id)
linked.resume = helper
reject('owner changed', g, linked, 'wrong chat')
linked.resume = owner.id
assign(helper)
reject('owner changed', g, linked, 'stale owner')
assign(owner.id)
eval('(begin (buffer-set-local! ' .. b .. ' \'chat-pending-images \'(("image/png" "secret"))) #t)')
reject('unsent', g, linked, 'attachment')
eval('(begin (buffer-set-local! ' .. b .. " 'chat-pending-images '()) #t)")
assert(question(linked.id))
assert(eval([[
(begin
  (define *answers-test-sent* '())
  (define (answers-test-observe orig slug msg display . rest)
    (set! *answers-test-sent* (cons (list slug msg display) *answers-test-sent*))
    (apply orig (append (list slug msg display) rest)))
  (define (answers-test-private orig buf) "UNRELATED-SELECTION")
  (advice-add! 'editor-context-preamble 'around 'answers-test 'answers-test-private)
  (advice-add! 'llm-session-send! 'around 'answers-test 'answers-test-observe)
  #t)
]]))
local response = ok(answers.send, g, linked, text)
local sent = eval([[
(begin
  (advice-remove! 'llm-session-send! 'answers-test)
  (advice-remove! 'editor-context-preamble 'answers-test)
  *answers-test-sent*)
]])
assert(response.delivery == 'woken' and response.chat == owner.id, vim.inspect(response))
assert(#sent == 1 and sent[1][1] == eval('(agent-slug-of ' .. b .. ')'))
assert(not sent[1][2]:find('UNRELATED-SELECTION', 1, true))
assert(vim.startswith(sent[1][3], '[todo]') and sent[1][3]:find(text, 1, true))
idle(2)
assert(not question(linked.id))
reject('changed', g, linked, text)
assert(eval('(chat-turn-count (chat-buffer ' .. str(helper) .. '))') == 0)

-- Once the persistence step succeeds, a failed delivery must not cause the
-- composer to retry the same answer. A duplicate owner must fail before save.
local failed = ask('Dispatch failure?', job.id, helper)
failed.resume = owner.id
local impostor = eval('(group-chat-make! ' .. str(other) .. ')')
local other_id = eval('(chat-stable-id! ' .. str(impostor) .. ')')
local function override(id)
  eval('(begin (buffer-set-local! ' .. str(impostor) .. " 'chat-id " .. str(id) .. ') #t)')
end
override(owner.id)
reject('unique live chat', g, failed, text)
override(other_id)
assert(question(failed.id))
eval([[(begin
 (define (answers-test-stop orig . args) (error "Do not actually dispatch"))
 (advice-add! 'llm-session-send! 'around 'answers-test 'answers-test-stop)
 #t)]])
local persisted = ok(answers.send, g, failed, text)
eval("(begin (advice-remove! 'llm-session-send! 'answers-test) #t)")
assert(persisted.delivery == 'saved' and not persisted.chat)
assert(not question(failed.id))
idle(2)
reject('changed', g, failed, text)

assert(vim.deep_equal(eval(frame), before), 'Desktop changed')
print('Question answers passed')
