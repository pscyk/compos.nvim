-- No personal daemon or account. Load an arbitrary, independent Scheme app,
-- navigate real Neovim windows and execute buttons at byte-accurate columns.
local api, uv = vim.api, vim.uv
local rpc = require('compos.rpc')
local live = require('compos.live')
local home = assert(vim.env.COMPOS_HOME)
assert(vim.env.COMPOS_TEST_DAEMON_PID and home:match('^/tmp/compos%-nvim%-test%.[%w]+/home$'))
assert(rpc.socket() == vim.fs.dirname(home) .. '/state/sock')
local function read(expr)
  local done, err, result
  rpc.request(expr, function(e, v)
    done, err, result = true, e, v
  end)
  assert(vim.wait(15000, function()
    return done
  end, 10) and not err, err)
  return result
end
assert(uv.fs_realpath(read('(compos-home)')) == uv.fs_realpath(home))
local function desktop()
  return read(
    '(list (selected-frame) (current-buffer) (active-window) (window-list) (window-point (active-window)))'
  )
end
local function wait(label, fn)
  local ok = vim.wait(18000, function()
    local st = live.status()
    return st.ready and not st.busy and fn(st)
  end, 10)
  assert(ok, label .. ' / ' .. vim.inspect(live.status()))
end
local function keys(k)
  api.nvim_feedkeys(vim.keycode(k), 'mtx', false)
end
local function text(win)
  return table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false), '\n')
end
local function contains(w, what)
  return text(w):find(what, 1, true)
end
local function place(win, what)
  for i, line in ipairs(api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false)) do
    local col = line:find(what, 1, true)
    if col then
      api.nvim_win_set_cursor(win, { i, col - 1 })
      return
    end
  end
  error('Did not find ' .. what .. ' in ' .. text(win):sub(1, 150))
end
local function panes()
  local wins = api.nvim_tabpage_list_wins(0)
  table.sort(wins, function(a, b)
    return api.nvim_win_get_position(a)[2] < api.nvim_win_get_position(b)[2]
  end)
  return wins
end

vim.o.columns, vim.o.lines = 204, 58
vim.cmd('runtime plugin/compos.lua')
require('compos').setup({
  live = { graphics = false, preview_ms = 45, refresh_ms = 800 },
  question_notifications = false,
})
local before = desktop()
local original = api.nvim_get_current_buf()
local origin = api.nvim_get_current_tabpage()
api.nvim_buf_set_lines(original, 0, -1, false, { 'existing unsaved text' })
local tick = api.nvim_buf_get_changedtick(original)
vim.cmd('ComposDemo')
wait('demo', function()
  return #panes() == 3
end)
local tab = api.nvim_get_current_tabpage()
local frame = live.status().frame
assert(frame ~= before[1] and origin ~= tab and vim.deep_equal(before, desktop()))
local left, middle, right = unpack(panes())
local seen = {}
assert(vim.fn.winlayout()[1] == 'row')
for _, win in ipairs({ left, middle, right }) do
  local buf = api.nvim_win_get_buf(win)
  assert(not seen[buf] and vim.b[buf].compos_app.frame == frame)
  seen[buf] = true
  assert(vim.bo[buf].readonly and not vim.bo[buf].modifiable and vim.bo[buf].buftype == 'nofile')
  for _, lhs in ipairs({ 'h', 'j', 'k', 'l', 'w', 'y', 'v', 'q', '<C-w>', 'i' }) do
    assert(api.nvim_win_call(win, function()
      return vim.fn.maparg(lhs, 'n')
    end) == '', lhs)
  end
end
assert(contains(left, 'OPS-41') and contains(middle, 'Checkout timeout') and contains(right, '107'))
assert(vim.deep_equal(before, desktop()))
-- Compos normally expires an RPC-created frame when the creating worker
-- disconnects. Only our tagged frame is kept through this notification.
assert(
  read(
    '(begin (frame-client-lost! '
      .. rpc.str(frame)
      .. ') (and (member '
      .. rpc.str(frame)
      .. ' (frame-list)) #t))'
  )
)
assert(read([[(let* ((old (selected-frame)) (other (make-frame!)))
  (select-frame! old) (frame-client-lost! other) (not (member other (frame-list))))]]))
assert(vim.deep_equal(before, desktop()))

