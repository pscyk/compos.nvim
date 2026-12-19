-- Unit tests for cockpit proportions, pane maximization (z/Z/1-4), WinClosed
-- safety, multi-slot media.sync, persistent right chat (gp/[a/]a), Overview /
-- ALL OPS, Graph integration, and statusline/display-width safety.
-- No live daemon, no network, no external browser.
local api, uv = vim.api, vim.uv
local compos = require('compos')
local controller = require('compos.controller')
local layout = require('compos.layout')
local media = require('compos.media')
local intel = require('compos.intel')
local chatbar = require('compos.chatbar')
local tasks = require('compos.tasks')
local chats = require('compos.chats')
local state = require('compos.state')
local view = require('compos.view')

require('compos.rpc').request = function()
  error('Unexpected daemon RPC')
end
state.load = function()
  return { groups = {} }
end
state.save = function()
  return true
end

local tmp = assert(uv.fs_mkdtemp(vim.fn.tempname() .. '.XXXXXX'))
local root = assert(uv.fs_realpath(tmp))
local cache = require('compos.cache')
cache.backend = 'sqlite'
cache.db_path = root .. '/cockpit-cache.sqlite'
cache.fallback_path = root .. '/cockpit-cache.json'
cache.socket_key = 'cockpit-test'
cache.reset_memory()
local ws1_dir = root .. '/ws1'
local ws2_dir = root .. '/ws2'
assert(vim.fn.mkdir(ws1_dir .. '/Research', 'p') == 1)
assert(vim.fn.mkdir(ws2_dir, 'p') == 1)

