-- Offline native lifecycle and out-of-order completion. Exercise real
-- editor splits while holding individual daemon replies for inspection.
local api = vim.api
local bridge = require('compos.app_rpc')
local live = require('compos.live')
local initial = api.nvim_get_current_buf()
api.nvim_buf_set_lines(initial, 0, -1, false, { 'keep working' })
local tick = api.nvim_buf_get_changedtick(initial)
vim.o.tabline = '%#Title#custom'
vim.o.columns = 160
vim.o.lines = 45
vim.cmd('runtime plugin/compos.lua')
require('compos').setup({ live = { graphics = false, refresh_ms = 60000, preview_ms = 30 } })
local queue = {}
local cancel_write, cancelled

bridge.request = function(s, kind, row, args, cb)
  if kind == 'heartbeat' then
    cb(nil, true)
    return
  end
  table.insert(queue, { kind = kind, row = row, args = args, cb = cb })
  if kind == 'write' and cancel_write then
    return function()
      cancelled = true
    end
  end
end
local function take(kind)
  local op = table.remove(queue, 1)
  assert(op and op.kind == kind, vim.inspect({ kind, op }))
  return op
end
local function snapshot()
  return {
    frame = 'f-test',
    active = 1,
    windows = {
      {
        id = 1,
        uid = 'id-1',
        name = 'List %{fail()}',
        mode = 'a-list',
        ro = true,
        version = 12,
        text = 'apricot\nmelon\nfig',
        list = { 0, 8, 14 },
        index = 0,
        point = 0,
        rect = { 0, 0, 0.45, 1 },
      },
      {
        id = 2,
        uid = 'id-2',
        name = 'Editor',
        mode = 'text-mode',
        ro = false,
        version = 4,
        text = 'café\nuntouched',
        point = 0,
        rect = { 0.45, 0, 0.55, 1 },
      },
    },
  }
end
local function open()
  vim.cmd('ComposApp a-command')
  take('new').cb(nil, 'f-test')
  local op = take('open')
  assert(op.args.command == 'a-command')
  op.cb(nil, snapshot())
  assert(live.status().ready, live.status().error)
end
local function pause()
  vim.wait(140, function()
    return false
  end, 5)
end
local function keys(k)
  api.nvim_feedkeys(vim.keycode(k), 'mtx', false)
end

