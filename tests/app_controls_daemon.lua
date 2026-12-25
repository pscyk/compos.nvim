-- Exercise real Compos commands and three Neovim entry points: Enter on a
-- control, the action picker, and the explicit app-key / prompt path.
local api, uv = vim.api, vim.uv
local rpc = require('compos.rpc')
local live = require('compos.live')
local home = assert(vim.env.COMPOS_HOME)
assert(vim.env.COMPOS_TEST_DAEMON_PID and home:match('^/tmp/compos%-nvim%-test%.[%w]+/home$'))
assert(rpc.socket() == vim.fs.dirname(home) .. '/state/sock')

local function read(code)
  local done, err, data
  rpc.request(code, function(e, d)
    done, err, data = true, e, d
  end)
  assert(
    vim.wait(20000, function()
      return done
    end, 10),
    'Compos RPC timeout'
  )
  assert(not err, err)
  return data
end
assert(uv.fs_realpath(read('(compos-home)')) == uv.fs_realpath(home))

-- M-x packages normally contacts remote sources even on first open. Only
-- its network entry point is stubbed, and only in the disposable daemon.
assert(read([[(begin
  (require 'packages)
  (define nvim-test-original-fetch packages--fetch!)
  (define nvim-test-offline-count 0)
  (set! packages--fetch! (lambda args (set! nvim-test-offline-count (+ nvim-test-offline-count 1)) #t))
  (not (eq? packages--fetch! nvim-test-original-fetch)))]]))

local function pane(name)
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local buf = api.nvim_win_get_buf(win)
    local rec = vim.b[buf].compos_app
    if rec and rec.name == name then
      return win, buf
    end
  end
end
local function lines(win)
  return api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false)
end
local function has(win, label)
  return table.concat(lines(win), '\n'):find(label, 1, true)
end
local function keys(value)
  api.nvim_feedkeys(vim.keycode(value), 'mtx', false)
end
local function locate(win, pattern)
  api.nvim_set_current_win(win)
  for n, line in ipairs(lines(win)) do
    local at = line:find(pattern)
    if at then
      api.nvim_win_set_cursor(win, { n, at - 1 })
      api.nvim_exec_autocmds('CursorMoved', { buffer = api.nvim_win_get_buf(win) })
      return
    end
  end
  error('Missing ' .. pattern .. ' in ' .. table.concat(lines(win), ' '):sub(1, 280))
end

local notifications = {}
local function expect(label, condition)
  local ok = vim.wait(25000, function()
    local status = live.status()
    assert(not status.error, status.error)
    if status.ready and not status.busy and condition() then
      return true
    end
    assert(status.active, vim.inspect(notifications))
  end, 15)
  assert(
    ok,
    'No '
      .. label
      .. ' '
      .. vim.inspect(live.status())
      .. ' '
      .. vim.inspect(notifications)
      .. ' '
      .. vim.inspect(vim.tbl_map(function(w)
        return vim.b[api.nvim_win_get_buf(w)].compos_app or {}
      end, api.nvim_tabpage_list_wins(0)))
      .. table.concat(lines(0), ' '):sub(1, 180)
  )
end

local original = { input = vim.ui.input, select = vim.ui.select, notify = vim.notify }
local query, chosen, submitted
vim.notify = function(msg)
  notifications[#notifications + 1] = tostring(msg)
end
vim.ui.input = function(opts, cb)
  assert(query and opts.prompt:lower():find('filter', 1, true), vim.inspect(opts))
  submitted, query = query, nil
  cb(submitted)
end
vim.ui.select = function(items, opts, cb)
  for i, item in ipairs(items) do
    if query and item.custom then
      return cb(item, i)
    end
    if
      not query
      and item.action
      and item.action.key == 'g'
      and opts.format_item(item):find('packages-refresh', 1, true)
    then
      cb(item, i)
      -- Act only after the picker's own scheduled dispatch had a turn.
      vim.schedule(function()
        chosen = true
      end)
      return
    end
  end
  error('Unexpected picker ' .. opts.prompt .. ' ' .. vim.inspect(items):sub(1, 450))
end

vim.o.columns, vim.o.lines = 208, 49
vim.cmd('runtime plugin/compos.lua')
require('compos').setup({ timeout_ms = 32000, live = { graphics = false, preview_ms = 40, refresh_ms = 710 } })
local guard = [[(let ((g (group-here)))
  (list (current-buffer) (active-window) (window-list) (package-installed) (package-lock)
        (and g (group-layout g))))]]
local before = read(guard)
local function exercise()
  local prior = read([[(and (buffer-known? "*packages*") (list-current "*packages*")
    (plist-get (list-current "*packages*") 'name))]])
  vim.cmd('ComposPackages')
  expect('package list and preview', function()
    return pane('*packages*') and pane('*packages:' .. (prior or 'agent') .. '*')
  end)
  local frame, packages = live.status().frame, pane('*packages*')
  local names = vim.tbl_map(function(w)
    return (vim.b[api.nvim_win_get_buf(w)].compos_app or {}).name or 'unmanaged'
  end, api.nvim_tabpage_list_wins(0))
  assert(#names == 2, 'A saved workspace pane leaked into Packages ' .. vim.inspect(names))
  assert(packages == api.nvim_get_current_win() and has(packages, 'agent-connectors'))
  if prior and prior ~= 'agent' then
    locate(packages, '^%s*agent%s')
    expect('first package preview', function()
      return pane('*packages:agent*')
    end)
  end
  local status = vim.wo[packages].statusline
  assert(status:find('g.  actions', 1, true) and not status:find('App keys', 1, true), status)
  assert(status:find('[t ]t tabs', 1, true), status)
  assert(read('nvim-test-offline-count') == 1)
  keys(']r')
  expect('next package selected', function()
    return pane('*packages:agent-connectors*')
  end)
  assert(api.nvim_get_current_win() == packages, 'Preview took focus')
  keys('[r')
  expect('previous package selected', function()
    return pane('*packages:agent*')
  end)
  print('Package record movement and previews passed')

  -- Select the core tab, which shares a line with three other controls.
  locate(packages, 'core %d+')
  local marks = vim.tbl_filter(function(m)
    return m.group == 'ComposAppFocus'
  end, vim.fn.getmatches(packages))
  assert(#marks == 1)
  local pos = marks[1].pos1
  local span = api.nvim_get_current_line():sub(pos[2], pos[2] + pos[3] - 1)
  assert(span:match('core %d+') and not span:find('stdlib', 1, true), span)
  keys('<CR>')
  expect('core packages', function()
    return has(packages, 'editor') and not has(packages, 'agent-connectors')
  end)
  keys('[t')
  expect('stdlib tab', function()
    return has(packages, 'agent-connectors')
  end)
  print('Column-specific tab click and previous app tab passed')

  keys('g.')
  expect('mode action picker', function()
    return chosen
  end)
  assert(read('nvim-test-offline-count') == 2, 'The action did not reach the package mode')
  query = 'agent-listen'
  vim.cmd('ComposKey /')
  expect('filtered packages', function()
    return submitted and has(packages, 'agent-listen') and not has(packages, 'agent-connectors')
  end)
  assert(read([[(list-query "*packages*")]]) == 'agent-listen')
  print('Native action picker and filtered package rows passed')

  vim.cmd('ComposApps')
  expect('app registry', function()
    return pane('*app-registry*')
  end)
  local apps = pane('*app-registry*')
  locate(apps, '^%s*app%-registry%s')
  expect('registry detail', function()
    return pane('*app-registry:app-registry*')
  end)
  assert(live.status().frame == frame and api.nvim_get_current_win() == apps)
  local detail = pane('*app-registry:app-registry*')
  locate(detail, 'Refresh')
  keys('<CR>')
  expect('detail refresh', function()
    return pane('*app-registry:app-registry*')
  end)
  assert(read('nvim-test-offline-count') == 2)
  -- A real list command on a single pane can replace itself with a detail.
  -- Its returned owner and native detail relation identify what to restore.
  assert(read([[(begin
    (define-command "test-native-plain-start" "Open a list once"
      (lambda ()
        (unless (and (equal? (map cadr (window-list)) (list panes-empty-buffer))
                     (null? (window-prev-buffers (active-window))))
          (error "A new frame inherited unrelated work" (map cadr (window-list))))
        (run-command "packages")))
    #t)]]))
  local single = read([[(let* ((token "test-native-single") (f (nvim-app-new! token)))
    (unwind-protect
      (lambda ()
        (nvim-app-call-v1 f token 'open '() (list 'command "test-native-plain-start" 'layout 'keep))
        ;; Close before the preview fires and before a client could send
        ;; back the delay. A late preview must never open on the desktop.
        (with-selected-frame f (lambda ()
          (list-preview! (current-buffer))
          (list (current-buffer) (map cadr (window-list)) f))))
      (lambda () (nvim-app-call-v1 f token 'close '() '()))))]])
  assert(single[1] == '*packages*' and #single[2] == 2, vim.inspect(single))
  assert(vim.tbl_contains(single[2], '*packages:agent-listen*'), vim.inspect(single))
  assert(read('nvim-test-offline-count') == 3, 'The app command was repeated')
  assert(
    vim.wait(5000, function()
      return not vim.tbl_contains(read('(frame-list)'), single[3])
    end, 40),
    'Frame did not retire after its preview'
  )
  local after = read(guard)
  for index, field in ipairs({ 'buffer', 'window', 'layout', 'installed packages', 'lock', 'saved layout' }) do
    assert(vim.deep_equal(before[index], after[index]), 'Packages changed the original ' .. field)
  end
end
local ok, err = xpcall(exercise, debug.traceback)
vim.ui.input, vim.ui.select, vim.notify = original.input, original.select, original.notify
local last = live.status().frame
live.close()
read('(begin (set! packages--fetch! nvim-test-original-fetch) #t)')
assert(ok, err)
assert(
  vim.wait(5000, function()
    return not vim.tbl_contains(read('(frame-list)'), last) and read('(null? *nvim-app-clients-v1*)')
  end, 50),
  'App registry left a private frame behind'
)
assert(vim.deep_equal(before, read(guard)), 'App changed the desktop on close')
print('Native Packages and App Registry controls passed offline')
