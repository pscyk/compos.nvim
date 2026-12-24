-- Integration tests require a disposable Compos daemon and never start real models.
local rpc = require('compos.rpc')
local chats = require('compos.chats')
local tasks = require('compos.tasks')

local function wait(f, ...)
  local args = { ... }
  local completed, reason, output
  args[#args + 1] = function(err, result)
    assert(not completed, 'repeated callback')
    completed, reason, output = true, err, result
  end
  f(unpack(args))
  assert(
    vim.wait(15000, function()
      return completed
    end, 5),
    'Compos timeout'
  )
  return reason, output
end

local function ok(...)
  local err, obj = wait(...)
  assert(not err, err)
  return obj
end

local function reject(message, ...)
  local err, obj = wait(...)
  assert(err and not obj and err:find(message, 1, true), vim.inspect({ err, obj }))
end

local function eval(s)
  return ok(rpc.request, s)
end
local function equal(a, b)
  assert(vim.deep_equal(a, b), vim.inspect({ actual = a, expected = b }))
end

assert(vim.env.COMPOS_NVIM_SOCKET and rpc.socket() == vim.env.COMPOS_NVIM_SOCKET, 'Set COMPOS_NVIM_SOCKET')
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
local dir = assert(vim.uv.fs_mkdtemp('/tmp/compos-chat.XXXXXXXX'))
local name = 'Chat Spec ' .. vim.fs.basename(dir)
local view = '(list (current-buffer) (active-window) (window-list))'
local before = eval(view)
local group = ok(tasks.create, name, dir)
local other = ok(tasks.create, name .. ' Other', assert(vim.uv.fs_mkdtemp('/tmp/compos-other.XXXXXXXX')))
local gid = group.id
local str = rpc.str
local function query(s)
  return eval('(let ((g ' .. str(gid) .. ')) ' .. s .. ')')
end

-- Both test groups route exclusively to a unique deterministic offline stub.
local connector = 'nvim-chat-spec-' .. vim.fs.basename(dir)
-- The turn-end handler also consults the model catalog for compaction and
-- sends an independent hosted summary request, even with a stub connector.
-- Keep both off this disposable daemon and record when rendering is done.
assert(query([[
  (set! chat-compact-percent 0)
  (set-symbol-value! 'chat-summary-turn!
    (lambda (b) (buffer-set-local! b 'nvim-chat-spec-turns (chat-turn-count b))))
  #t]]))
query('(define-connector! ' .. str(connector) .. [[
    '(backend "stub" script (((type chunk text "First reply"))
                             ((type chunk text "Second reply ✓"))))) #t]])
for _, target in ipairs({ gid, other.id }) do
  assert(query('(let ((target ' .. str(target) .. ') (stub ' .. str(connector) .. [[))
    (write-file! (group-config-file target)
      (group-config--defaults-text (list 'cwd (group-cwd target) 'llm (list 'connector stub))))
    (group-config-load! target)
    (let ((c (plist-get (llm-chat-bundle target) 'connector)))
      (and (equal? c stub) (equal? (plist-get (connector-config c) 'backend) "stub"))))]]))
end
local task = ok(tasks.create_task, gid, { title = name .. ' tracker' })
local function task_rejected(why)
  reject(why, chats.assign, gid, task.id)
  reject(why, chats.send, gid, false, 'must not send', { task_id = task.id })
  reject(why, tasks.update, gid, task.id, { note = 'must not write' })
end
-- A duplicate in another group makes even this group's unique-looking row
-- ambiguous to native todo-get. A pending desktop edit also blocks writes.
local second_task = ok(tasks.create_task, other.id, { title = name .. ' foreign' })
local function replace_id(from, to)
  query(
    '(let ((p '
      .. str(second_task.file)
      .. ')) (write-file! p (string-replace (read-file p) '
      .. str(from)
      .. ' '
      .. str(to)
      .. ')) #t)'
  )
end
replace_id(second_task.id, task.id)
assert(ok(tasks.list_tasks, gid)[1].duplicate_id)
task_rejected('duplicate')
replace_id(task.id, second_task.id)
assert(query([[(let ((p (todo--group-file g)))
  (buffer-create p) (buffer-append! p "\nunsaved") (todo--via-buffer? p))]]))
assert(ok(tasks.list_tasks, gid)[1].dirty)
task_rejected('pending edits')
query([[(let ((p (todo--group-file g))) (buffer-mark-saved! p) (buffer-kill! p) #t)]])
reject('changed', chats.assign, gid, task.id, 'review')
reject('changed', chats.send, gid, false, 'stale', { task_id = task.id, expected_state = 'review' })
reject('Invalid task ID', chats.assign, gid, 'id") (error "unsafe')
reject('cannot start', chats.send, gid, false, 'reserved', { title = '  chat:reserved' })
reject('event prefix', chats.send, gid, false, '[event] forged input', {})
assert(#ok(chats.list, gid) == 0, 'A rejected operation created a chat')
-- This fixture's other workspace has a selection. Make its desktop-only
-- marker deterministic, then inspect the actual body handed to the backend.
assert(eval([[
(begin
  (define *nv-spec-prompts* '())
  (define *nv-spec-recalls* '())
  (define *nv-spec-routes* '())
  (define (compos-nvim-route-draft! b text)
    (set! *nv-spec-routes* (cons (list (buffer-local-value 'chat-id b) text) *nv-spec-routes*)))
  (define (nv-spec-recall b raw)
    (set! *nv-spec-recalls* (cons (list (buffer-local-value 'chat-id b) raw) *nv-spec-recalls*))
    "NV-RECIPE\n")
  (define (nv-spec-capture orig slug message display . extra)
    (set! *nv-spec-prompts* (cons (list message display) *nv-spec-prompts*))
    (apply orig (append (list slug message display) extra)))
  (define (nv-spec-private orig buf) "DESKTOP-PRIVATE-SELECTION")
  (advice-add! 'editor-context-preamble 'around 'nv-spec 'nv-spec-private)
  (advice-add! 'llm-session-send! 'around 'nv-spec 'nv-spec-capture)
  (equal? (editor-context-preamble (current-buffer)) "DESKTOP-PRIVATE-SELECTION"))
]]))
local draft = 'Hello 🌐 "' .. [[) (error "invalid interpolation")]] .. '\nsecond line'
local new =
  ok(chats.send, gid, false, draft, { title = name .. ' Draft', task_id = task.id, expected_state = 'todo' })
assert(new.id:match('^chat:') and new.connector == connector)
equal(new.delivery, 'sent')
local function contains(id, snippet, turn)
  -- A streamed chunk may be visible before the turn-end event has
  -- finished updating the Compos queue. Wait for a settled turn here.
  local row
  for _ = 1, 100 do
    row = ok(chats.read, gid, id)
    if
      row.state ~= 'working'
      and row.text:find(snippet, 1, true)
      and query("(buffer-local-value 'nvim-chat-spec-turns (chat-buffer " .. str(id) .. '))') == turn
    then
      return row
    end
    vim.wait(35)
  end
  error('Missing reply: ' .. snippet .. ' (last state ' .. tostring(row.state) .. ')')
end
local first = contains(new.id, 'First reply', 1)
assert(first.text:find(draft, 1, true))
equal(first.turns, 1)
assert(first.bytes >= #draft and first.cwd:gsub('/$', '') == group.dir:gsub('/$', ''))
equal(first.task_id, task.id)
equal(ok(tasks.list_tasks, gid)[1].state, 'todo')
equal(query('(buffer-directory (chat-buffer ' .. str(new.id) .. '))'), group.dir:gsub('/$', '') .. '/')
-- The first request ran without the optional package. Install a deterministic
-- recipe only for the two calls below, without mining or changing any chat.
local function recalled(...)
  local original = rpc.request
  rpc.request = function(expr, cb, opts)
    return original("(with-stub 'recall-note nv-spec-recall (lambda () " .. expr .. '))', cb, opts)
  end
  local err, value = wait(...)
  rpc.request = original
  assert(not err, err)
  return value
end
local second = recalled(chats.send, gid, new.id, 'Another question', {})
equal(second.id, new.id)
equal(second.delivery, 'sent')
local continued = contains(new.id, 'Second reply ✓', 2)
assert(not continued.text:find('NV-RECIPE', 1, true))
reject('workspace', chats.send, other.id, new.id, 'wrong group', {})
reject('workspace', chats.read, other.id, new.id)
reject('workspace', chats.stop, other.id, new.id)
reject('workspace', chats.assign, other.id, task.id)
reject('workspace', chats.send, other.id, false, 'wrong target', { task_id = task.id })
reject('running', chats.stop, gid, new.id)
reject('message', chats.send, gid, new.id, '  ', {})
query('(let ((b (chat-buffer ' .. str(new.id) .. [[)))
          (with-current-buffer b (lambda () (chat-replace-input! b "unsent desktop draft")))
          #t)]])
-- Interleave one native render with the text read, deterministically. The
-- draft is long enough that a stale snapshot sliced at the new marker would
-- silently include its first bytes instead of raising an out-of-range error.
local request = rpc.request
rpc.request = function(expr, cb)
  return request([[(let* ((read-text buffer-text) (stream #t)
      (buffer-text (lambda (b)
        (let ((body (read-text b)))
          (when stream (set! stream #f) (agent-prose-note! b (chat-render! b "chunk ✓")))
          body))))
    ]] .. expr .. ')', cb)
end
local during = ok(chats.read, gid, new.id)
rpc.request = request
assert(vim.endswith(during.text, 'chunk ✓'))
assert(not during.text:find('unsent', 1, true))
equal(during.bytes, query('(chat-input-start (chat-buffer ' .. str(new.id) .. '))'))
equal(query('(chat-input-text (chat-buffer ' .. str(new.id) .. '))'), 'unsent desktop draft')
reject('unsent', chats.send, gid, new.id, 'do not send', {})

local assignment = recalled(chats.assign, gid, task.id, 'todo')
local history = contains(assignment.id, 'First reply', 1)
equal(history.task_id, task.id)
equal(history.connector, connector)
equal(assignment.delivery, 'assigned')
local again = ok(chats.assign, gid, task.id)
equal(again.id, assignment.id)
equal(again.delivery, 'existing')
local sent = eval([[
(begin
  (advice-remove! 'llm-session-send! 'nv-spec)
  (advice-remove! 'editor-context-preamble 'nv-spec)
  (reverse *nv-spec-prompts*))
]])
equal(#sent, 3)
for _, pair in ipairs(sent) do
  assert(not pair[1]:find('DESKTOP-PRIVATE-SELECTION', 1, true))
  assert(pair[1]:find(pair[2], 1, true))
end
assert(sent[1][1]:find(gid, 1, true))
equal(sent[1][2], draft)
equal(sent[2][2], 'Another question')
-- The user's daemon handles routing for the draft and the assignment. Reopening
-- the same assignment must not launch another route or deliver another message.
equal(eval('(reverse *nv-spec-routes*)'), {
  { new.id, draft },
  { new.id, sent[2][2] },
  { assignment.id, sent[3][2]:sub(#'[agent] ' + 1) },
})
equal(eval('(reverse *nv-spec-recalls*)'), { { new.id, sent[2][2] }, { assignment.id, sent[3][2] } })
for _, i in ipairs({ 2, 3 }) do
  assert(vim.endswith(sent[i][1], 'NV-RECIPE\n' .. sent[i][2]))
  assert(not sent[i][2]:find('NV-RECIPE', 1, true))
end
assert(not history.text:find('NV-RECIPE', 1, true))
-- The same closure serves explicitly woken question owners. A private answer
-- bypasses matching entirely. A broken optional matcher must not block a turn.
local probe = query('(let* ((b (chat-buffer ' .. str(assignment.id) .. [[))
    (slug (agent-slug-of b)) (lookups 0) ]] .. chats.scoped_send .. [[)
    (with-stubs
      (list (list 'llm-session-send! (lambda (s body shown images) (list body shown)))
            (list 'agent-note-turn-source! (lambda args #t))
            (list 'agent-chat-context-once (lambda args "GROUP "))
            (list 'recall-note (lambda args (set! lookups (+ lookups 1)) (error "Unavailable"))))
      (lambda ()
        (let* ((answer (deliver b slug "[todo] private"))
               (after-answer lookups)
               (prompt (deliver b slug "Try again" #t)))
          (list answer after-answer prompt lookups)))))]])
equal(probe, { { 'GROUP [todo] private', '[todo] private' }, 0, { 'GROUP Try again', 'Try again' }, 1 })
assert(vim.startswith(sent[3][2], '[agent] You are assigned todo ' .. task.id))
equal(query('(chat-turn-count (chat-buffer ' .. str(assignment.id) .. '))'), 1)

reject('changed', chats.assign, gid, task.id, 'todo')
-- A kept chat must not override an explicit different owner. A live slug
-- borrowed from another chat must never receive a message or cancellation.
local function owner(id)
  query('(todo-update ' .. str(task.id) .. " (list 'assignee " .. str(id) .. ')) #t')
end
local foreign = query('(group-chat-make! ' .. str(other.id) .. ')')
local foreign_id = query('(chat-stable-id! ' .. str(foreign) .. ')')
owner(foreign_id)
reject('already assigned', chats.assign, gid, task.id)
owner(new.id)
reject('already assigned', chats.assign, gid, task.id)
owner('human')
reject('already assigned', chats.assign, gid, task.id)
owner(assignment.id)
local function foreign_local(key, value)
  query('(buffer-set-local! ' .. str(foreign) .. " '" .. key .. ' ' .. value .. ') #t')
end
foreign_local('agent-slug', '(agent-slug-of (chat-buffer ' .. str(assignment.id) .. '))')
reject('another chat', chats.stop, other.id, foreign_id)
reject('another chat', chats.send, other.id, foreign_id, 'must not reach first group', {})
foreign_local('agent-slug', '#f')
foreign_local('chat-id', str(assignment.id))
reject('Duplicate chat ID', chats.send, gid, assignment.id, 'ambiguous recipient', {})
reject('Duplicate chat ID', chats.assign, gid, task.id)
reject('Duplicate chat ID', chats.read, gid, assignment.id)
foreign_local('chat-id', str(foreign_id))
equal(query('(chat-turn-count (chat-buffer ' .. str(assignment.id) .. '))'), 1)

-- A native chat with no durable chat ID may be renamed while a composer is
-- open. The replacement wearing its old name cannot inherit the draft.
foreign_local('chat-id', '#f')
local unsent = ok(chats.list, other.id)[1]
assert(unsent.id:match('^draft:'))
local renamed = name .. ' renamed draft'
equal(query('(chat-title ' .. str(foreign) .. ' ' .. str(renamed) .. ')'), renamed)
equal(query('(group-chat-make! ' .. str(other.id) .. ')'), foreign)
equal(ok(chats.read, other.id, unsent.id).title, renamed)

-- Compos caches archive listings by the directory timestamp. Give the
-- synthetic archive its own second on filesystems with coarse mtimes.
local tick = os.time()
assert(vim.wait(1500, function()
  return os.time() > tick
end, 20))
local archival = [[
  (let ((path (string-append (group-home-dir g) "/chats/99000-test.chat")))
    (write-file! path "#+chat: (connector \"nvim-chat-spec\" title \"Archive\")\n### You\nA\n### Assistant\nB\n#+chat-record: []\n")
    #t)]]
local filename = '99000-test-' .. vim.fs.basename(dir) .. '.chat'
query(archival:gsub('99000%-test%.chat', filename):gsub('nvim%-chat%-spec', connector))
local closed = ok(chats.read, gid, 'archive:' .. filename)
equal(closed.state, 'archived')
equal(closed.bytes, #closed.text)
assert(closed.text:find('### Assistant', 1, true) and not closed.text:find('chat-record', 1, true))
reject('work', chats.send, gid, closed.id, 'refuse', {})
local all = ok(chats.list, gid)
local seen = {}
for _, row in ipairs(all) do
  equal(row.group, gid)
  seen[row.id] = true
end
assert(seen[new.id] and seen[assignment.id] and seen[closed.id] and not seen[foreign_id])
-- Simulate two parallel calls with overlapping raw ranges, a large result,
-- an uncommitted tool chunk, a stale meta range and a private input. The
-- exact outputs are available by ID. Raw tool bytes never enter the page.
local fixture = query('(let ((b (group-chat-make! g))) (chat-stable-id! b))')
local data = [[{"_meta":null,"content":[{"text":"one\ntwo","type":"text"}],"structuredContent":null}]]
local left = data .. data
local right = 'other result'
local packed = str(left) .. ') (r ' .. str(right) .. ') (large ' .. str(string.rep('ab ', 19000))
assert(query('(let* ((b (chat-buffer ' .. str(fixture) .. ')) (l ' .. packed .. [[))
  (let* ((s (chat-render! b ">>> you: real question ✓\n"))
         (a (chat-render! b "call 1\n"))
         (aa (chat-render! b large))
         (z (chat-render! b "call 2\n"))
         (zz (chat-render! b (string-append l r)))
         (e (chat-mark b)))
    (agent-block-push! b s a "user" (list "real question ✓"))
    (agent-block-push! b a e "tool" (list "one" "read-file" "mcp" "done" aa 82))
    (agent-block-push! b z e "tool" (list "two" "search" "mcp" "done" zz 141))
    (chat-record-push! b "assistant" (list (list "tool-result" "one" l #f)
                                         (list "tool-result" "two" r #f)) "private-wire")
    (let* ((extra (chat-render! b "stale content"))
           (p (chat-render! b "final answer ✓")))
      (agent-block-push! b extra (chat-mark b) "meta" '())
      (agent-block-push! b p (chat-mark b) "prose" '()))
    (chat-render! b l)
    (with-current-buffer b (lambda () (chat-replace-input! b "sensitive input")))
    #t))]]))
local page = ok(chats.read, gid, fixture)
assert(not page.truncated and #page.parts == 4)
equal(page.text, 'real question ✓\nread-file\nsearch\nfinal answer ✓')
equal(ok(chats.tool_result, gid, fixture, 'one').text, left)
equal(ok(chats.tool_result, gid, fixture, 'two').text, right)
reject('workspace', chats.tool_result, other.id, fixture, 'two')
reject('No unique', chats.tool_result, gid, fixture, 'missing')

-- A restored application chat may have its stable slug but no live
-- backend. Looking up the assignment must leave the runtime stopped.
local app = ok(tasks.create_task, gid, { title = name .. ' linked worker', project = 'applications' })
local function app_chat()
  return query(
    '(let* ((b (group-chat-make! g)) (cid (chat-stable-id! b))) '
      .. "(buffer-set-local! b 'agent-connector "
      .. str(connector)
      .. ') '
      .. "(buffer-set-local! b 'nvim-task-id "
      .. str(app.id)
      .. ') '
      .. "(buffer-set-local! b 'agent-slug (chat-runtime-slug b)) cid)"
  )
end
local restored = app_chat()
local count_before = #ok(chats.list, gid)
local route = { task_id = app.id, expected_state = 'todo', expected_assignee = '' }
local opened = ok(chats.assign, gid, app.id, 'todo')
equal({ opened.id, opened.delivery }, { restored, 'existing' })
reject('owner changed', chats.send, gid, false, 'do not fork', route)
reject('stopped', chats.send, gid, restored, 'do not revive from task', route)
equal(ok(chats.read, gid, restored).state, 'stopped')
equal(#ok(chats.list, gid), count_before)
local follow = vim.tbl_extend('force', route, { from_chat = true })
-- Restored chats are dormant after a daemon restart. The runtime index
-- returns a placeholder even with a unique stable ID. Reads must stay passive.
local sleep_target = '(chat-buffer ' .. str(restored) .. ')'
assert(query('(buffer-sleep! ' .. sleep_target .. ')'))
assert(query('(let* ((b ' .. sleep_target .. [[) (s (agent-slug-of b)))
 (and (not (buffer-exists? b)) (not (agent-info s)) (equal? (agent-buf s) (agent-buffer s))))]]))
equal(ok(chats.read, gid, restored).state, 'stopped')
assert(not query('(buffer-exists? ' .. sleep_target .. ')'))
-- An overlapping claim must not be woken as this task.
foreign_local('agent-slug', '(agent-slug-of ' .. sleep_target .. ')')
reject('saved chat owner', chats.send, gid, restored, 'do not send to a duplicate', follow)
foreign_local('agent-slug', '#f')
assert(not query('(buffer-exists? ' .. sleep_target .. ')'))
local deliberate = ok(chats.send, gid, restored, 'Explicit follow-up', follow)
equal(deliberate.id, restored)
contains(restored, 'First reply', 1)
local alternate = app_chat()
reject('Several chats', chats.assign, gid, app.id, 'todo')
reject('Several chats', chats.send, gid, restored, 'ambiguous', follow)
local function reassign(who)
  query('(todo-update ' .. str(app.id) .. " (list 'assignee " .. str(who) .. ')) #t')
end
reassign('human')
reject('already assigned', chats.send, gid, restored, 'human owns it', follow)
reject('already assigned', chats.assign, gid, app.id, 'todo')
reassign(alternate)
reject('assignee changed', chats.send, gid, restored, 'reassigned', follow)
reject('owner changed', chats.send, gid, restored, 'old link', { task_id = app.id })
reject('owner changed', chats.send, gid, false, 'already linked', { task_id = app.id })
equal(ok(chats.assign, gid, app.id, 'todo').id, alternate)
equal(ok(chats.read, gid, alternate).state, 'stopped')
equal(query('(chat-turn-count (chat-buffer ' .. str(restored) .. '))'), 1)
equal(#ok(chats.list, gid), count_before + 1)

-- Model options + native chat-switch! / preset verification against live Compos.
local mopts = ok(chats.model_options, gid, restored)
assert(mopts.id == restored and type(mopts.connectors) == 'table' and #mopts.connectors >= 1)
assert(mopts.turn_active ~= true)
local ws_mopts = ok(chats.model_options, gid, false)
assert(type(ws_mopts.connectors) == 'table' and #ws_mopts.connectors >= 1 and ws_mopts.turn_active ~= true)
local switched = ok(chats.set_model, gid, restored, { model = 'default', effort = 'high' })
assert(switched.id == restored and switched.effort == 'high')
assert(query("(buffer-local-value 'agent-effort (chat-buffer " .. str(restored) .. '))') == 'high')
local cleared = ok(chats.set_model, gid, restored, { effort = 'default' })
assert(cleared.id == restored and cleared.effort == nil)
local chosen = ok(chats.send, gid, false, 'Explicit model draft', {
  title = 'Explicit model chat',
  model_choice = { connector = connector, model = 'default', effort = 'high' },
})
assert(chosen.id and chosen.connector == connector and chosen.effort == 'high')
reject('archived', chats.model_options, gid, 'archive:old.chat')
reject('archived', chats.set_model, gid, 'archive:old.chat', { model = 'default' })

equal(before, eval(view))
print('compos.nvim chat integration passed')