-- A request still in flight when the tab is closed must only release its
-- frame. It must not launch the pending command or recreate any windows.
vim.cmd('ComposApp never-run')
local pending = take('new')
vim.cmd('ComposLiveClose')
pending.cb(nil, 'f-late')
take('close').cb(nil, true)
assert(not live.status().active and #queue == 0)
vim.cmd('ComposApp fallback')
pending = take('new')
vim.cmd('enew')
local other = api.nvim_get_current_buf()
api.nvim_buf_set_lines(other, 0, -1, false, { 'another unsaved note' })
pending.cb(nil, 'f-replaced')
take('close').cb(nil, true)
assert(not live.status().active and api.nvim_get_current_buf() == other and vim.bo.modified)
vim.cmd('tabclose')
assert(api.nvim_get_current_buf() == initial)

-- A key queued during a refresh cannot inherit a newer target, even
-- when the visible text and buffer ID are unchanged.
local notifications, old_notify = {}, vim.notify
vim.notify = function(msg)
  table.insert(notifications, msg)
end
open()
for _, change in ipairs({ { revision = 'a' }, { revision = 'a', id = 5 } }) do
  vim.cmd('ComposRefresh')
  vim.cmd('ComposKey r')
  local replacement = snapshot()
  replacement.windows[1] = vim.tbl_extend('force', replacement.windows[1], change)
  take('read').cb(nil, replacement)
  pause()
  assert(not next(queue), 'a stale app key was run on the replacement')
end
vim.notify = old_notify
assert(#notifications == 2)
vim.cmd('ComposLiveClose')
take('close').cb(nil, true)
open()
vim.cmd('ComposKey r')
local waiting = snapshot()
waiting.delay = 500
take('key').cb(nil, waiting)
assert(live.status().busy)
vim.cmd('ComposLiveClose')
local closing = take('close')
assert(closing.args.delay >= 500)
closing.cb(nil, true)
-- Abort a write even when the transport drops the completion callback.
-- The original dirty buffer survives and a later receipt is ignored.
open()
keys('<C-w>l')
keys('gg0ciwchanged<Esc>')
local changed = snapshot()
changed.windows[2].id = 7
vim.cmd('ComposRefresh')
take('read').cb(nil, changed)
local oldwait = vim.wait
vim.wait = function()
  return false
end
cancel_write = true
local ok = pcall(vim.cmd, 'silent write')
vim.wait = oldwait
cancel_write = false
local abandoned = take('write')
assert(not ok and cancelled and not live.status().busy and vim.bo.modified)
assert(abandoned.row.id == 7, 'buffer moved but write used an old pane ID')
abandoned.cb(nil, { version = 8, text = 'changed\nuntouched' })
assert(vim.bo.modified and api.nvim_get_current_line() == 'changed')
vim.schedule(function()
  local retry = take('write')
  assert(retry.row.id == 7 and retry.row.version == 4, 'late acknowledgement changed baseline')
  retry.cb(nil, { version = 8, text = 'changed\nuntouched' })
end)
vim.cmd('write')
pause()
local ack = take('read')
changed.windows[2].version = 8
changed.windows[2].text = 'changed\nuntouched'
ack.cb(nil, changed)
assert(not vim.bo.modified)
vim.cmd('ComposLiveClose')
take('close').cb(nil, true)

open()
local left = api.nvim_get_current_win()
assert(#api.nvim_tabpage_list_wins(0) == 2 and vim.o.tabline == '%#Title#custom')
assert(vim.wo.winbar:find('%%{fail()}', 1, true))
-- A status line installed by another plugin keeps ownership after a poll.
vim.wo.statusline = '%#Title#external'
api.nvim_exec_autocmds('WinEnter', {})
assert(vim.wo.statusline == '%#Title#external' and vim.wo.winbar:find('g.  actions', 1, true))

keys('j')
api.nvim_exec_autocmds('CursorMoved', { buffer = api.nvim_get_current_buf() })
keys('j')
api.nvim_exec_autocmds('CursorMoved', { buffer = api.nvim_get_current_buf() })
pause()
local move = take('move')
assert(#queue == 0 and move.row.index == 2)
vim.cmd('tabprevious')
local after = snapshot()
after.windows[1].index = 2
after.windows[1].point = 14
after.windows[2].text = 'changed'
after.windows[2].version = 5
move.cb(nil, after)
assert(api.nvim_get_current_buf() == initial and api.nvim_buf_get_changedtick(initial) == tick)
vim.cmd('tabnext')
pause()
take('read').cb(nil, after)
assert(api.nvim_get_current_win() == left)
keys('<C-w>l')
assert(vim.bo.modifiable and vim.bo.buftype == 'acwrite' and api.nvim_get_current_line() == 'changed')
keys('ciwlocal<Esc>')
assert(vim.bo.modified and api.nvim_get_current_line() == 'local')
vim.cmd('ComposRefresh')
local nextver = vim.deepcopy(after)
nextver.windows[2].version = 6
nextver.windows[2].text = 'remote'
take('read').cb(nil, nextver)
assert(live.status().conflict and api.nvim_get_current_line() == 'local')
local msgs, notify = {}, vim.notify
vim.notify = function(m)
  table.insert(msgs, m)
end
vim.cmd('ComposRefresh')
take('read').cb('Private Compos frame expired. Reopen the app')
assert(live.status().expired and not live.status().ready and #msgs == 1)
vim.cmd('ComposRefresh')
assert(#queue == 0)
vim.cmd('ComposApp')
assert(vim.bo.modified and api.nvim_get_current_line() == 'local')
local edited = api.nvim_get_current_buf()
vim.cmd('ComposLiveClose!')
take('close').cb(nil, true)
assert(not live.status().active and api.nvim_buf_is_valid(edited))
assert(vim.bo[edited].modified and vim.bo[edited].buftype == '' and api.nvim_buf_get_name(edited) == '')
assert(api.nvim_buf_get_lines(edited, 0, -1, false)[1] == 'local')
vim.notify = notify
vim.cmd('tabprevious')
assert(api.nvim_get_current_buf() == initial and api.nvim_buf_get_changedtick(initial) == tick)
assert(vim.fn.maparg('g.', 'n') == '' and vim.fn.maparg(']r', 'n') == '')
local function delta(a, b)
  local d = bridge.delta(a, b)
  assert(a:sub(1, d.start) .. d.text .. a:sub(d.start + d.bytes + 1) == b)
  assert(utf8 == nil or utf8.len(d.text))
  assert(vim.str_utfindex(d.text, 'utf-8', #d.text) == #d.text)
  return d
end
assert(delta('café', 'cafè').start == 3)
assert(delta('修正', '修訂').start == 3)
assert(delta('a🧭z', 'a🌍z').text == '🌍')
assert(delta('x', 'x').bytes == 0)
assert(delta('abc', 'xabc').text == 'x')
assert(delta('abc', 'a').bytes == 2)
-- Traverse nested controls by display column, keeping hit-test priority.
local testbuf = api.nvim_create_buf(false, true)
vim.cmd('tabnew')
api.nvim_win_set_buf(0, testbuf)
api.nvim_buf_set_lines(testbuf, 0, -1, false, { 'Heading', '  card   link' })
local testwin = api.nvim_get_current_win()
local spans = { { line = 2, col = 9, url = 'https://example.org' }, { line = 2, col = 2, click = 'card' } }
local stub = {
  panes = { [testwin] = { buf = testbuf, win = testwin, view = { actions = spans } } },
  visible = function()
    return true
  end,
  motion = function() end,
}
require('compos.app_actions').attach(stub, testbuf, true)
keys('gg0]a')
assert(api.nvim_win_get_cursor(0)[2] == 2)
keys(']a')
assert(api.nvim_win_get_cursor(0)[2] == 9 and spans[1].col == 9)
keys('[a')
assert(api.nvim_win_get_cursor(0)[2] == 2)
vim.cmd('tabclose')
print('Native app lifecycle, coalesced movement, late replies, unsaved recovery and UTF-8 edits passed')
