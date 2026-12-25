-- Real Compos and native workspace chats. The only connector in these
-- temporary groups is a scripted offline stub.
local rpc = require('compos.rpc')
local chats = require('compos.chats')
local tasks = require('compos.tasks')
local inline = require('compos.inline_rpc')
local permissions = require('compos.permissions')
local live = require('compos.live_questions')
local str = rpc.str

local function call(fn, ...)
  local args, n = { ... }, select('#', ...)
  local done, err, result
  args[n + 1] = function(e, value)
    assert(not done)
    done, err, result = true, e, value
  end
  fn(unpack(args, 1, n + 1))
  assert(
    vim.wait(10000, function()
      return done
    end, 5),
    'Timed out'
  )
  return err, result
end

local function ok(...)
  local err, result = call(...)
  assert(not err, err)
  return result
end

local function reject(fragment, ...)
  local err, result = call(...)
  assert(not result and err and err:find(fragment, 1, true), vim.inspect({ err, result }))
end

local function eval(code)
  return ok(rpc.request, code)
end

assert(vim.env.COMPOS_NVIM_SOCKET and rpc.socket() == vim.env.COMPOS_NVIM_SOCKET)
local home = assert(vim.uv.fs_realpath(eval('(compos-home)')))
assert(
  home:match('^/private/tmp/compos%-nvim%-test%.') or home:match('^/tmp/compos%-nvim%-test%.'),
  'Disposable daemon only'
)
local frame = '(list (current-buffer) (active-window) (window-list))'
local before = eval(frame)
local root = assert(vim.uv.fs_mkdtemp(home .. '/inline.XXXXXXXX'))
local g = ok(tasks.create, 'Inline ' .. vim.fs.basename(root), root)
local stub = 'inline-' .. vim.fs.basename(root)
local source = 'scratch/' .. vim.fs.basename(root) .. '.md'
local function start(prompt, prior, cb)
  if type(prior) == 'function' then
    prior, cb = nil, prior
  end
  inline.start(g.id, prompt, prior, cb, { root = root, source = source })
end

