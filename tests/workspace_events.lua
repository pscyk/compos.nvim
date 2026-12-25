-- No daemon. Drive the versioned reader through stale, invalid and late replies.
local events, rpc = require('compos.workspace_events'), require('compos.rpc')
local config = require('compos.config')
assert(not config.resolve().workspace_events)
assert(not pcall(config.resolve, { workspace_events = 'yes' }))
local requests, closed, lists, reads, actions = {}, 0, 0, 0, 0
rpc.request = function(expr, cb, opts)
  assert(opts.max_response_bytes == 2048 and #expr < 1024)
  if expr:find('(compos-nvim-unwatch-v1 ', 1, true) then
    closed = closed + 1
    return
  end
  assert(expr:find('(compos-nvim-watch-v1 ', 1, true))
  local req = { cb = cb }
  requests[#requests + 1] = req
  return function()
    req.cancelled = true
  end
end
local s = {
  group = { id = 'grp:one' },
  config = { workspace_events = true },
  online = true,
  chat = { id = 'chat:one', state = 'idle' },
  active = function(self)
    return not self.hidden
  end,
  refresh = function(_, _, after)
    lists = lists + 1
    if after then
      after()
    end
  end,
  read_chat = function()
    reads = reads + 1
  end,
}
local function ready()
  assert(
    vim.wait(1500, function()
      return #requests > 0
    end, 2),
    'Wait was not renewed'
  )
  assert(#requests == 1, 'Overlapping waits')
  return table.remove(requests, 1)
end
local epoch = 'abcdefghijklmnop'
local function frame(kind, from, cursor)
  return { version = 1, workspace = s.group.id, epoch = epoch, from = from, cursor = cursor, kind = kind }
end
local function action()
  actions = actions + 1
end

events.start(s, action)
assert(events.tick(s) and lists == 0)
ready().cb(nil, frame('snapshot', 0, 0))
assert(lists == 1 and actions == 1)
ready().cb(nil, frame('transcript', 0, 3))
local wait = ready()
assert(lists == 1 and reads == 1)
wait.cb(nil, frame('transcript', 0, 3)) -- duplicate
ready().cb(nil, frame('workspace', 0, 2)) -- stale
wait = ready()
assert(lists == 1 and reads == 1 and s.event_cursors['grp:one'].seq == 3)
wait.cb(nil, frame('transcript', 5, 6)) -- missing range
wait = ready()
assert(lists == 2 and reads == 2)
s.hidden = true
wait.cb(nil, frame('gap', 6, 80))
vim.wait(350)
assert(#requests == 0 and lists == 2)
s.hidden = false
s.writing = true
events.tick(s)
assert(#requests == 0 and lists == 2)
s.writing = false
events.tick(s)
wait = ready()
assert(lists == 3 and actions == 1)
wait.cb('Connection lost')
assert(not events.tick(s) and #requests == 0)
s.event_watch.retry = 0
events.tick(s)
epoch = 'ABCDEFGHIJKLMNOP'
ready().cb(nil, frame('gap', 80, 0))
wait = ready()
assert(lists == 4 and reads == 4 and actions == 1)
s.event_watch.audit = 0
assert(events.tick(s) and lists == 5 and #requests == 0)
events.stop(s)
assert(wait.cancelled and closed == 1)
s.group = { id = 'grp:two' }
events.start(s)
wait.cb(nil, frame('workspace', 0, 1))
assert(lists == 5 and s.event_cursors['grp:two'].seq == 0)
local invalid = frame('snapshot', 0, 0)
invalid.version = 2
ready().cb(nil, invalid)
assert(lists == 6 and not events.tick(s) and closed == 2)
events.start(s)
local foreign = frame('snapshot', 0, 0)
foreign.workspace = 'grp:one'
ready().cb(nil, foreign)
assert(lists == 7 and not events.tick(s))
events.start(s, action)
wait = ready()
events.stop(s)
wait.cb(nil, frame('snapshot', 0, 0))
assert(actions == 1 and not events.tick(s))
print('workspace event protocol passed')
