-- Run with scripts/test-daemon.sh tests/workspace_events_daemon.lua.
local fixture = dofile('tests/workspace_events_fixture.lua')
local rpc, tasks, compos = require('compos.rpc'), require('compos.tasks'), require('compos')
local call, eval, group = fixture.call, fixture.eval, fixture.group
local function eventually(predicate)
  assert(vim.wait(5000, predicate, 5), vim.inspect(compos.status()))
end

-- A daemon without the opt-in package keeps the v0.9.46 read path.
local s = fixture.open(true, 'Open')
assert(not s.event_watch and not compos.status().workspace_events)
local task = call(tasks.create_task, group.id, { title = 'First task' })
s.next_sync = 0
s:tick()
eventually(function()
  return s.task and s.task.id == task.id
end)
compos.close()
local other = call(tasks.create, 'Other events', vim.env.HOME)
local slug = 'nvim-workspace-event-fixture'
assert(eval(([[
  (let ((b (agent-buffer %s)))
    (buffer-create b)
    (chat-set-group! b %s)
    (equal? (buffer-group b) %s))
]]):format(rpc.str(slug), rpc.str(group.id), rpc.str(group.id))))

fixture.load()
fixture.load()
local function readers()
  return eval("(list (length *nvim-readers*) (and (advice-enabled? 'todo--changed! 'nvim-events) #t))")
end
assert(vim.deep_equal(readers(), { 0, false }))
local function watch(key, frame, gid)
  return ('(compos-nvim-watch-v1 %s %s %s %d)'):format(
    rpc.str(key),
    rpc.str(gid or group.id),
    frame and rpc.str(frame.epoch) or '#f',
    frame and frame.cursor or 0
  )
end
local function close(key)
  assert(eval('(compos-nvim-unwatch-v1 ' .. rpc.str(key) .. ')'))
end
local a, b = eval(watch('a')), eval(watch('b'))
local c = eval(watch('c', nil, other.id))
assert(a.version == 1 and a.kind == 'snapshot' and a.workspace == group.id and a.cursor == 0)
assert(a.epoch ~= b.epoch and b.epoch ~= c.epoch and vim.deep_equal(readers(), { 3, true }))
local replies = {}
local function wait_for_change(key, frame, gid)
  rpc.request(watch(key, frame, gid), function(err, result)
    assert(not err, err)
    assert(not replies[key])
    replies[key] = result
  end, { timeout_ms = 20000 })
