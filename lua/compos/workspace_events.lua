-- Each range invalidates native reads. The stream never carries commands,
-- task contents or agent output. Only an initial open may have an action.
local rpc = require('compos.rpc')
local M = {}
local frame_limit = 2048
local probe = "(and (boundp 'compos-nvim-watch-v1) (boundp 'compos-nvim-unwatch-v1) "

function M.stop(s)
  local w = s.event_watch
  if not w then
    return
  end
  s.event_watch = nil
  if w.timer and not w.timer:is_closing() then
    w.timer:stop()
    w.timer:close()
  end
  if w.cancel then
    w.cancel()
  end
  -- A lost close is harmless. The daemon expires unrenewed readers.
  rpc.request(
    probe .. '(compos-nvim-unwatch-v1 ' .. rpc.str(w.key) .. '))',
    function() end,
    { timeout_ms = 1500, max_response_bytes = frame_limit }
  )
end

local function integer(n)
  return type(n) == 'number' and n >= 0 and n < 2 ^ 53 and n == math.floor(n)
end

local function accept(w, frame)
  if
    type(frame) ~= 'table'
    or frame.version ~= 1
    or frame.workspace ~= w.group
    or type(frame.epoch) ~= 'string'
    or not frame.epoch:match('^[%w/+]+$')
    or #frame.epoch ~= 16
    or not integer(frame.cursor)
    or not integer(frame.from)
  then
    return
  end
  local kind, cursor = frame.kind, w.position
  if kind == 'gap' or kind == 'snapshot' then
    kind = 'workspace'
  elseif kind == 'workspace' or kind == 'transcript' or kind == 'heartbeat' then
    if frame.epoch == cursor.epoch and frame.cursor <= cursor.seq and frame.from <= frame.cursor then
      return 'heartbeat'
    end
    if
      frame.epoch ~= cursor.epoch
      or frame.from ~= cursor.seq
      or frame.cursor - frame.from > 64
      or (kind == 'heartbeat' and frame.cursor ~= cursor.seq)
    then
      kind = 'workspace'
    end
  else
    return
  end
  cursor.epoch, cursor.seq = frame.epoch, frame.cursor
  return kind
end

local pump

local function soon(s, w)
  -- Wake quickly after an idle period, but coalesce a streaming burst on
  -- the daemon rather than scanning the selected chat for every token.
  local delay = w.pending and math.max(60, (w.next_read or 0) - vim.uv.now()) or 60
  w.timer = vim.defer_fn(function()
    w.timer = nil
    if s.event_watch == w then
      pump(s, w)
    end
  end, delay)
end

local function listen(s, w, initial)
  local pos = w.position
  local expr = probe
    .. ('(compos-nvim-watch-v1 %s %s %s %s))'):format(
      rpc.str(w.key),
      rpc.str(w.group),
      pos.epoch and rpc.str(pos.epoch) or '#f',
      rpc.num(pos.seq)
    )
  w.cancel = rpc.request(expr, function(err, frame)
    if s.event_watch ~= w then
      return
    end
    w.cancel = nil
    if err and not initial then
      -- Normal reads stay available while the next tick retries only the
      -- subscription, with the same group, epoch and consumed sequence.
      w.active, w.retry = false, vim.uv.now() + 2000
      return
    end
    local kind = accept(w, frame)
    if not kind then
      if frame == false then
        s.event_watch = nil
      else
        M.stop(s)
      end
      s.next_sync = 0
      if initial then
        initial()
      end
      return
    end
    w.active, w.retry = true, nil
    if initial then
      initial()
    elseif kind ~= 'heartbeat' then
      w.pending = w.pending == 'workspace' and 'workspace' or kind
    end
    if s.event_watch == w then
      soon(s, w)
    end
  end, { timeout_ms = initial and 2000 or 20000, max_response_bytes = frame_limit })
end

pump = function(s, w)
  if w.timer or not s:active() or s.resolving or s.writing or s.next_action or s.reconnect then
    return
  end
  if w.pending then
    if s.refreshing or s.reading then
      return soon(s, w)
    end
    local full = w.pending == 'workspace'
    w.pending = nil
    w.next_read = vim.uv.now() + 300
    if full then
      w.audit = vim.uv.now() + 60000
      w.needs_snapshot = true
      s:refresh(false, function()
        w.needs_snapshot = nil
      end)
    end
    if s.chat and s.chat.state ~= 'archived' then
      s:read_chat()
    end
  end
  if not w.cancel and vim.uv.now() >= (w.retry or 0) then
    listen(s, w)
  end
end

function M.start(s, after)
  local function snapshot()
    s:refresh(true, after)
  end
  if not s.config.workspace_events or #s.group.id > 256 then
    return snapshot()
  end
  local gid = s.group.id
  s.event_cursors = s.event_cursors or {}
  s.event_cursors[gid] = s.event_cursors[gid] or { seq = 0 }
  local w = {
    group = gid,
    key = vim.fn.sha256(vim.fn.tempname()),
    position = s.event_cursors[gid],
    audit = vim.uv.now() + 60000,
  }
  s.event_watch = w
  -- Establish a cursor before either list read. Changes racing the snapshot
  -- are then observable on the next wait.
  listen(s, w, snapshot)
end

function M.tick(s)
  local w = s.event_watch
  if not w then
    return false
  end
  -- Recover an interrupted snapshot (for example, a concurrent write)
  -- and reconcile direct archive edits even if no hook ever fires.
  if vim.uv.now() >= w.audit or (w.needs_snapshot and s.online and not s.refreshing) then
    w.pending = 'workspace'
  end
  pump(s, w)
  return w.active == nil or (w.active and s.online and not (s.chat and s.chat.read_error))
end

return M
