-- Neovim windows, mappings and status formatting. No model requests.
local api = vim.api
local c = require('compos')
local bar = require('compos.chatbar')
local tasks = require('compos.tasks')
local chats = require('compos.chats')
local state = require('compos.state')
local controller = require('compos.controller')
local session
local new_controller = controller.new
controller.new = function(opts)
  session = new_controller(opts)
  return session
end
state.load = function()
  return { groups = {} }
end
state.save = function() end
require('compos.rpc').request = function()
  error('Unexpected daemon call')
end

local group = { id = 'grp:views', name = 'Views', dir = '/tmp/project' }
local first = {
  id = 'chat:one',
  title = 'Build 100% 完了',
  state = 'done',
  model = 'test-model',
  effort = 'medium',
  connector = 'jobs-codex',
}
local second = { id = 'chat:two', title = 'Empty chat', state = 'idle' }
tasks.list = function(cb)
  cb(nil, { group })
end
tasks.list_tasks = function(_, cb)
  cb(nil, {})
end
chats.list = function(_, cb)
  cb(nil, { first, second })
end
local sample = {
  text = 'fixture',
  turns = 1,
  bytes = 2048,
  summary = 'A saved summary',
  parts = {
    { 'user', 'Check results', false, 0 },
    { 'prose', 'Reviewing the report.', 15 },
    { 'tool', 'scan files', 'one', 'done', 21 },
    { 'tool', 'read file', 'two', 'done', 54 },
    { 'prose', 'All checks passed.', 77 },
    { 'meta', 'turn 1.5s', 100 },
  },
}
chats.read = function(_, id, cb)
  if id == first.id then
    cb(nil, vim.tbl_extend('force', first, sample))
  else
    cb(nil, vim.tbl_extend('force', second, { text = '', turns = 0, default_model = 'group-default' }))
  end
end
vim.o.columns, vim.o.lines = 183, 40
vim.cmd('runtime plugin/compos.lua')
c.setup({ refresh_ms = 60000, chat_ms = 60000 })
c.open(group.name, 'Agents')
local function pane(name)
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if vim.b[api.nvim_win_get_buf(win)].compos_pane == name then
      return win
    end
  end
end
local win = assert(pane('detail'))
local board = assert(pane('board'))
local function body()
  return table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false), '\n')
end
local function keys(k)
  api.nvim_feedkeys(vim.keycode(k), 'mx', false)
end
local function rendered(format, width, header)
  return api.nvim_eval_statusline(format, { winid = win, maxwidth = width, use_winbar = header }).str
end
local function footer()
  return rendered(vim.wo[win].statusline, api.nvim_win_get_width(win), false)
end
assert(c.status().chat_view == 'info')
local line = footer()
for _, token in ipairs({ 'CHAT', 'LLM test-model', 'medium', 'LANE jobs-codex', '2.0 kB' }) do
  assert(line:find(token, 1, true), line)