end
wait_for_change('a', a)
wait_for_change('b', b)
wait_for_change('c', c, other.id)
-- Exercise the native post-batch hook without a model, connector, or prompt.
assert(
  eval(
    "(begin (run-hook-with-args 'agent-events-hook "
      .. rpc.str(slug)
      .. ' \'((type chunk text "private"))) #t)'
  )
)
eventually(function()
  return replies.a and replies.b
end)
assert(not replies.c and replies.a.kind == 'transcript' and replies.b.kind == 'transcript')
assert(not vim.json.encode(replies.a):find('private', 1, true))
assert(vim.deep_equal(replies.b, eval(watch('b', b))), 'lost reply did not resume')
close('a')
b = replies.b
replies.b = nil
wait_for_change('b', b)
call(tasks.update, group.id, task.id, { title = 'Task changed' })
eventually(function()
  return replies.b and replies.c
end)
assert(replies.b.kind == 'workspace' and replies.b.from == b.cursor and replies.b.cursor == b.cursor + 1)
assert(replies.c.kind == 'workspace' and replies.c.workspace == other.id)
close('c')
b = replies.b
assert(eval('(let loop ((n 65)) (if (= n 0) #t (begin (todo--changed!) (loop (- n 1)))))'))
local gap = eval(watch('b', b))
assert(gap.kind == 'gap' and gap.cursor == b.cursor + 65 and gap.from == b.cursor)
close('b')
assert(vim.deep_equal(readers(), { 0, false }))
-- A lost server lease or a restarted daemon makes old cursors invalid.
local fresh = eval(watch('b', gap))
assert(fresh.kind == 'gap' and fresh.epoch ~= gap.epoch and fresh.cursor == 0)
close('b')
-- Deliver a native change just before a real deadline and delay renewal
-- until after that original deadline. Use the shipping interval on demand.
assert(eval('nvim--deadline-ms') == 15000)
local window = vim.env.COMPOS_TEST_REAL_HEARTBEAT == '1' and 15000 or 1200
assert(eval('(begin (set! nvim--deadline-ms ' .. rpc.num(window) .. ') #t)'))
local first = eval(watch('late'))
wait_for_change('late', first)
eventually(function()
  return eval([[(and (plist-get (alist-get *nvim-readers* "late") 'token) #t)]])
end)
vim.wait(window - 250)
assert(eval('(begin (todo--changed!) #t)'))
eventually(function()
  return replies.late
end)
local late = replies.late
assert(late.kind == 'workspace' and late.cursor == first.cursor + 1)
vim.wait(450)
replies.late = nil
wait_for_change('late', late)
assert(vim.wait(window + 3000, function()
  return replies.late
end, 10))
assert(replies.late.kind == 'heartbeat' and replies.late.epoch == first.epoch)
-- Repeated changes without a new wait must still allow a dead reader to expire.
for _ = 1, 3 do
  vim.wait(math.ceil(window * 0.4))
  assert(eval('(begin (todo--changed!) #t)'))
end
eventually(function()
  return vim.deep_equal(readers(), { 0, false })
end)
assert(eval('(begin (set! nvim--deadline-ms 15000) #t)'))
local oversized
rpc.request(rpc.str(string.rep('x', 3100)), function(err)
  oversized = err
end, { max_response_bytes = 2048 })
eventually(function()
  return oversized
end)
assert(oversized:find('exceeded', 1, true))

-- A real dashboard reconnect must subscribe and read only. A dropped read
-- must not re-run the action supplied to connect or a write with a lost ACK.
s = fixture.open(true, 'Open')
local actions, sends, done = 0, 0, 0
s:connect(group.id, 'Open', function()
  actions = actions + 1
end)
eventually(function()
  return actions == 1 and s.event_watch and s.event_watch.cancel
end)
local w = s.event_watch
w.cancel()
eventually(function()
  return w.retry
end)
s:write(function(cb)
  sends = sends + 1
  tasks.create_task(group.id, { title = 'Write once' }, function(err)
    assert(not err, err)
    cb('Simulated lost acknowledgement')
  end)
end, function()
  done = done + 1
end)
eventually(function()
  return not s.writing
end)
w.retry = 0
s:tick()
eventually(function()
  return w.active and w.position.seq >= 1 and #s.tasks == 2 and not s.refreshing
end)
assert(actions == 1 and sends == 1 and done == 0 and #call(tasks.list_tasks, group.id) == 2)
call(tasks.update, group.id, task.id, { title = 'Visible from events' })
eventually(function()
  return s.task and s.task.title == 'Visible from events'
end)
assert(actions == 1 and sends == 1 and done == 0)
-- Local file discovery still runs on the normal tick, independently of
-- workspace list RPCs. This is also how TabEnter checks files immediately.
eventually(function()
  return w.cancel and not s.refreshing and not w.timer
end)
s:change_tab('Files')
local serial = s.serial
local path = group.dir .. '/external-edit.md'
assert(vim.fn.writefile({ 'outside Compos' }, path) == 0)
s.next_sync = 0
s:tick()
assert(s.serial == serial and vim.iter(s.files):any(function(row)
  return row.path == path
end))
-- A concurrent write invalidates an initial list read by serial number.
-- Its failure sends no event. The next tick must still finish the switch.
local list_tasks, withheld = tasks.list_tasks
tasks.list_tasks = function(_, cb)
  withheld = cb
end
s:switch(other, 'Open', function()
  actions = actions + 1
end)
eventually(function()
  return withheld and s.refreshing
end)
tasks.list_tasks = list_tasks
s:write(function(cb)
  cb('Interrupted initial snapshot')
end, function()
  error('Unexpected write completion')
end)
withheld(nil, { task })
s:tick()
eventually(function()
  return s.event_watch and s.event_watch.active and not s.refreshing and not s.busy
end)
assert(actions == 1 and not s.event_watch.needs_snapshot)
assert(s.event_cursors[group.id] ~= s.event_cursors[other.id] and #s.tasks == 0)
compos.close()
eventually(function()
  return vim.deep_equal(readers(), { 0, false })
end)
assert(eval('(begin (buffer-kill! (agent-buffer ' .. rpc.str(slug) .. ')) #t)'))
assert(eval('(length (agent-list))') == 0)
print('workspace events daemon passed')