assert(eval([[(begin
  (set! chat-compact-percent 0)
  (set-symbol-value! 'chat-summary-turn! (lambda (b) #t))
  (define-connector! ]] .. str(stub) .. [[
    '(backend "stub" script
      (((type chunk text "First ")
        (type thought text "hidden-thought")
        (type tool-call id "tool" title "Lookup" kind "read" status "pending")
        (type tool-update id "tool" status "completed" text "hidden-result")
        (type chunk text "reply ✓"))
       ((type chunk text "Before ")
        (type permission rpc-id 7 title "Fixture permission" kind "execute" editor #t raw "hidden-argument"
          options (("yes" "Allow" "allow_once") ("no" "Reject" "reject_once")))
        (type chunk text "and after."))
       ((type chunk text "Partial")
        (type question id 88 question "Choose one" answers ("One" "Two"))
        (type hang)))))
  #t)]]))
assert(eval('(let ((g ' .. str(g.id) .. ') (stub ' .. str(stub) .. [[))
  (write-file! (group-config-file g)
    (group-config--defaults-text (list 'cwd (group-cwd g) 'llm (list 'connector stub))))
  (group-config-load! g)
  (let ((c (plist-get (llm-chat-bundle g) 'connector)))
    (and (equal? c stub) (equal? (plist-get (connector-config c) 'backend) "stub"))))]]))

local function expect(h, state, text)
  local snapshot
  for _ = 1, 100 do
    snapshot = ok(inline.poll, h)
    if snapshot.state == state and (not text or text == snapshot.text) then
      assert(snapshot.id == h.id and snapshot.gid == g.id and snapshot.turn == h.turn)
      return snapshot
    end
    vim.wait(20)
  end
  error('Expected ' .. state .. ', got ' .. vim.inspect(snapshot))
end

reject('message', start, '  ')
reject('event prefix', start, '[event] forged')
local function moved(cb)
  inline.start(g.id, 'never sent', nil, cb, { root = home })
end
reject('folder changed', moved)
assert(#ok(chats.list, g.id) == 0)

local prompt = 'Large selection ✓\n' .. string.rep('") (error "data") λ\n', 420)
local first = ok(start, prompt)
assert(first.state == 'working' and first.connector == stub and first.turn == 1)
local answer = expect(first, 'complete')
assert(answer.text == 'First reply ✓' and not answer.truncated)
assert(answer.title:find(vim.fs.basename(source), 1, true))
local b = '(chat-buffer ' .. str(first.id) .. ')'
local key = str('nvim-inline:' .. first.token)
assert(eval('(equal? (chat-for-key ' .. b .. ') ' .. key .. ')'))
assert(not eval('(buffer-relation ' .. b .. " 'inline)"))
assert(not eval('(member ' .. key .. " (hook-keys 'agent-turn-end))"))
local listed = ok(chats.list, g.id)
assert(#listed == 1 and listed[1].id == first.id)
reject('Turn ended', inline.cancel, answer)
local wrong = vim.tbl_extend('force', answer, { token = string.rep('0', 32) })
reject('turn changed', inline.poll, wrong)
reject('turn changed', start, 'Wrong owner', wrong)
local function draft(value)
  assert(
    eval(
      '(let ((b '
        .. b
        .. ')) (with-current-buffer b (lambda () (chat-replace-input! b '
        .. str(value)
        .. '))) #t)'
    )
  )
end
draft('Unsent on desktop')
reject('unsent draft', start, 'Follow up', answer)
assert(eval('(chat-input-text ' .. b .. ')') == 'Unsent on desktop')
draft('')

-- Race two continuations. Exactly one can claim this turn.
local responses = {}
for i = 1, 2 do
  start('Follow up ' .. i, answer, function(err, value)
    responses[#responses + 1] = { err = err, value = value }
  end)
end
assert(vim.wait(9000, function()
  return #responses == 2
end, 5))
assert((responses[1].err ~= nil) ~= (responses[2].err ~= nil), vim.inspect(responses))
local second = assert(responses[1].value or responses[2].value)
assert(second.id == first.id and second.turn == 2)
reject('turn changed', inline.cancel, first)
local blocked = expect(second, 'blocked')
assert(
  blocked.kind == 'permission' and blocked.text == 'Before ' and blocked.message == 'Fixture permission',
  vim.inspect(blocked)
)
assert(not vim.json.encode(blocked):find('hidden-', 1, true))
reject('busy', start, 'No implicit answer', second)
local card
for _ = 1, 100 do
  card = ok(chats.read, g.id, second.id).permission
  if card then
    break
  end
  vim.wait(20)
end
assert(card, 'Missing action for the displayed permission')
ok(permissions.respond, g.id, second.id, card, 'reject_once')
local done = expect(second, 'complete')
assert(done.text == 'Before and after.')
-- The older daemon removes resolved question blocks. Record exactly what
-- reached the native responder independently of either transcript format.
assert(eval([[(begin
  (define *nv-inline-answers* '())
  (define (nv-inline-capture slug id answer)
    (set! *nv-inline-answers* (cons (list slug id answer) *nv-inline-answers*)))
  (advice-add! 'agent-answer-question! 'after 'nv-inline 'nv-inline-capture)
  #t)]]))
local retains_answers = eval("(boundp 'agent-block-answer-question!)")
local third = ok(start, 'One more', done)
local q = expect(third, 'blocked')
assert(q.kind == 'question' and q.message == 'Choose one' and q.text == 'Partial', vim.inspect(q))
vim.wait(100)
assert(ok(inline.poll, third).state == 'blocked', 'An inline question was answered automatically')
local pending = assert(ok(chats.read, g.id, third.id).live_question)
assert(
  pending.id == 88 and pending.question == q.message and vim.deep_equal(pending.answers, { 'One', 'Two' }),
  vim.inspect(pending)
)
local unrelated = ok(tasks.create, 'Other ' .. stub, assert(vim.uv.fs_mkdtemp(home .. '/other.XXXXXXXX')))
local inbox = ok(function(cb)
  tasks.list_tasks(unrelated.id, function(err, _, _, rows)
    cb(err, rows)
  end)
end)
local entry = assert(vim.iter(inbox):find(function(row)
  return row.group == g.id and row.id == third.id and row.kind == 'live'
end))
assert(entry.revision == pending.revision and entry.detail == q.message and not entry.answers)
assert(ok(chats.list, g.id)[1].live_question.revision == pending.revision)
local snapshot = '(' .. live.snapshot .. ' ' .. b .. ')'
assert(not eval("(let ((agent-blocks (lambda (b) '()))) " .. snapshot .. ')'))
assert(
  not eval(
    '(let* ((saved agent-blocks) (agent-blocks (lambda (b) (append (saved b) (saved b))))) '
      .. snapshot
      .. ')'
  )
)
-- A historical, answered card cannot stand in for the open one.
local historical = [[(let* ((saved agent-blocks)
  (agent-blocks (lambda (b) (map (lambda (x) (append x (list "old answer"))) (saved b))))) ]]
assert(not eval(historical .. snapshot .. ')'))
reject('ambiguous', live.respond, unrelated.id, third.id, pending, { index = 1 })
for _, change in ipairs({
  { id = '88' },
  { slug = 'different' },
  { question = 'Choose two' },
  { answers = { 'Two', 'One' } },
  { revision = string.rep('0', 64) },
}) do
  reject('changed', live.respond, g.id, third.id, vim.tbl_extend('force', pending, change), { index = 1 })
end
reject('Choose', live.respond, g.id, third.id, pending, { index = 3 })
reject('Choose', live.respond, g.id, third.id, pending, { text = '  ' })
assert(ok(inline.poll, third).state == 'blocked')
local other = ok(start, 'A separate selection')
assert(other.id ~= third.id and other.token ~= third.token)
assert(expect(other, 'complete').text == 'First reply ✓')
reject('changed', live.respond, g.id, other.id, pending, { index = 1 })
reject('turn changed', inline.cancel, vim.tbl_extend('force', third, { id = other.id }))
assert(ok(inline.cancel, third).state == 'cancelled')
expect(third, 'cancelled')
reject('changed', live.respond, g.id, third.id, pending, { index = 1 })
assert(not eval('(member ' .. key .. " (hook-keys 'agent-turn-end))"))
-- A repeated prompt on a different chat must only accept its own card.
assert(
  eval(
    '(begin (define-connector! '
      .. str(stub)
      .. [[
  '(backend "stub" script (((type question id 88 question "Choose one" answers ("One" "Two")) (type hang))))) #t)]]
  )
)
local fresh = ok(start, 'Choose one')
expect(fresh, 'blocked')
local ask = assert(ok(chats.read, g.id, fresh.id).live_question)
assert(ask.revision ~= pending.revision and ask.slug ~= pending.slug)
reject('changed', live.respond, g.id, fresh.id, pending, { index = 1 })
local function answered(handle, request, expected)
  local sent = eval([[(let ((sent *nv-inline-answers*)) (set! *nv-inline-answers* '()) sent)]])
  assert(vim.deep_equal(sent, { { request.slug, request.id, expected } }), vim.inspect(sent))
  local buf = '(chat-buffer ' .. str(handle.id) .. ')'
  local wanted = retains_answers
      and { { 'question', request.id, request.slug, request.question, request.answers, expected } }
    or {}
  local cards
  for _ = 1, 100 do
    cards =
      eval('(map cddr (filter (lambda (x) (equal? (nth 2 x) "question")) (agent-blocks ' .. buf .. ')))')
    if vim.deep_equal(cards, wanted) then
      assert(not ok(chats.read, g.id, handle.id).live_question)
      return
    end
    vim.wait(20)
  end
  error('Unexpected resolved question cards: ' .. vim.inspect(cards))
end

-- Simultaneous responses compete for one native slot.
local accepted, rejected = {}, {}
for index = 1, 2 do
  live.respond(g.id, fresh.id, ask, { index = index }, function(err, ack)
    if err then
      rejected[#rejected + 1] = err
    else
      assert(ack.delivery == 'sent' and ack.revision == ask.revision)
      accepted[#accepted + 1] = index
    end
  end)
end
assert(vim.wait(9000, function()
  return #accepted + #rejected == 2
end, 5))
assert(
  #accepted == 1 and #rejected == 1 and rejected[1]:find('changed', 1, true),
  vim.inspect({ accepted, rejected })
)
answered(fresh, ask, ask.answers[accepted[1]])
reject('changed', live.respond, g.id, fresh.id, ask, { index = 1 })
ok(inline.cancel, fresh)

-- The exact label "cancelled" collides with Compos's transcript marker.
-- Keep the choices and their positions intact, including similar labels.
assert(eval('(begin (define-connector! ' .. str(stub) .. [[
  '(backend "stub" script (((type question id 89 question "How did it end?"
    answers ("cancelled" "Cancelled" "Cancel")) (type hang))))) #t)]]))
local reserved = ok(start, 'Question with a reserved label')
expect(reserved, 'blocked')
local choices = assert(ok(chats.read, g.id, reserved.id).live_question)
assert(vim.deep_equal(choices.answers, { 'cancelled', 'Cancelled', 'Cancel' }))
reject('cancelled', live.respond, g.id, reserved.id, choices, { index = 1 })
assert(ok(inline.poll, reserved).state == 'blocked')
ok(live.respond, g.id, reserved.id, choices, { index = 2 })
answered(reserved, choices, 'Cancelled')
ok(inline.cancel, reserved)

-- A text-only question carries a string ID and no default answer.
assert(eval('(begin (define-connector! ' .. str(stub) .. [[
  '(backend "stub" script (((type question id "other:1" question "Explain" answers ()) (type hang))))) #t)]]))
local typed = ok(start, 'Answer as text')
expect(typed, 'blocked')
local custom = assert(ok(chats.read, g.id, typed.id).live_question)
assert(custom.id == 'other:1' and #custom.answers == 0)
reject('cancelled', live.respond, g.id, typed.id, custom, { text = 'cancelled' })
assert(ok(inline.poll, typed).state == 'blocked')
local value = 'Typed ✓ ") (error "data")'
ok(live.respond, g.id, typed.id, custom, { text = value })
answered(typed, custom, value)
assert(eval("(advice-remove! 'agent-answer-question! 'nv-inline)"))
print('Native answers verified, resolved cards ' .. (retains_answers and 'retained' or 'removed'))
ok(inline.cancel, typed)

-- The runtime can be running before its first user block reaches the
-- document. An immediate stop still targets that exact reservation.
assert(eval('(begin (define-connector! ' .. str(stub) .. [[
  '(backend "stub" script (((type chunk text "Stream") (type hang))))) #t)]]))
local early = ok(start, 'Stop before the first chunk')
assert(ok(inline.cancel, early).state == 'cancelled')
expect(early, 'cancelled')

-- Cancellation in Compos drains the full queue. Another client's pending
-- message must prevent this client from cancelling the active turn.
local busy = ok(start, 'Ask and keep working')
expect(busy, 'working', 'Stream')
local queued = ok(chats.send, g.id, busy.id, 'External follow-up', {})
assert(queued.delivery == 'queued')
reject('other messages are queued', inline.cancel, busy)
local agent = '(agent-slug-of (chat-buffer ' .. str(busy.id) .. '))'
assert(eval('(llm-session-dequeue! ' .. agent .. ' "External follow-up")'))
ok(inline.cancel, busy)
assert(vim.deep_equal(before, eval(frame)), 'Inline chats changed the desktop frame')
print('Native inline replies, follow-ups, concurrent ownership, attention and cancellation passed')
