-- Run last in a *disposable* Compos home. No real browser, form or model.
local tasks, chats = require('compos.tasks'), require('compos.chats')
local rpc, prompts = require('compos.rpc'), require('compos.prompts')
local str = rpc.str
local function call(fn, ...)
  local args, done, err, value = { ... }
  args[#args + 1] = function(e, ...)
    err, value, done = e, { ... }, true
  end
  fn(unpack(args))
  assert(
    vim.wait(16000, function()
      return done
    end, 15),
    'timeout'
  )
  return err, unpack(value)
end
local function ok(...)
  local e, v, q = call(...)
  assert(not e, e)
  return v, q
end
local function eval(s)
  return (ok(rpc.request, s))
end
assert(vim.env.COMPOS_NVIM_SOCKET and vim.env.COMPOS_NVIM_SOCKET == rpc.socket())
local home = assert(vim.uv.fs_realpath(eval('(compos-home)')))
assert(
  home == vim.uv.fs_realpath(vim.env.COMPOS_HOME) and (home:match('^/private/tmp/') or home:match('^/tmp/'))
)
local root = vim.uv.fs_mkdtemp(home .. '/apply-test.XXXXXXXX')
assert(root and not eval('(group-resolve-id "Job Applications")'), 'Use a fresh isolated test daemon')
local script = vim.uv.cwd() .. '/lua/compos/support/direct-apply.scm'
local group = ok(tasks.create, 'Job Applications', root)
local g = group.id
assert(eval([[(begin
  (set! chat-compact-percent 0)
  (set-symbol-value! 'chat-summary-turn! (lambda (b) #t))
  (define-connector! "apply-test" '(backend "stub" script (((type chunk text "Fixture job")))))
  (define (bf-worker) (or (subagent-spawner) ""))
  (define (bf-stop tag why) (json-encode (list 'status "paused" 'reason tag)))
  (define (bf-send worker args answers dir) (error "No browser in test"))
  (let ((g ]] .. str(g) .. [[))
    (write-file! (group-config-file g) (group-config--defaults-text
      (list 'cwd (group-cwd g) 'llm '(connector "apply-test"))))
    (group-config-load! g)
    (let ((r (eval-string-safe (read-file ]] .. str(script) .. [[))))
    (and (eq? (car r) 'ok) (equal? (plist-get (llm-chat-bundle g) 'connector) "apply-test")
      (equal? (plist-get (connector-config "apply-test") 'backend) "stub")))))]]))
local function newjob(n)
  return ok(tasks.create_task, g, {
    title = 'Synthetic role ' .. n,
    project = 'applications',
    source = 'https://job-boards.greenhouse.io/example/jobs/' .. n,
  })
end
local function lookup(t)
  return vim.iter((ok(tasks.list_tasks, g))):find(function(row)
    return row.id == t.id
  end)
end
local function send(t, revision)
  return call(chats.send, g, t.assignee or false, assert(prompts.apply(t)), {
    task_id = t.id,
    expected_state = t.state,
    expected_assignee = t.assignee or '',
    from_chat = t.assignee ~= nil,
    application = revision or prompts.identity(t),
  })
end
local function start(t)
  local err, row = send(t)
  assert(not err, err)
  assert(row.connector == 'apply-test' and row.delivery == 'sent')
  local active = lookup(t)
  assert(active.state == 'doing' and active.assignee == row.id)
  return row.id:gsub(':', '-')
end
local function direct(t, slug)
  return eval(
    '(with-edit-author '
      .. str('agent:' .. slug)
      .. ' (lambda () (background-forms-direct? '
      .. str(t.id)
      .. ')))'
  )
end
local function final(t, slug, json)
  -- Use a fake driver and an isolated, empty private input folder.
  return vim.json.decode(eval([[(with-edit-author ]] .. str('agent:' .. slug) .. [[
    (lambda () (with-stubs
      (list (list 'browser--tool-allowed? (lambda () #t))
            (list 'expand-path (lambda (p) ]] .. str(root) .. [[))
            (list 'bf-send (lambda (worker args answers dir)
               (unless (and (equal? (car args) "submit") (bf-apply-bound? (nth 2 args) worker (nth 3 args)))
                 (error "No live grant"))
               ]] .. str(json) .. [[)))
      (lambda () (background-forms-submit! "fixture" ]] .. str(t.id) .. [[ "{\"test\":true}")))))]]))
end
local t = newjob(1111)
local old = prompts.identity(t)
t = ok(tasks.update, g, t.id, { title = 'Replacement' })
assert(send(t, old):match('changed'))
assert(not lookup(t).assignee)
local slug = start(t)
assert(direct(t, slug) and not direct(t, 'chat-100-1'))
assert(not eval('(bf-apply-bound? ' .. str(t.id) .. ' ' .. str(slug) .. ' ' .. str(t.source) .. ')'))
local good = '{"status":"confirmed","attempted":true,"retry":false,"evidence":"application_received"}'
assert(final(t, 'chat-100-1', good).reason == 'not_authorized')
assert(direct(t, slug))
local result = final(t, slug, good)
assert(result.status == 'confirmed' and result.boardUpdated, vim.inspect(result))
assert(lookup(t).applied and final(t, slug, good).reason == 'not_authorized')
assert(call(tasks.create_task, g, {
  title = 'Same job',
  project = 'applications',
  source = 'https://boards.greenhouse.io/embed/job_app?for=example&token=1111',
}):find('Already tracked'))
local stale = ok(tasks.update, g, t.id, { state = 'todo' })
assert(send(stale):find('previous application'))
for i, data in ipairs({
  { '{"status":"uncertain","attempted":true,"retry":false}', 'review' },
  { '{"status":"blocked","reason":"form_changed","attempted":false,"retry":false}', 'blocked' },
  { '{"status":"blocked","reason":"invalid","retry":false}', 'review' },
  { '{"status":"confirmed","attempted":true,"evidence":"arbitrary","retry":false}', 'review' },
}) do
  local job = newjob(2000 + i)
  local actor = start(job)
  local answer = final(job, actor, data[1])
  local current = lookup(job)
  assert(answer.boardUpdated and current.state == data[2] and not current.applied, vim.inspect(answer))
  if current.state == 'review' then
    assert(require('compos.jobs').verify(current))
  end
  assert(final(job, actor, good).reason == 'not_authorized')
end
local answer = newjob(3001)
local actor = start(answer)
eval('(begin (todo-block ' .. str(answer.id) .. ' "Which location?") #t)')
assert(not direct(answer, actor))
local _, questions = ok(tasks.list_tasks, g)
local question = assert(vim.iter(questions):find(function(q)
  return q.id == answer.id
end))
local saved = ok(require('compos.answers').send, g, question, 'Example location')
assert(saved.delivery == 'saved' and lookup(answer).state == 'todo')
assert(direct(answer, actor))
ok(tasks.update, g, answer.id, { state = 'blocked', status = 'Blocked: browser connection missing' })
ok(tasks.update, g, answer.id, { state = 'todo' })
assert(not direct(answer, actor))
local swapped = newjob(3002)
local first = start(swapped)
ok(tasks.update, g, swapped.id, { title = 'New destination' })
ok(tasks.update, g, swapped.id, { title = swapped.title })
assert(not direct(swapped, first))
local stop = newjob(3003)
local worker = start(stop)
eval('(begin (bf-apply-stop! ' .. str(worker) .. ') #t)')
assert(not direct(stop, worker))
print(
  'Direct application: scoped dispatch, verified receipt, duplicates, questions, revocation and uncertainty passed'
)
