-- One in-flight call per inline turn. Polling is read-only. Never repeat a
-- send or cancel after a timeout, even if an older result is still visible.
local rpc = require('compos.inline_rpc')
local M = {}

local function unschedule(job)
  local timer = job.timer
  if timer and not timer:is_closing() then
    timer:stop()
    timer:close()
  end
  job.timer = nil
end

function M.detach(job)
  unschedule(job)
  job.detached = true
end

function M.running(job)
  return job.busy
    or job.state == 'working'
    or job.state == 'starting'
    or job.state == 'stopping'
    or job.state == 'blocked'
end

local read
local function receive(job, err, handle)
  if job.detached then
    return
  end
  job.busy = false
  if err then
    job.state, job.error, job.stop_requested = 'failed', err, nil
    job.read_error = job.handle ~= nil
    return job.update(job)
  end
  local prior = job.handle
  local changed = not prior or job.state ~= handle.state or job.error ~= handle.error
  for _, field in ipairs({ 'text', 'truncated', 'model', 'connector', 'effort', 'turn', 'kind', 'message' }) do
    if not prior or prior[field] ~= handle[field] then
      changed = true
    end
  end
  job.handle, job.state, job.error, job.read_error = handle, handle.state, handle.error, nil
  if handle.text ~= '' or handle.state == 'complete' then
    job.text = handle.text
  end
  if job.stop_requested then
    job.stop_requested = nil
    if M.running(job) then
      return M.stop(job)
    end
  end
  if changed then
    job.update(job)
  end
  if not job.detached and M.running(job) then
    local ms = job.opts.poll_ms
    if job.state == 'blocked' then
      ms = math.max(ms, 2000)
    end
    job.timer = vim.defer_fn(function()
      job.timer = nil
      if not job.detached then
        read(job)
      end
    end, ms)
  end
end

read = function(job)
  job.busy = true
  rpc.poll(job.handle, function(err, handle)
    receive(job, err, handle)
  end)
end

function M.refresh(job)
  if not job.read_error or not job.handle or job.busy then
    return
  end
  read(job)
end

function M.stop(job)
  unschedule(job)
  if job.busy then
    job.stop_requested = true
    job.state = 'stopping'
    job.update(job)
    return
  end
  if not job.handle or not M.running(job) then
    return
  end
  job.busy, job.state = true, 'stopping'
  job.update(job)
  rpc.cancel(job.handle, function(err, handle)
    receive(job, err, handle)
  end)
end

function M.start(job, prompt, previous)
  job.state, job.busy = 'starting', true
  job.update(job)
  rpc.start(job.dest.gid, prompt, previous, function(err, handle)
    receive(job, err, handle)
  end, { root = job.dest.root, source = job.dest.source })
end

return M
