-- Run using scripts/test-daemon.sh scripts/benchmark-events.lua
local fixture = dofile('tests/workspace_events_fixture.lua')
local rpc, tasks, chats = require('compos.rpc'), require('compos.tasks'), require('compos.chats')
local call, eval, group = fixture.call, fixture.eval, fixture.group
print('Compos ' .. call(rpc.initialize).version .. ' / Neovim ' .. tostring(vim.version()))
local task =
  call(tasks.create_task, group.id, { title = 'Initial', notes = string.rep('Benchmark note. ', 10) })
-- Replicate a native record using the daemon's own serializer. Archive
-- fixtures have real headers and the same on-disk layout as closed chats.
assert(eval(([[
  (let* ((g %s) (file (todo--group-file g)) (t (todo-get %s))
         (dir (string-append (group-home-dir g) "/chats")))
    (make-directory! dir)
    (let loop ((i 1) (out (list (todo--render t))))
      (if (= i 200)
          (write-file! file (string-append "# todos\n\n" (string-join (reverse out) "\n\n") "\n"))
          (let ((name (string-append "benchmark-" (number->string i))))
            (loop (+ 1 i) (cons (todo--render (plist-put (plist-put t 'id name) 'title name)) out)))))
    (let loop ((i 1))
      (when (<= i 120)
        (write-file! (string-append dir "/" (number->string i) ".chat")
            "#+chat: (title \"Archive\")\n### You\nA\n### Assistant\nB\n#+chat-record: []\n")
        (loop (+ 1 i))))
    (chat-stable-id! (group-chat-make! g))
    #t)
]]):format(rpc.str(group.id), rpc.str(task.id))))
assert(#call(tasks.list_tasks, group.id) == 200)
assert(#call(chats.list, group.id) == 61)
assert(eval('(length (agent-list))') == 0)
fixture.load()

local metrics
local function instrument(module, method)
  local original = module[method]
  module[method] = function(...)
    if metrics then
      metrics[method] = (metrics[method] or 0) + 1
    end
    return original(...)
  end
end
instrument(rpc, 'request')
instrument(tasks, 'list_tasks')
instrument(chats, 'list')
instrument(chats, 'read')
local function now()
  return vim.uv.hrtime() / 1e6
end
-- Darwin reports minutes and fractional seconds. Linux may include days.
local function cpu_seconds(value)
  local days, clock = vim.trim(value):match('^(%d+)%-([%d:.]+)$')
  clock = clock or vim.trim(value)
  local hours, minutes, seconds = clock:match('^(%d+):(%d+):(%d+%.?%d*)$')
  if not hours then
    minutes, seconds = clock:match('^(%d+):(%d+%.?%d*)$')
  end
  assert(seconds, 'Unexpected ps CPU time ' .. value)
  return (tonumber(days) or 0) * 86400
    + (tonumber(hours) or 0) * 3600
    + tonumber(minutes) * 60
    + tonumber(seconds)
end
assert(cpu_seconds(' 0:06.71\n') == 6.71)
assert(cpu_seconds('10:06.71') == 606.71)
assert(cpu_seconds('01:02:03') == 3723)
assert(cpu_seconds('2-01:02:03') == 176523)
local function daemon_cpu()
  local pid = assert(vim.env.COMPOS_TEST_DAEMON_PID)
  local value = vim.system({ 'ps', '-o', 'time=', '-p', pid }, { text = true }):wait().stdout
  return cpu_seconds(value)
end
for _, enabled in ipairs({ false, true }) do
  local label = enabled and 'events' or 'polling'
  local s = fixture.open(enabled, 'Agents')
  assert(require('compos').status().workspace_events == enabled)
  assert(s.chat and s.chat.state ~= 'archived' and not s.chat.read_error and #s.chats == 61)
  vim.wait(1200)
  local beam_start, nvim_start, start = daemon_cpu(), os.clock(), now()
  metrics = {}
  vim.wait(65000)
  local idle = metrics
  metrics = nil
  local elapsed = now() - start
  print(
    ('%s %.1fs idle, daemon CPU %.2fs, nvim CPU %.3fs, reads %s'):format(
      label,
      elapsed / 1000,
      daemon_cpu() - beam_start,
      os.clock() - nvim_start,
      vim.inspect(idle)
    )
  )
  assert(not s.error and (enabled and idle.request < 15 or not enabled and idle.request > 65))
  s:change_tab('Open', { kind = 'task', id = task.id })
  assert(s.task and s.task.id == task.id)
  local function visible(title)
    local lines = vim.api.nvim_buf_get_lines(s.buffers.board, 0, -1, false)
    return not s.refreshing and table.concat(lines, '\n'):find(title, 1, true) ~= nil
  end
  if not enabled then
    local prev = s.serial
    assert(vim.wait(7000, function()
      return s.serial > prev and not s.refreshing
    end, 5))
  end
  local samples = {}
  for i, offset in ipairs({ 300, 1300, 2300, 3300, 4300 }) do
    vim.wait(offset)
    local title = label .. ' update ' .. tostring(i)
    local before = now()
    call(tasks.update, group.id, task.id, { title = title })
    assert(
      vim.wait(7000, function()
        return visible(title)
      end, 2),
      vim.inspect(require('compos').status())
    )
    samples[i] = math.floor(now() - before + 0.5)
  end
  print(label .. ' request to board ms ' .. table.concat(samples, ', '))
  assert(require('compos').status().workspace_events == enabled)
  require('compos').close()
  vim.wait(100)
  assert(eval('(length *nvim-readers*)') == 0)
end
assert(eval('(length (agent-list))') == 0)