end
assert(not line:find('DETAIL') and not line:find('MODE'))
local top = rendered(vim.wo[win].winbar, api.nvim_win_get_width(win), true)
assert(top:find(first.title, 1, true) and top:find('1 turn') and top:find('summary  info  log'), top)
assert(body():find('2 tool calls') and body():find('read file') and not body():find('scan files'))
keys('<CR>')
keys(']v')
assert(api.nvim_get_current_win() == win and c.status().chat_view == 'log')
assert(body():find('scan files') and body():find('read file') and not body():find('2 tool calls'))
keys(']v')
assert(c.status().chat_view == 'summary')
assert(body():find('Check results') and body():find('A saved summary'))
assert(not body():find('All checks') and not body():find('read file') and not body():find('turn 1'))
keys('[v')
assert(c.status().chat_view == 'log')
vim.cmd('ComposView summary')
require('compos').refresh()
assert(body():find('A saved summary') and footer():find('2.0 kB'))
keys('<BS>j')
assert(c.status().chat_view == 'info' and footer():find('group%-default %(default%)'))
assert(not footer():find('test%-model') and body():find('No messages yet'))
keys('k')
assert(c.status().chat_view == 'summary')
sample.summary = nil
sample.bytes = 3072
c.refresh()
assert(body():find('REPLY EXCERPT') and body():find('All checks passed'))
assert(footer():find('3.0 kB'))
keys('i')
local draft = api.nvim_get_current_win()
api.nvim_buf_set_lines(0, 0, -1, false, { 'unsent' })
vim.cmd('ComposView log')
assert(api.nvim_get_current_win() == draft and vim.fn.getline(1) == 'unsent')
assert(vim.wo[draft].statusline:find('DRAFT') and body():find('scan files'))
vim.cmd('stopinsert')
keys('q')
keys('[t')
assert(vim.wo[win].winbar == '' and vim.wo[win].statusline:find('DETAIL'))
assert(api.nvim_get_current_win() == board)
-- Archived chat summaries must only use the portable text.
local f = require('compos.view_text').frame(72, 20)
require('compos.transcript').render(f, {
  text = '### You\nQuestion\n### Assistant\nHidden prose\n### Status\nStored update\n### You\n',
}, nil, 'summary')
local archive = table.concat(f.lines, '\n')
assert(archive:find('Question') and archive:find('Stored update') and not archive:find('Hidden prose'))
local unsafe = '%{1+1}'
local fake = {
  group = group,
  chat = {
    id = 'a',
    title = unsafe,
    model = unsafe,
    connector = unsafe,
    cwd = unsafe,
    turns = 12,
    state = 'done',
  },
}
for _, width in ipairs({ 24, 39, 40, 58, 80, 155 }) do
  local h = rendered(bar.header(fake, width), width, true)
  local f = rendered(bar.footer(fake, width), width, false)
  assert(f:find(unsafe, 1, true) and f:find('CHAT'), f)
  if width >= 40 then
    assert(h:find('summary  info  log') and h:find(unsafe, 1, true), h)
  end
end
c.close()

-- Scrolling the chat pane (focused or unfocused) must stop tail-following so
-- background chat polls do not snap the viewport back to the bottom.
local long_lines = {}
for i = 1, 90 do
  long_lines[i] = 'Line ' .. i .. ' of the transcript body.'
end
sample.parts = {
  { 'user', 'Long prompt', false, 0 },
  { 'prose', table.concat(long_lines, '\n'), 20 },
  { 'meta', 'turn 1.0s', 9000 },
}
c.open(group.name, 'Agents')
win = assert(pane('detail'))
board = assert(pane('board'))
local s = assert(session)
local buf = api.nvim_win_get_buf(win)
local total = api.nvim_buf_line_count(buf)
assert(total > 80 and s.follow and api.nvim_win_get_cursor(win)[1] == total)

-- 1. Moving up by a single line from the bottom pauses tail-following.
api.nvim_set_current_win(win)
api.nvim_win_set_cursor(win, { total - 1, 0 })
require('compos.actions').on_cursor(s, 'detail')
assert(not s.follow, 'k from bottom should pause follow')
s:read_chat()
assert(api.nvim_win_get_cursor(win)[1] == total - 1, 'poll snapped cursor back to bottom')

-- Jumping back to the last line resumes following.
api.nvim_win_set_cursor(win, { total, 0 })
require('compos.actions').on_cursor(s, 'detail')
assert(s.follow, 'G to bottom should resume follow')

-- 2. Unfocused viewport scroll (e.g. mouse wheel over chat while board has focus)
-- pauses tail-following and preserves both cursor and topline across streaming updates.
api.nvim_set_current_win(board)
api.nvim_win_call(win, function()
  vim.fn.winrestview({ lnum = 20, topline = 10 })
end)
require('compos.actions').on_scroll(s, { [tostring(win)] = { topline = -30 } })
assert(not s.follow, 'unfocused upward scroll should pause follow')
s:read_chat()
local stayed = api.nvim_win_call(win, vim.fn.winsaveview)
assert(stayed.lnum == 20 and stayed.topline == 10, vim.inspect(stayed))

