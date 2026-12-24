-- No real daemon. Calls complete in a controlled order to exercise races
-- which are hard to reproduce with a live model.
local api, uv = vim.api, vim.uv
local base = assert(uv.fs_mkdtemp(vim.fs.joinpath(uv.os_tmpdir(), 'compos-inline.XXXXXXXX')))
base = assert(uv.fs_realpath(base))
local inner = base .. '/nested'
vim.fn.mkdir(inner)
vim.g.mapleader = ' '
vim.o.columns, vim.o.lines = 115, 36
local c = require('compos')
local config = require('compos.config')
local context = require('compos.inline_context')
local inline = require('compos.inline')
local native = require('compos.inline_rpc')
local tasks = require('compos.tasks')
vim.cmd('runtime plugin/compos.lua')
local notices = {}
vim.notify = function(msg)
  notices[#notices + 1] = msg
end
local function notified(fragment)
  local msg = notices[#notices] or ''
  assert(msg:find(fragment, 1, true), msg .. ' does not include ' .. fragment)
end
local groups = { { id = 'grp:1', name = 'Parent', dir = base }, { id = 'grp:2', name = 'Lab', dir = inner } }
local sent, polls, stops = {}, {}, {}
local function list(cb)
  cb(nil, groups)
end
tasks.list = list
native.start = function(gid, prompt, prior, cb, opts)
  sent[#sent + 1] = { gid = gid, prompt = prompt, prior = prior, cb = cb, opts = opts }
end
native.poll = function(h, cb)
  polls[#polls + 1] = { h = h, cb = cb }
end
native.cancel = function(h, cb)
  stops[#stops + 1] = { h = h, cb = cb }
end
local function data(id, state, text, turn)
  return {
    id = 'chat:' .. id,
    gid = 'grp:2',
    turn = turn or 1,
    token = 'test' .. id,
    state = state,
    text = text or '',
    model = 'scripted',
  }
end
local function source(name, lines)
  local buf = api.nvim_create_buf(true, false)
  api.nvim_set_current_buf(buf)
  if name then
    api.nvim_buf_set_name(buf, name)
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  return buf
end
local function press(input)
  api.nvim_feedkeys(vim.keycode(input), 'mx', false)
end
local function text(buf)
  return table.concat(api.nvim_buf_get_lines(buf or 0, 0, -1, false), '\n')
end
local function current()
  return api.nvim_get_current_buf()
end
local function status(buf)
  return assert(c.inline_status(buf), 'No pending reply')
end
local function wait_poll()
  assert(
    vim.wait(1600, function()
      return #polls > 0
    end, 5),
    'missing poll'
  )
  return table.remove(polls, 1)
end
local function start(id)
  local entry = sent[#sent]
  local turn = entry.prior and entry.prior.turn + 1 or 1
  entry.cb(nil, data(id, 'working', '', turn))
  local poll = wait_poll()
  assert(poll.h.id == 'chat:' .. id)
  return poll
end
local function final(id, reply)
  local poll = start(id)
  poll.cb(nil, data(id, 'complete', reply, poll.h.turn))
end
local function input(value)
  assert(vim.bo.buftype == 'nofile' and vim.bo.modifiable, 'missing question editor')
  api.nvim_buf_set_lines(0, 0, -1, false, { value })
  press('<C-s>')
end

local opts = { inline = { poll_ms = 100 }, question_notifications = false }
local cfg = config.resolve(opts)
c.setup(opts)
local first = source(inner .. '/draft.md', { 'zero', 'alpha βeta', 'two', 'three' })
assert(vim.fn.maparg('g!', 'n') == '')
local before = text()
local tick = api.nvim_buf_get_changedtick(first)
vim.cmd('2,3ComposInline Compare these lines')
assert(#sent == 1 and sent[1].opts.source == 'draft.md' and sent[1].gid == 'grp:2')
assert(sent[1].prompt:find('alpha βeta\ntwo', 1, true) and not sent[1].prompt:find('zero'))
assert(status().state == 'starting' and not pcall(c.setup, opts))
assert(
  vim.fn.maparg('g!', 'n') == '<Plug>(ComposInlineAsk)',
  vim.inspect(vim.fn.maparg('g!', 'n', false, true))
)
assert(vim.fn.maparg('g.', 'n') == '<Plug>(ComposInlineReply)')
local poll = start(1)
local second = source(base .. '/other.lua', { 'separate' })
local window = api.nvim_get_current_win()
poll.cb(nil, data(1, 'working', 'Progress'))
assert(status(first).text == 'Progress' and current() == second and api.nvim_get_current_win() == window)
assert(text(first) == before and api.nvim_buf_get_changedtick(first) == tick)
vim.cmd('ComposInline Other')
assert(sent[2].gid == 'grp:1' and sent[2].opts.source == 'other.lua')
local p = wait_poll()
p.cb(nil, data(1, 'complete', 'Full reply'))
assert(current() == second and status().state == 'starting' and status(first).text == 'Full reply')
-- Stop requested before the start has been acknowledged.
vim.cmd.ComposReply('stop')
assert(#stops == 0 and status().state == 'stopping')
sent[2].cb(nil, data(2, 'working'))
assert(#stops == 1 and stops[1].h.id == 'chat:2')
stops[1].cb(nil, data(2, 'cancelled'))
assert(status().state == 'cancelled')
vim.cmd.ComposReply('dismiss')
api.nvim_set_current_buf(first)
assert(text() == before and api.nvim_buf_get_changedtick(first) == tick)
vim.cmd.ComposReply('toggle')
assert(status().collapsed)
vim.cmd.ComposReply('toggle')
vim.cmd.ComposReply('copy')
assert(vim.fn.getreg('"') == 'Full reply')
vim.cmd('ComposReply follow Can you be precise?')
assert(sent[3].prior.id == 'chat:1' and not sent[3].prompt:find('alpha', 1, true))
final(1, 'An example\n~~~lua\n  print(42)\n~~~')
assert(status().turn == 2)
vim.cmd.ComposReply('code')
assert(vim.fn.getreg('"') == '  print(42)')
api.nvim_buf_set_lines(first, 0, 0, false, { 'other change' })
assert(not status().stale and status().row == 3)
api.nvim_buf_set_text(first, 2, 0, 2, 5, { 'edited' })
assert(status().stale)
vim.cmd.ComposReply('replace')
notified('Source changed')
vim.cmd('ComposReply follow Consider my change')
assert(current() ~= first and not vim.bo.modifiable and text():find('+edited βeta', 1, true), text())
press('q')
assert(current() == first and #sent == 3)
vim.cmd('ComposReply follow Consider my change')
press('<CR>')
assert(
  #sent == 4
    and sent[4].prompt:find('-alpha βeta', 1, true)
    and sent[4].prompt:find('+edited βeta', 1, true)
)
assert(not sent[4].prompt:find('other change', 1, true))
final(1, 'Improved')
vim.cmd.ComposReply('edit')
input('Revised locally')
assert(current() == first and status().text == 'Revised locally')
local changed = text()
vim.cmd.ComposReply('insert')
assert(text():find('two\nRevised locally\nthree', 1, true) and not c.inline_status())
vim.cmd('silent undo')
assert(text() == changed and not uv.fs_stat(inner .. '/draft.md'))

-- Exercise the real operator and visual mappings. The input is never sent
-- until the author presses Enter in Normal mode or Ctrl-S.
api.nvim_win_set_cursor(0, { 3, 0 })
vim.go.operatorfunc = 'v:lua.InlinePrevious'
press('g!iw')
assert(current() ~= first and vim.go.operatorfunc == 'v:lua.InlinePrevious', 'operator did not open prompt')
input('Explain')
assert(sent[5].prompt:find('edited', 1, true) and not sent[5].prompt:find('βeta', 1, true))
final(3, 'short')
vim.cmd.ComposReply('replace')
assert(text():find('short βeta', 1, true))
api.nvim_win_set_cursor(0, { 3, 0 })
press('2g!!')
input('Compare')
assert(sent[6].prompt:find('short βeta\ntwo', 1, true))
final(4, 'ok')
press('viwg!')
input('Explain again')
assert(sent[7].prompt:find('short', 1, true) and not sent[7].prompt:find('βeta', 1, true))
local failed = start(5)
failed.cb('lost connection')
assert(status().state == 'failed')
vim.cmd.ComposReply('refresh')
assert(#sent == 7)
wait_poll().cb(nil, data(5, 'complete', 'recovered'))
assert(status().text == 'recovered')
vim.cmd.ComposReply('view')
assert(text() == 'recovered' and not vim.bo.modifiable)
press('q')
vim.cmd.ComposReply('dismiss')
assert(current() == first)
vim.cmd('ComposInline A cancel test')
local during = start(6)
during.cb(nil, data(6, 'working', 'partial'))
vim.cmd.ComposReply('stop')
stops[2].cb(nil, data(6, 'cancelled'))
assert(status().text == 'partial')
vim.cmd.ComposReply('insert')
notified('unavailable')
vim.cmd.ComposReply('dismiss')
local pending
tasks.list = function(cb)
  pending = cb
end
vim.cmd('ComposInline never')
api.nvim_set_current_buf(second)
pending(nil, groups)
assert(#sent == 8 and current() == second)
tasks.list = list
vim.cmd('ComposInline detached')
local entry = sent[9]
api.nvim_buf_delete(second, { force = true })
entry.cb(nil, data(7, 'working'))
assert(not c.inline_status(second) and #polls == 0 and #stops == 2)

-- Unnamed files require a destination, with no silent use of the last group.
local blank = source(nil, { '' })
local pick = vim.ui.select
vim.ui.select = function(items, _, cb)
  assert(#items == 2)
  cb(items[2])
end
vim.cmd('ComposInline Generate an example')
assert(sent[10].gid == 'grp:2' and sent[10].opts.source == '[No Name]')
final(8, 'result')
vim.cmd.ComposReply('insert')
assert(text(blank) == 'result')
vim.ui.select = pick

-- Previous Visual marks can coincide with an unrelated Ex range. The
-- command always sends whole lines, even after a blockwise selection.
local ranged = source(inner .. '/ranges.md', { 'outside', 'second', 'third', 'fourth', 'outside' })
for _, mode in ipairs({ 'v', '<C-v>' }) do
  api.nvim_win_set_cursor(0, { 2, 1 })
  press(mode .. 'jjl<Esc>')
  assert(vim.fn.visualmode() == vim.keycode(mode) and vim.fn.line("'<") == 2 and vim.fn.line("'>") == 4)
  for _, range in ipairs({ '2,4', "'<,'>" }) do
    local count = #sent
    vim.cmd(range .. 'ComposInline Explain')
    assert(#sent == count + 1)
    local request = sent[#sent]
    assert(request.prompt:find('second\nthird\nfourth', 1, true) and not request.prompt:find('outside'))
    request.cb(nil, data('range', 'complete', 'done'))
    vim.cmd.ComposReply('dismiss')
  end
end

-- A failed follow-up keeps only the conversation identity. Neither a
-- previous turn nor a new send may be used as a recovery mechanism.
api.nvim_win_set_cursor(0, { 2, 1 })
press('v$g!')
input('Explain')
local request = sent[#sent]
assert(request.prompt:find('econd', 1, true) and not request.prompt:find('second', 1, true))
request.cb(nil, data('original', 'complete', 'done'))
vim.cmd('ComposReply follow More detail')
local follow = sent[#sent]
assert(follow.prior.id == 'chat:original')
follow.cb('Inline delivery uncertain. Check the chat before retrying.')
local pending_count = #sent
local actions = inline.complete('')
assert(status().state == 'failed' and status().id == 'chat:original' and not status().turn)
assert(vim.tbl_contains(actions, 'chat'))
for _, action in ipairs({ 'refresh', 'stop', 'follow', 'insert', 'replace' }) do
  assert(not vim.tbl_contains(actions, action))
  vim.cmd.ComposReply(action)
  notified('unavailable')
end
local selected
local controller = require('compos.controller')
local original_open = controller.open
controller.open = function(self, gid, tab, ready)
  assert(gid == 'grp:2' and tab == 'Agents')
  self.group, self.chats = groups[2], { { id = 'chat:other' }, { id = 'chat:original' } }
  self.page = api.nvim_get_current_tabpage()
  self.wins.detail, self.buffers.detail = api.nvim_get_current_win(), ranged
  self.active = function()
    return true
  end
  self.change_tab = function(_, name, row)
    assert(name == 'Agents' and row.kind == 'chat')
    selected = row.id
  end
  ready()
  self.page, self.active, self.change_tab = nil, nil, nil
end
vim.cmd.ComposReply('chat')
controller.open = original_open
assert(selected == 'chat:original' and #polls == 0 and #sent == pending_count and #stops == 2)
vim.cmd.ComposReply('dismiss')
vim.cmd('ComposInline Unknown initial result')
sent[#sent].cb('Initial delivery uncertain')
assert(not vim.tbl_contains(inline.complete(''), 'chat'))
vim.cmd.ComposReply('dismiss')

-- The plugin must not take over existing user keys, even prefix mappings.
local other = source(base .. '/a.txt', { 'data' })
local fn = function() end
vim.keymap.set('n', 'g!a', fn, { buffer = other })
vim.keymap.set('n', 'ga', fn, { buffer = other })
inline.attach(other, cfg, 'grp:1')
assert(vim.fn.maparg('g!', 'n') == '')
assert(vim.fn.maparg('ga', 'n', false, true).callback == fn)
vim.keymap.set('n', 'g.', fn, { buffer = other })
c.setup({ inline = { keys = false } })
assert(vim.fn.maparg('g.', 'n', false, true).callback == fn)
assert(vim.fn.maparg('g!', 'x') == '')
assert(vim.fn.maparg('ga', 'n', false, true).callback == fn)
assert(#context.matches(groups, base .. '2/other') == 0)
assert(#context.matches(groups, inner .. '/a.md', 'grp:missing') == 0)
assert(#context.matches({ groups[2], groups[2] }, inner .. '/a.md') == 2)
assert(#context.blocks('~~~lua\nincomplete') == 0)
assert(#context.blocks('~~~lua\nfirst\n~~~\n~~~py\nsecond\n~~~') == 2)
vim.fn.delete(base, 'rf')
print('Inline request, selection, review, recovery and buffer lifecycle passed')