local fig1 = ws1_dir .. '/Research/fig1.png'
local fig2 = ws1_dir .. '/Research/fig2.png'
local outside = root .. '/outside.png'
local has_magick = vim.fn.executable('magick') == 1
if has_magick then
  for _, spec in ipairs({ { fig1, 'red' }, { fig2, 'blue' }, { outside, 'green' } }) do
    local out = vim.system({ 'magick', '-size', '48x24', 'xc:' .. spec[2], 'png:-' }):wait()
    assert(out.code == 0, out.stderr)
    local fd = assert(uv.fs_open(spec[1], 'wx', 384))
    assert(uv.fs_write(fd, out.stdout, 0) == #out.stdout)
    uv.fs_close(fd)
  end
end

local report = {
  title = 'Acme Analysis',
  topic = 'OSINT',
  updated = '2026-12-19',
  summary = 'Investigation summary.',
  image = has_magick and 'Research/fig1.png' or nil,
  caption = 'Figure one',
  figures = has_magick and { { path = 'Research/fig2.png', caption = 'Figure two' } } or nil,
  claims = {
    {
      id = 'c1',
      text = 'Acme shipped 100% on time',
      confidence = 0.35,
      status = 'disputed',
      sources = { 1 },
      counter = 'Delay notice filed in Q3',
    },
    {
      id = 'c2',
      text = 'Acme maintains a public SDK',
      confidence = 0.92,
      status = 'verified',
      sources = { 1 },
    },
  },
  entities = {
    { name = 'Acme', kind = 'org', org = 'Acme', summary = 'Target company' },
    { name = 'Ada Lovelace', kind = 'person', org = 'Acme', summary = 'Principal engineer' },
  },
  sources = { { title = 'Primary', url = 'https://example.org/acme' } },
  matrix = {
    sources = { 'Filing', 'Blog' },
    rows = {
      {
        claim = 'Shipped on time',
        cells = { 'no', 'yes' },
        diff = {
          left_title = 'Filing',
          left_quote = 'Shipped late',
          right_title = 'Blog',
          right_quote = 'Shipped on time',
        },
      },
    },
  },
}
assert(vim.fn.writefile({ vim.json.encode(report) }, ws1_dir .. '/Research/acme.report.json') == 0)

local g1 = { id = 'grp:1', name = 'Alpha %{1+1}', dir = ws1_dir }
local g2 = { id = 'grp:2', name = 'Beta Jobs', dir = ws2_dir }
local groups = { g1, g2 }
local tasks_g1 = {
  { id = 't1', title = 'Check Acme SDK', project = 'tasks', state = 'blocked', status = 'Waiting' },
  { id = 't2', title = 'Review Q3 filing', project = 'tasks', state = 'review' },
}
local tasks_g2 = {
  { id = 'j1', title = 'Apply to Acme', project = 'applications', state = 'todo' },
}
local chat1 = { id = 'c1', title = 'Lead 100%', state = 'working', message = 'Scanning filings' }
local chat2 = { id = 'c2', title = 'Helper', state = 'idle' }
local inbox_fixture = {
  { id = 't1', group = g1.id, kind = 'blocked', title = 'Blocked task', detail = 'Waiting', revision = 'r1' },
  { id = 't2', group = g1.id, kind = 'review', title = 'Needs review', detail = 'Check', revision = 'r2' },
}
local reads = {}
local current_chats = { chat1, chat2 }

tasks.list = function(cb)
  cb(nil, groups)
end
tasks.list_tasks = function(gid, cb)
  if gid == g1.id then
    cb(nil, tasks_g1, {}, inbox_fixture)
  else
    cb(nil, tasks_g2, {}, inbox_fixture)
  end
end
chats.list = function(_, cb)
  cb(nil, current_chats)
end
chats.read = function(_, id, cb)
  reads[#reads + 1] = id
  cb(nil, {
    id = id,
    title = id == chat1.id and chat1.title or chat2.title,
    state = id == chat1.id and 'working' or 'idle',
    text = 'Transcript for ' .. id,
    turns = 2,
    bytes = 1024,
  })
end

vim.cmd('runtime plugin/compos.lua')
local session
local orig_new = controller.new
controller.new = function(cfg)
  session = orig_new(cfg)
  return session
end
compos.setup({ refresh_ms = 60000, chat_ms = 60000, inbox = true, question_notifications = false })
controller.new = orig_new

local function wait(label, fn)
  assert(vim.wait(3000, fn, 10), label)
end

local function press(pane, key)
  assert(layout.focus(session, pane), 'Missing pane ' .. pane)
  local m = vim.fn.maparg(key, 'n', false, true)
  assert(m.callback, 'Missing map ' .. key .. ' in ' .. pane)
  if m.expr == 1 then
    local out = m.callback()
    if out and out ~= '<Ignore>' then
      api.nvim_feedkeys(vim.keycode(out), 'nx', false)
    end
    vim.wait(10, function()
      return false
    end)
  else
    m.callback()
  end
  vim.cmd('stopinsert')
end

local function pane_text(pane)
  local b = session.buffers[pane]
  if not b or not api.nvim_buf_is_valid(b) then
    return ''
  end
  return table.concat(api.nvim_buf_get_lines(b, 0, -1, false), '\n')
end

local function valid_panes()
  local out = {}
  for _, p in ipairs({ 'rail', 'inbox', 'board', 'detail', 'composer' }) do
    if layout.valid(session, p) then
      out[p] = true
    end
  end
  return out
end

local function winbar_str(pane)
  local w = session.wins[pane]
  return api.nvim_eval_statusline(vim.wo[w].winbar, {
    winid = w,
    maxwidth = api.nvim_win_get_width(w),
    use_winbar = true,
  }).str
end

-- 1. Bare :Compos opens Overview on non-Jobs workspace with cockpit proportions.
vim.o.columns, vim.o.lines = 180, 44
compos.open()
assert(session.tab == 'Overview', 'Expected Overview on bare open, got ' .. tostring(session.tab))
assert(session.tabs[1] == 'Overview')
assert(session.tabs[2] == 'Research' and session.tabs[3] == 'Graph')
local rail_w = api.nvim_win_get_width(session.wins.rail)
local board_w = api.nvim_win_get_width(session.wins.board)
local detail_w = api.nvim_win_get_width(session.wins.detail)
assert(rail_w >= 24 and rail_w <= 36, 'rail width out of range: ' .. rail_w)
assert(board_w > detail_w, 'board should be wider than detail: ' .. board_w .. ' vs ' .. detail_w)

-- 2. Persistent right chat docked on Overview, switching with ]a/[a, and empty card when 0 chats.
assert(session.chat and session.chat.id == chat1.id)
assert(pane_text('detail'):find('Transcript for c1', 1, true))
assert(pane_text('board'):find('DISPUTED', 1, true))
assert(pane_text('board'):find('⟁', 1, true) or pane_text('board'):find('Acme', 1, true))
local h1 = winbar_str('detail')
assert(h1:find('[1/2]', 1, true), 'Expected [1/2] switcher in chat header: ' .. h1)
press('board', ']a')
assert(session.chat and session.chat.id == chat2.id and session.active_chat_id == chat2.id)
assert(winbar_str('detail'):find('[2/2]', 1, true))
press('board', '[a')
assert(session.chat and session.chat.id == chat1.id)
-- Tick polls the docked chat on Overview.
local before_reads = #reads
session:tick()
assert(#reads > before_reads and reads[#reads] == chat1.id)

-- Move onto a claim in Overview and verify `i` opens composer with safe claim context.
local claim_entry
for _, e in ipairs(session.items.board or {}) do
  if e.kind == 'claim' then
    claim_entry = e
    break
  end
end
assert(claim_entry, 'Expected selectable claim on Overview')
api.nvim_win_set_cursor(session.wins.board, { claim_entry.line, 0 })
require('compos.actions').on_cursor(session, 'board')
assert(session.selected and session.selected.kind == 'claim')
assert(session.chat and session.chat.id == chat1.id, 'Claim selection dropped docked chat')
press('board', 'i')
assert(session.composing and pane_text('composer'):find('About claim:', 1, true))
press('composer', 'q')

-- 3. gp pins/unpins chat across ordinary tabs.
press('board', 'gO')
session:change_tab('Open')
assert(not session.chat, 'Unpinned Open tab should show task detail')
assert(pane_text('detail'):find('Check Acme SDK', 1, true))
press('board', 'gp')
assert(session.chat_pinned == true)
assert(session.chat and session.chat.id == chat1.id)
assert(pane_text('detail'):find('Transcript for c1', 1, true))
assert(winbar_str('detail'):find('★', 1, true))
press('board', 'gp')
assert(not session.chat_pinned and not session.chat)

-- 4. Pane maximization (z, <C-w>z, Z, 1-4, Tab) + WinClosed safety + zoom winbar escaping.
press('board', 'z')
assert(session.zoom == 'board' and compos.status().active)
local p = valid_panes()
assert(p.board and not p.rail and not p.detail and not p.inbox)
local zb = winbar_str('board')
assert(
  zb:find('ZOOM: CANVAS', 1, true) and zb:find('3:Canvas', 1, true) and zb:find('z restore', 1, true),
  zb
)
assert(not zb:find('E539') and not zb:find('%{'), 'Statusline failed to escape %: ' .. zb)

-- Switch zoomed pane directly with 1-4 (4=detail, 1=rail, 2=inbox, 3=board).
press('board', '4')
assert(session.zoom == 'detail' and compos.status().active)
p = valid_panes()
assert(p.detail and not p.board and not p.rail and not p.inbox)
-- Wait past vim.schedule to verify WinClosed autocmd did NOT detach zoomed detail!
vim.wait(60, function()
  return not session.page
end)
assert(compos.status().active and session.page, 'Zooming detail detached the session!')
-- Chat header preserves clickable buttons + ZOOM·z pill.
session:change_tab('Overview')
assert(session.zoom == 'detail' and session.chat)
local dbar = winbar_str('detail')
assert(dbar:find('summary  info  log', 1, true) and dbar:find('ZOOM·z', 1, true), dbar)
-- Composing while zoomed on detail keeps composer docked below detail.
press('detail', 'i')
assert(session.composing and layout.valid(session, 'detail') and layout.valid(session, 'composer'))
press('composer', 'q')
-- Switch from zoomed detail using expr map 1=rail, 2=inbox, <Tab>=board.
press('detail', '1')
assert(session.zoom == 'rail' and valid_panes().rail and not valid_panes().detail and compos.status().active)
press('rail', '2')
assert(session.zoom == 'inbox' and valid_panes().inbox and not valid_panes().rail and compos.status().active)
press('inbox', '<Tab>')
assert(session.zoom == 'board' and valid_panes().board and compos.status().active)
-- Restore with z.
press('board', 'z')
assert(session.zoom == nil)
p = valid_panes()
assert(p.rail and p.board and p.detail and p.inbox, 'Expected full 4-zone restore')

-- Split-Focus Z ('pair') mode.
press('board', 'Z')
assert(session.zoom == 'pair')
p = valid_panes()
assert(p.board and p.detail and not p.rail and not p.inbox)
local pair_bw = api.nvim_win_get_width(session.wins.board)
local pair_dw = api.nvim_win_get_width(session.wins.detail)
assert(pair_bw > pair_dw, 'pair mode should give board ~58%')
press('board', 'Z')
assert(session.zoom == nil and valid_panes().rail and valid_panes().board and valid_panes().detail)

-- :ComposFocus command works and rejects invalid targets cleanly.
vim.cmd('ComposFocus detail')
assert(session.zoom == 'detail')
vim.cmd('ComposFocus off')
assert(session.zoom == nil)
local notified = ''
local old_notify = vim.notify
vim.notify = function(msg)
  notified = tostring(msg)
end
vim.cmd('ComposFocus bogus')
vim.notify = old_notify
assert(notified:find('pair', 1, true) and session.zoom == nil)

-- Verify 2l / 3h still work in detail when NOT zoomed!
session:change_tab('Open')
assert(layout.focus(session, 'detail'))
local dline = 1
for i, l in ipairs(api.nvim_buf_get_lines(session.buffers.detail, 0, -1, false)) do
  if #l >= 8 then
    dline = i
    break
  end
end
api.nvim_win_set_cursor(session.wins.detail, { dline, 2 })
api.nvim_feedkeys(vim.keycode('2l'), 'mx', false)
assert(api.nvim_win_get_cursor(session.wins.detail)[2] == 4, '2l broke in unzoomed detail')
api.nvim_feedkeys(vim.keycode('3h'), 'mx', false)
assert(api.nvim_win_get_cursor(session.wins.detail)[2] == 1, '3h broke in unzoomed detail')

-- 5. Overview pre-design launcher, K popup, X red-team, G dossier (figure pin/cycle stays on Research).
session:change_tab('Overview')
assert(pane_text('board'):find('AI DASHBOARD DESIGNER', 1, true))
if has_magick then
  session:change_tab('Research')
  assert(session.figure_idx == nil or session.figure_idx == 1)
  press('board', ']f')
  assert(session.figure_idx == 2)
  press('board', '[f')
  assert(session.figure_idx == 1)
  press('board', 'P')
  assert(session.pinned_visual and session.pinned_visual.path == fig1)
  session:change_tab('Overview')
  -- Unpinning on Overview still clears the visible pinned visual even when figure_idx differs.
  session.figure_idx = 2
  press('board', 'P')
  assert(session.pinned_visual == nil)
  session.figure_idx = 1
end
-- K opens floating popup and q closes it.
local before_win = api.nvim_get_current_win()
press('board', 'K')
local pop_win = api.nvim_get_current_win()
assert(pop_win ~= before_win and api.nvim_win_get_config(pop_win).relative == 'editor')
local pop_map = vim.fn.maparg('q', 'n', false, true)
pop_map.callback()
assert(not api.nvim_win_is_valid(pop_win))
-- X opens red-team brief in composer.
press('board', 'X')
assert(session.composing and pane_text('composer'):find('Red-team research', 1, true))
press('composer', 'q')
-- G opens target dossier draft in composer.
vim.ui.input = function(_, cb)
  cb('Ada Lovelace')
end
press('board', 'G')
assert(session.composing and pane_text('composer'):find('Open-source intelligence dossier', 1, true))
press('composer', 'q')

-- 6. Graph tab + async render_graph_png debounce & cancellation + matrix diff toggle.
local render_calls, cancelled_calls = 0, 0
local saved_render = intel.render_graph_png
local pending_cb
intel.render_graph_png = function(_, focus_id, w, h, done)
  render_calls = render_calls + 1
  assert(w >= 320 and h >= 200)
  pending_cb = { focus = focus_id, done = done }
  return function()
    cancelled_calls = cancelled_calls + 1
  end
end
press('board', 'gG')
assert(session.tab == 'Graph' and session.chat and session.chat.id == chat1.id)
wait('Debounced render_graph_png should fire', function()
  return render_calls == 1
end)
-- Switching tab cancels pending render cleanly.
press('board', 'gO')
assert(cancelled_calls >= 1)
-- Late callback must be ignored!
pending_cb.done(nil, '\137PNG\r\n\26\nstale')
assert(not (session.graph_png and session.graph_png.png and session.graph_png.png:find('stale')))
-- Toggle matrix diff in Graph.
press('board', 'gG')
local mrow
for _, e in ipairs(session.items.board or {}) do
  if e.kind == 'matrix_row' then
    mrow = e
    break
  end
end
assert(mrow, 'Expected matrix row in Graph')
api.nvim_win_set_cursor(session.wins.board, { mrow.line, 0 })
require('compos.actions').on_cursor(session, 'board')
press('board', '<CR>')
assert(session.matrix_diff_id == mrow.id)
assert(pane_text('board'):find('Shipped late', 1, true))
press('board', '<CR>')
assert(session.matrix_diff_id == nil)
intel.render_graph_png = saved_render

-- 7. ALL OPS global command mode (:ComposOverview all / gA).
vim.cmd('ComposOverview all')
assert(session.tab == 'Overview' and session.all_ops == true)
assert(pane_text('board'):find('ALL OPS', 1, true) and pane_text('board'):find('Beta Jobs', 1, true))
press('board', 'gA')
assert(not session.all_ops and session.tab == 'Overview')

-- 8. Jobs workspace keeps Overview and Graph AFTER All (preserving 1..9 indices).
session:switch(g2)
assert(session.jobs == true)
assert(session.tabs[4] == 'Tasks' and session.tabs[5] == 'Agents')
assert(session.tabs[#session.tabs - 1] == 'Overview' and session.tabs[#session.tabs] == 'Graph')

-- 9. Empty chat card when workspace has 0 chats.
current_chats = {}
session:switch(g1, 'Overview')
assert(not session.chat and pane_text('detail'):find('Workspace Chat Ready', 1, true))
current_chats = { chat1, chat2 }

-- 10. Full display-width sweep across 1..273 for single and double ambiwidth.
local scratch = api.nvim_create_buf(false, true)
for _, ambi in ipairs({ 'single', 'double' }) do
  vim.o.ambiwidth = ambi
  for _, w in ipairs({ 1, 2, 3, 4, 6, 9, 12, 15, 24, 30, 40, 47, 52, 74, 91, 138, 152, 273 }) do
    -- rail with >1 group (includes ALL OPS)
    view.render(scratch, 'rail', session, w, 30)
    for _, line in ipairs(api.nvim_buf_get_lines(scratch, 0, -1, false)) do
      assert(vim.fn.strdisplaywidth(line) <= w, ('rail %s %d: %s'):format(ambi, w, line))
    end
    -- Overview
    session.tab, session.all_ops = 'Overview', false
    view.render(scratch, 'board', session, w, 30)
    for _, line in ipairs(api.nvim_buf_get_lines(scratch, 0, -1, false)) do
      assert(vim.fn.strdisplaywidth(line) <= w, ('Overview %s %d: %s'):format(ambi, w, line))
    end
    -- ALL OPS
    session.all_ops = true
    view.render(scratch, 'board', session, w, 30)
    for _, line in ipairs(api.nvim_buf_get_lines(scratch, 0, -1, false)) do
      assert(vim.fn.strdisplaywidth(line) <= w, ('ALL OPS %s %d: %s'):format(ambi, w, line))
    end
    -- empty_chat detail
    session.all_ops, session.chat = false, nil
    view.render(scratch, 'detail', session, w, 30)
    for _, line in ipairs(api.nvim_buf_get_lines(scratch, 0, -1, false)) do
      assert(vim.fn.strdisplaywidth(line) <= w, ('empty_chat %s %d: %s'):format(ambi, w, line))
    end
    -- zoom_bar statusline eval never errors
    session.zoom = 'board'
    local _ = api.nvim_eval_statusline(layout.zoom_bar(session, 'board', w), {
      maxwidth = w,
      use_winbar = true,
    })
    session.zoom = nil
  end
end
vim.o.ambiwidth = 'single'
api.nvim_buf_delete(scratch, { force = true })

-- 11. Multi-slot media.sync (hero + secondary coexist without clobbering).
if has_magick then
  local mwin_buf = api.nvim_create_buf(false, true)
  local lines = {}
  for i = 1, 24 do
    lines[i] = ''
  end
  api.nvim_buf_set_lines(mwin_buf, 0, -1, false, lines)
  local mwin = api.nvim_open_win(mwin_buf, false, { split = 'right', win = session.wins.board, width = 32 })
  local mns = api.nvim_get_namespaces()['compos.media']
  assert(media.sync(mwin, mwin_buf, {
    { slot = 'hero', path = fig1, top = 2, height = 4 },
    { slot = 'secondary', path = fig2, top = 8, height = 4 },
  }))
  wait('Both media slots should render', function()
    return #api.nvim_buf_get_extmarks(mwin_buf, mns, 0, -1, {}) == 8
  end)
  local first_marks = api.nvim_buf_get_extmarks(mwin_buf, mns, 0, -1, { details = true })
  -- Re-syncing identical slots keeps extmarks untouched.
  assert(media.sync(mwin, mwin_buf, {
    { slot = 'hero', path = fig1, top = 2, height = 4 },
    { slot = 'secondary', path = fig2, top = 8, height = 4 },
  }))
  assert(vim.deep_equal(first_marks, api.nvim_buf_get_extmarks(mwin_buf, mns, 0, -1, { details = true })))
  -- Clearing only 'secondary' keeps 'hero' (4 rows).
  media.clear(mwin, 'secondary')
  assert(#api.nvim_buf_get_extmarks(mwin_buf, mns, 0, -1, {}) == 4)
  -- Syncing empty list clears all remaining slots.
  media.sync(mwin, mwin_buf, {})
  assert(#api.nvim_buf_get_extmarks(mwin_buf, mns, 0, -1, {}) == 0)
  api.nvim_win_close(mwin, true)
  api.nvim_buf_delete(mwin_buf, { force = true })
end

-- Verify G stays native inside docked chat detail while active on board.
session:switch(g1, 'Overview')
assert(session.chat and layout.focus(session, 'detail'))
assert(vim.fn.maparg('G', 'n', false, true).callback == nil, 'G should stay native in docked chat detail')

-- Verify G stays native inside docked chat detail while active on board.
session:switch(g1, 'Overview')
assert(session.chat and layout.focus(session, 'detail'))
assert(vim.fn.maparg('G', 'n', false, true).callback == nil, 'G should stay native in docked chat detail')

-- 12. V2: Clean Workspaces rail, Day-1 artifact/image loading, Rex REX_BLOCK
-- detection, documents.resolve_helper(), HUD render lifecycle, and preview.lua.
do
  -- Clean rail omits Agents when s.config is set and renders !N workspace alert badges.
  local rtxt = pane_text('rail')
  assert(rtxt:find('WORKSPACES', 1, true) and not rtxt:find('AGENTS', 1, true), rtxt)
  assert(rtxt:find('!1', 1, true), rtxt)
  assert(rtxt:find('ALL OPS', 1, true), rtxt)

  -- documents.resolve_helper() prioritizes COMPOS_HTML_PREVIEW over fallback paths.
  local docs = require('compos.documents')
  local old_env = vim.env.COMPOS_HTML_PREVIEW
  local fake_bin = root .. '/custom-html-preview'
  assert(vim.fn.writefile({ '#!/bin/sh', 'exit 0' }, fake_bin) == 0)
  uv.fs_chmod(fake_bin, 493)
  vim.env.COMPOS_HTML_PREVIEW = fake_bin
  assert(docs.resolve_helper() == fake_bin and docs.html_available())
  vim.env.COMPOS_HTML_PREVIEW = old_env

  -- media.available() detects Rex via REX_BLOCK / REX_SESSION and Ghostty via TERM_PROGRAM.
  local saved_ui, saved_tty, saved_tp, saved_term, saved_rb, saved_rs, saved_tmux, saved_sty, saved_img =
    api.nvim_list_uis,
    uv.guess_handle,
    vim.env.TERM_PROGRAM,
    vim.env.TERM,
    vim.env.REX_BLOCK,
    vim.env.REX_SESSION,
    vim.env.TMUX,
    vim.env.STY,
    package.loaded.image
  api.nvim_list_uis = function()
    return { {} }
  end
  uv.guess_handle = function()
    return 'tty'
  end
  vim.env.TMUX, vim.env.STY, vim.env.TERM = nil, nil, 'xterm-256color'
  package.loaded.image = {
    from_file = function()
      return { render = function() end, clear = function() end }
    end,
  }
  vim.env.TERM_PROGRAM, vim.env.REX_BLOCK, vim.env.REX_SESSION = 'Apple_Terminal', 'blk_1', nil
  assert(select(2, media.available()) == 'kitty', 'REX_BLOCK should enable kitty protocol')
  vim.env.REX_BLOCK, vim.env.REX_SESSION = nil, 'ses_1'
  assert(select(2, media.available()) == 'kitty', 'REX_SESSION should enable kitty protocol')
  vim.env.REX_SESSION, vim.env.TERM_PROGRAM = nil, 'ghostty'
  assert(select(2, media.available()) == 'kitty', 'Ghostty should enable kitty protocol')
  api.nvim_list_uis, uv.guess_handle, vim.env.TERM_PROGRAM, vim.env.TERM, vim.env.REX_BLOCK, vim.env.REX_SESSION, vim.env.TMUX, vim.env.STY, package.loaded.image =
    saved_ui, saved_tty, saved_tp, saved_term, saved_rb, saved_rs, saved_tmux, saved_sty, saved_img

  -- Auto-loaded workspace files populate overview.figures and Workspace Artifacts without a report.
  local day1_img = ws2_dir .. '/diagram.png'
  if has_magick then
    assert(uv.fs_copyfile(fig1, day1_img))
  end
  session:switch(g2, 'Overview')
  if has_magick then
    local figs = require('compos.overview').figures(session)
    local found_day1 = false
    for _, fg in ipairs(figs) do
      if fg.path == day1_img then
        found_day1 = true
      end
    end
    assert(found_day1, 'Expected Day-1 workspace image in overview.figures')
    assert(pane_text('board'):find('diagram.png', 1, true), 'Expected Research Reports & Artifacts row')
  end

  -- sync_hud debounces on ALL OPS, reserves top ~58% slot='hud', and ignores stale callbacks after switch.
  local saved_ov_render = intel.render_overview_png
  local saved_ov_html = intel.overview_hud_html
  local saved_all_html = intel.all_ops_hud_html
  local hud_calls, hud_cancelled, hud_cb = 0, 0, nil
  intel.overview_hud_html = function(_, _, w, h)
    return '<html>' .. w .. 'x' .. h .. '</html>'
  end
  intel.all_ops_hud_html = function(_, _, w, h)
    return '<html>all:' .. w .. 'x' .. h .. '</html>'
  end
  intel.render_overview_png = function(_, _, w, h, done)
    hud_calls = hud_calls + 1
    assert(w >= 640 and w <= 1024 and h >= 380 and h <= 768)
    hud_cb = done
    return function()
      hud_cancelled = hud_cancelled + 1
    end
  end
  session:switch(g1, 'Overview')
  session.all_ops = true
  session:sync_graph()
  wait('Debounced render_overview_png should fire on ALL OPS', function()
    return hud_calls == 1
  end)
  -- Switch workspace cancels pending HUD render cleanly and drops stale callback.
  session:switch(g2, 'Overview')
  assert(hud_cancelled >= 1)
  hud_cb(nil, '\137PNG\r\n\26\nstale-hud')
  assert(not (session.hud_png and session.hud_png.png and session.hud_png.png:find('stale-hud')))
  -- Verify mode_match prevents flashing workspace HUD under ALL OPS.
  session.hud_png = { key = 'k', all_ops = false, png = '\137PNG\r\n\26\nfake' }
  session.all_ops = true
  local b_all = api.nvim_create_buf(false, true)
  local _, _, fig_mismatch = view.render(b_all, 'board', session, 80, 36)
  assert(fig_mismatch == nil, 'Workspace HUD must not flash under ALL OPS')
  api.nvim_buf_delete(b_all, { force = true })
  session.all_ops, session.hud_png = false, nil
  intel.render_overview_png, intel.overview_hud_html, intel.all_ops_hud_html =
    saved_ov_render, saved_ov_html, saved_all_html

  -- preview.lua targets :ComposOverview so preview.sh opens directly on the HUD.
  local preview_lua = table.concat(vim.fn.readfile('scripts/preview.lua'), '\n')
  assert(preview_lua:find('ComposOverview', 1, true), 'preview.lua must launch ComposOverview')
end

-- 13. Bare :Compos opens Overview even when default workspace is Job Applications.
tasks.list = function(cb)
  cb(nil, { { id = 'grp:jobs', name = 'Job Applications', dir = ws2_dir } })
end
compos.close()
compos.open()
assert(session.tab == 'Overview', 'Bare :Compos on Job Applications should land on Overview')
compos.jobs()
assert(session.tab == 'Pending', ':ComposJobs must still land on Pending')
tasks.list = function(cb)
  cb(nil, groups)
end

-- 14. Closing zoomed detail cleans up cleanly.
compos.focus('detail')
assert(session.zoom == 'detail')
compos.close()
assert(not session.page and session.zoom == nil)
for _, w in ipairs(api.nvim_list_wins()) do
  assert(not vim.b[api.nvim_win_get_buf(w)].compos_pane, 'Orphaned Compos window after zoomed close')
end

-- Guard chatbar header/footer escaping and NUL safety directly.
local unsafe_state = {
  group = g1,
  zoom = 'detail',
  chat_pinned = true,
  chats = { { id = 'a', title = '%{1+1}' }, { id = 'b', title = 'Two' } },
  chat = {
    id = 'a',
    title = '%{1+1}',
    model = string.rep('x', 80) .. '\0y',
    connector = 'lane\0z',
    cwd = '/tmp/a\0b',
    state = 'working',
    turns = 3,
  },
}
local hdr =
  api.nvim_eval_statusline(chatbar.header(unsafe_state, 80), { maxwidth = 80, use_winbar = true }).str
assert(hdr:find('%{1+1}', 1, true) and hdr:find('ZOOM·z', 1, true) and hdr:find('★', 1, true), hdr)
local ftr =
  api.nvim_eval_statusline(chatbar.footer(unsafe_state, 40), { maxwidth = 40, use_winbar = false }).str
assert(ftr:find('CHAT', 1, true), ftr)

assert(vim.fn.delete(root, 'rf') == 0)
print('Cockpit layout, focus zoom, persistent chat, multi-slot media and Overview tests passed')