-- Even while new lines stream at the bottom, scrolled position stays anchored.
sample.parts[#sample.parts + 1] = { 'prose', 'Streaming reply line 1\nStreaming reply line 2', 9100 }
s:read_chat()
local streamed = api.nvim_win_call(win, vim.fn.winsaveview)
assert(
  api.nvim_buf_line_count(buf) > total and streamed.lnum == 20 and streamed.topline == 10,
  vim.inspect(streamed)
)

-- Scrolling unfocused all the way back to the bottom resumes tail-following.
api.nvim_win_call(win, function()
  vim.cmd.normal({ args = { 'G' }, bang = true })
end)
require('compos.actions').on_scroll(s, { [tostring(win)] = { topline = 50 } })
assert(s.follow, 'unfocused scroll back to bottom should resume follow')
c.close()

-- Context usage, cost, agent mode, queued indicator, collapsible thought blocks,
-- and attached-chat filtering.
local meta_chat = {
  id = 'chat:telemetry',
  title = 'Telemetry chat',
  state = 'working',
  model = 'gpt-6.2-sol',
  effort = 'medium',
  connector = 'jobs-codex',
  agent_mode = 'plan',
  queued = 2,
  context_used = 150000,
  context_size = 200000,
  cost = 0.042,
  turns = 3,
}
local attached_chat = {
  id = 'chat:attached',
  title = 'Companion chat',
  state = 'idle',
  attached = true,
}
local bar_win = api.nvim_get_current_win()
local bar_h = api.nvim_eval_statusline(
  bar.header({ group = group, chat = meta_chat, chats = { meta_chat } }, 120),
  { winid = bar_win, maxwidth = 120, use_winbar = true }
).str
assert(bar_h:find('2 queued', 1, true), bar_h)
local bar_f = api.nvim_eval_statusline(
  bar.footer({ group = group, chat = meta_chat }, 150),
  { winid = bar_win, maxwidth = 150, use_winbar = false }
).str
for _, token in ipairs({ 'CTX 150k/200k', '$0.04', 'plan' }) do
  assert(bar_f:find(token, 1, true), bar_f)
end

-- Thought blocks fold in Info and expand by default in Log.
local thought_parts = {
  { 'user', 'Explain', false, 0 },
  { 'thought', 'First reasoning step\nSecond reasoning step', 10 },
  { 'prose', 'Final answer.', 80 },
}
local tf_info = require('compos.view_text').frame(72, 20)
require('compos.transcript').render(tf_info, { parts = thought_parts }, nil, 'info')
local info_str = table.concat(tf_info.lines, '\n')
assert(info_str:find('▸ THOUGHT', 1, true) and not info_str:find('Second reasoning step', 1, true), info_str)

local tf_log = require('compos.view_text').frame(72, 20)
require('compos.transcript').render(tf_log, { parts = thought_parts }, nil, 'log')
local log_str = table.concat(tf_log.lines, '\n')
assert(log_str:find('▾ THOUGHT', 1, true) and log_str:find('Second reasoning step', 1, true), log_str)

-- Attached-chat filter toggle hides attached chats in Agents view.
local st_state = {
  tab = 'Agents',
  filter = '',
  group = group,
  tasks = {},
  files = {},
  groups = { group },
  chats = { meta_chat, attached_chat },
  hide_attached = false,
}
state.compute(st_state)
assert(#st_state.rows == 2 and st_state.attached_hidden == 0)
st_state.hide_attached = true
state.compute(st_state)
assert(#st_state.rows == 1 and st_state.rows[1].id == meta_chat.id and st_state.attached_hidden == 1)

-- Verify new chat RPC helpers build valid Scheme requests and handle attachments.
local captured = {}
require('compos.rpc').request = function(expr, cb)
  captured[#captured + 1] = expr
  if expr:find('agent-mode-options', 1, true) then
    cb(nil, { current = 'plan', modes = { { id = 'plan', desc = 'Plan' } } })
  elseif expr:find('llm-session-dequeue!', 1, true) then
    cb(nil, { id = meta_chat.id, title = meta_chat.title, text = 'queued prompt', remaining = 0 })
  else
    cb(nil, { id = meta_chat.id, title = meta_chat.title, delivery = 'ok', mode = 'plan' })
  end
end
local ok_calls = 0
local function count_ok(err, data)
  assert(not err and type(data) == 'table', tostring(err))
  ok_calls = ok_calls + 1
end
chats.send(group.id, meta_chat.id, 'change course', {
  steer = true,
  images = { { mime = 'image/png', path = '/tmp/shot.png' } },
}, count_ok)
chats.steer_queued(group.id, meta_chat.id, count_ok)
chats.unqueue(group.id, meta_chat.id, count_ok)
chats.archive(group.id, meta_chat.id, count_ok)
chats.compact(group.id, meta_chat.id, count_ok)
chats.unstick(group.id, meta_chat.id, count_ok)
chats.reset(group.id, meta_chat.id, count_ok)
chats.mode_options(group.id, meta_chat.id, count_ok)
chats.set_mode(group.id, meta_chat.id, 'plan', count_ok)
assert(ok_calls == 9, 'expected 9 RPC helpers to succeed, got ' .. ok_calls)
assert(captured[1]:find('chat-send-queued-now!', 1, true) and captured[1]:find('chat-image-show!', 1, true))
assert(captured[1]:find('[attached image ', 1, true))
assert(captured[4]:find('buffer-kill!', 1, true) and captured[5]:find('chat-compact!', 1, true))
assert(captured[6]:find('chat-drop-stale-turn!', 1, true) and captured[7]:find('chat-reset', 1, true))

-- Estimated cost (~$) and stale tools badge in chat bar.
local est_chat = vim.tbl_extend('force', meta_chat, { cost = 0.25, cost_est = true, tools_stale = true })
local est_f = api.nvim_eval_statusline(
  bar.footer({ group = group, chat = est_chat }, 160),
  { winid = bar_win, maxwidth = 160, use_winbar = false }
).str
assert(est_f:find('~$0.25', 1, true) and est_f:find('tools!', 1, true), est_f)

-- Starred chats sort ahead of unstarred chats in Agents.
local starred_chat = { id = 'chat:1:99', group = group.id, title = 'Important', state = 'idle', starred = true }
local star_state = {
  tab = 'Agents',
  filter = '',
  group = group,
  tasks = {},
  files = {},
  groups = { group },
  chats = { meta_chat, starred_chat },
}
state.compute(star_state)
assert(star_state.rows[1].id == starred_chat.id and star_state.rows[2].id == meta_chat.id)

-- Inline Kitty graphics slots in chat transcripts (image blocks + local Markdown images).
if vim.fn.executable('magick') == 1 then
  local img_dir = assert(vim.uv.fs_mkdtemp(vim.fn.tempname() .. '_chatimg.XXXXXX'))
  img_dir = assert(vim.uv.fs_realpath(img_dir))
  local png_path = img_dir .. '/plot.png'
  local res = vim.system({ 'magick', '-size', '32x16', 'xc:navy', 'png:' .. png_path }):wait()
  assert(res.code == 0, res.stderr)
  local img_frame = require('compos.view_text').frame(72, 24)
  require('compos.transcript').render(img_frame, {
    cwd = img_dir,
    parts = {
      { 'image', png_path, 'image/png', 0 },
      { 'prose', 'Here is the plot:\n![Result chart](plot.png)\n![Remote](https://example.invalid/x.png)', 20 },
    },
  }, nil, 'info', { cwd = img_dir })
  assert(type(img_frame.figures) == 'table' and #img_frame.figures == 2, vim.inspect(img_frame.figures))
  assert(img_frame.figures[1].chat_image == true and img_frame.figures[1].from_user == true)
  assert(img_frame.figures[2].chat_image == true and img_frame.figures[2].from_user == false)
  assert(img_frame.figures[1].path == png_path and img_frame.figures[2].path == png_path)
  local rendered_chat = table.concat(img_frame.lines, '\n')
  assert(rendered_chat:find('Result chart', 1, true), rendered_chat)
  pcall(vim.uv.fs_unlink, png_path)
  pcall(vim.uv.fs_rmdir, img_dir)
end

-- Additional harness RPC helpers.
local extra_calls = 0
local function count_extra(err, data)
  assert(not err and type(data) == 'table', tostring(err))
  extra_calls = extra_calls + 1
end
chats.retitle(group.id, meta_chat.id, 'Better title', count_extra)
chats.retitle(group.id, meta_chat.id, '', count_extra)
chats.set_cwd(group.id, meta_chat.id, '/tmp', count_extra)
chats.heal(group.id, meta_chat.id, count_extra)
chats.refresh_tools(group.id, meta_chat.id, count_extra)
chats.kill_runtime(group.id, meta_chat.id, count_extra)
chats.toggle_star(group.id, meta_chat.id, count_extra)
chats.usage(group.id, meta_chat.id, count_extra)
chats.set_perm_mode(group.id, meta_chat.id, 'auto', count_extra)
chats.skills(group.id, count_extra)
assert(extra_calls == 10, 'expected 10 extra harness RPCs to succeed, got ' .. extra_calls)
print('Chat view tests passed')