keys('<C-w>l')
assert(api.nvim_get_current_win() == middle)
place(middle, 'Checkout timeout')
keys('yiw')
assert(vim.fn.getreg('"') == 'Checkout')
keys('Vjy')
assert(vim.fn.getreg('"'):find('Checkout timeout', 1, true))
assert(api.nvim_get_current_win() == middle)
keys('<C-w>h')
assert(api.nvim_get_current_win() == left)
-- Another frame has selected the next item in the shared Compos buffer.
-- Our view is still on OPS-41 and needs its own preview for OPS-42.
assert(read([[(begin
  (buffer-set-local! "*operations-preview*" 'list-selection-key "OPS-42")
  (buffer-set-local! "*operations-preview*" 'list-preview-key "OPS-42")
  #t)]]))
keys(']r')
wait('select second record', function()
  return contains(middle, 'Stale prices') and contains(right, '81') and contains(right, '33')
end)
assert(api.nvim_get_current_win() == left)
assert(vim.deep_equal(panes(), { left, middle, right }))
local width = api.nvim_win_get_width(left) - 7
api.nvim_win_set_width(left, width)
keys('<C-w>l')
place(middle, 'Open runbook')
keys('<CR>')
wait('second button', function()
  return contains(middle, 'shard cursor')
end)
assert(contains(middle, 'Resolve') and not contains(middle, 'Reopen'))
assert(api.nvim_win_get_width(left) == width)
place(middle, 'Resolve')
keys('<CR>')
wait('first button', function()
  return contains(middle, 'Reopen') and contains(left, 'resolved')
end)
assert(vim.deep_equal(before, desktop()))
api.nvim_set_current_win(right)
vim.cmd('quit')
assert(not api.nvim_win_is_valid(right) and #panes() == 2)
vim.wait(1050, function()
  return false
end, 20)
assert(#panes() == 2, 'a poll reopened a hidden pane')
vim.cmd('ComposRefresh')
wait('restore hidden', function()
  return #panes() == 3
end)
vim.cmd('tabprevious')
assert(api.nvim_get_current_buf() == original)
vim.wait(980, function()
  return false
end, 20)
assert(api.nvim_get_current_buf() == original and api.nvim_buf_get_changedtick(original) == tick)
vim.cmd('ComposApp')
wait('return', function()
  return api.nvim_get_current_tabpage() == tab
end)
assert(live.status().frame == frame)
vim.cmd('ComposApps')
wait('registry', function()
  for _, win in ipairs(panes()) do
    if contains(win, 'operations-preview') then
      return true
    end
  end
end)
vim.cmd('ComposApp component-gallery')
wait('gallery', function()
  for _, win in ipairs(panes()) do
    if contains(win, 'ui/badge') and contains(win, 'ui/table') then
      return true
    end
  end
end)
vim.cmd('ComposLiveClose')
assert(api.nvim_get_current_tabpage() == origin and api.nvim_get_current_buf() == original)
assert(api.nvim_buf_get_changedtick(original) == tick)
local function released(id)
  assert(
    vim.wait(5000, function()
      return read('(and (not (member ' .. rpc.str(id) .. ' (frame-list))) (null? *nvim-app-clients-v1*))')
    end, 60),
    'Private frame did not finish closing'
  )
  assert(vim.deep_equal(before, desktop()))
end
released(frame)
-- The bridge must also work with an app it did not ship. Use Compos's
-- own file prompt to load a separate command and an asymmetric split tree.
local extra = home .. '/independent example.scm'
assert(vim.fn.writefile(
  vim.split(
    [[
(define-command "test-independent-layout" "A third-party layout"
  (lambda ()
    (let ((a "*Native summary*") (b "*Native input*") (c "*Native counter*")
          (x (window-id-new!)) (y (window-id-new!)) (z (window-id-new!)))
      (buffer-set-text! a "Summary" #t)
      (buffer-set-text! b "Draft text" #f)
      (buffer-set-text! c "Counter" #t)
      (window-arrange!
        (list 'h '(0.42 0.58)
          (list (list x a) (list 'v '(0.58 0.42) (list (list y b) (list z c))))))
      (select-window! y))))
]],
    '\n'
  ),
  extra
) == 0)
local input, select = vim.ui.input, vim.ui.select
local answered = 0
vim.ui.input = function(opts, respond)
  assert(opts.prompt:lower():find('load', 1, true))
  answered = answered + 1
  respond(extra)
end
vim.ui.select = function(items, _, choose)
  for _, i in ipairs(items) do
    if i.custom then
      return choose(i)
    end
  end
  choose(nil)
end
vim.cmd('ComposApp load-file')
wait('load-file', function()
  return answered == 1
end)
vim.ui.input, vim.ui.select = input, select
assert(read('(and (command-fn "test-independent-layout") #t)'))
vim.cmd('ComposApp test-independent-layout')
wait('external command', function()
  return #panes() == 3 and vim.bo.buftype == 'acwrite' and vim.b.compos_app.name == '*Native input*'
end)
local tree = vim.fn.winlayout()
assert(tree[1] == 'row' and tree[2][2][1] == 'col', vim.inspect(tree))
keys('gg0ciwRevised<Esc>')
vim.cmd('write')
assert(read('(buffer-text "*Native input*")') == 'Revised text')
keys('<C-w>j')
assert(contains(api.nvim_get_current_win(), 'Counter'))
local external = live.status().frame
vim.cmd('ComposLiveClose')
released(external)
assert(api.nvim_get_current_buf() == original and api.nvim_buf_get_changedtick(original) == tick)
print('Native Compos splits, Vim motion, yank, action dispatch, frame scope, resize and teardown passed')
