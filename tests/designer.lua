-- Unit, security, and live-reload integration tests for the Per-Workspace AI
-- Dashboard Designer (lua/compos/designer.lua + Overview integration).
local api, uv = vim.api, vim.uv
local compos = require('compos')
local controller = require('compos.controller')
local layout = require('compos.layout')
local cache = require('compos.cache')
local designer = require('compos.designer')
local intel = require('compos.intel')
local tasks = require('compos.tasks')
local chats = require('compos.chats')
local state = require('compos.state')
local view = require('compos.view')
local media = require('compos.media')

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
cache.backend = 'sqlite'
cache.db_path = root .. '/test-cache.sqlite'
cache.fallback_path = root .. '/test-cache.json'
cache.socket_key = 'designer-test'
cache.reset_memory()

local ws_jobs = root .. '/ws_jobs'
local ws_res = root .. '/ws_research'
local ws_meet = root .. '/ws_meetings'
local ws_sym = root .. '/ws_sym'
for _, d in ipairs({ ws_jobs, ws_res .. '/plots', ws_meet .. '/Dashboard/avatars', ws_sym .. '/Dashboard' }) do
  assert(vim.fn.mkdir(d, 'p') == 1)
end

local outside_png = root .. '/outside.png'
local plot_png = ws_res .. '/plots/loss.png'
local avatar_jpg = ws_meet .. '/Dashboard/avatars/alex.jpg'
local has_magick = vim.fn.executable('magick') == 1
local function write_bytes(path, bytes)
  local fd = assert(uv.fs_open(path, 'w', tonumber('600', 8)))
  assert(uv.fs_write(fd, bytes, 0) == #bytes)
  uv.fs_close(fd)
end

if has_magick then
  local png_res = vim.system({ 'magick', '-size', '24x24', 'xc:#62d4e8', 'png:-' }):wait()
  assert(png_res.code == 0)
  write_bytes(outside_png, png_res.stdout)
  write_bytes(plot_png, png_res.stdout)
  local jpg_res = vim.system({ 'magick', '-size', '24x24', 'xc:#72e2c2', 'jpeg:-' }):wait()
  assert(jpg_res.code == 0)
  write_bytes(avatar_jpg, jpg_res.stdout)
else
  local tiny_png = '\137PNG\r\n\26\n' .. string.rep('P', 32)
  write_bytes(outside_png, tiny_png)
  write_bytes(plot_png, tiny_png)
  write_bytes(avatar_jpg, '\255\216\255\224' .. string.rep('J', 32))
end

-- 1. inspect + read_file + symlink/traversal refusal.
assert(designer.inspect({ id = 'g', dir = ws_jobs }) == nil)
write_bytes(ws_jobs .. '/Dashboard.html', '<p>fallback</p>')
local fb = designer.inspect({ id = 'g', dir = ws_jobs })
assert(fb and fb.html_path == ws_jobs .. '/Dashboard.html' and fb.md_path == nil)
assert(vim.fn.delete(ws_jobs .. '/Dashboard.html') == 0)

assert(vim.fn.mkdir(ws_jobs .. '/Dashboard', 'p') == 1)
write_bytes(ws_jobs .. '/Dashboard/index.html', '<p>index</p>')
write_bytes(ws_jobs .. '/Dashboard/summary.md', '# Summary')
local fb2 = designer.inspect({ id = 'g', dir = ws_jobs })
assert(
  fb2
    and fb2.html_path == ws_jobs .. '/Dashboard/index.html'
    and fb2.md_path == ws_jobs .. '/Dashboard/summary.md'
)
assert(vim.fn.delete(ws_jobs .. '/Dashboard/index.html') == 0)
assert(vim.fn.delete(ws_jobs .. '/Dashboard/summary.md') == 0)

-- Symlinked dashboard.html must be refused.
local secret = root .. '/secret.html'
write_bytes(secret, '<p>secret</p>')
assert(uv.fs_symlink(secret, ws_sym .. '/Dashboard/dashboard.html'))
assert(designer.inspect({ id = 's', dir = ws_sym }) == nil)
assert(designer.read_file({ id = 's', dir = ws_sym }, ws_sym .. '/Dashboard/dashboard.html', 4096) == nil)
assert(designer.read_file({ id = 's', dir = ws_sym }, secret, 4096) == nil)

-- Bounded read & NUL stripping.
local nul_path = ws_res .. '/nul.html'
write_bytes(nul_path, '<div>A\0B</div>')
assert(designer.read_file({ id = 'r', dir = ws_res }, nul_path, 4096) == '<div>A B</div>')
assert(designer.read_file({ id = 'r', dir = ws_res }, nul_path, 4) == nil)

-- Empty file reads as ''.
local empty_path = ws_res .. '/empty.md'
write_bytes(empty_path, '')
assert(designer.read_file({ id = 'r', dir = ws_res }, empty_path, 4096) == '')

-- 2. prepare_html: CSS preamble ordering, {{img:...}} PNG/JPEG, traversal/symlink rejection, 1.92 MiB budget.
local gr = { id = 'g-res', name = 'HyperGate-WM', dir = ws_res }
local gm = { id = 'g-meet', name = 'Meetings', dir = ws_meet }
assert(uv.fs_symlink(outside_png, ws_res .. '/plots/evil_link.png'))
write_bytes(ws_res .. '/plots/fake.png', '<svg></svg>')

local raw_res = '<!doctype html><html><head><style>.custom{color:#fff}</style></head><body>'
  .. '<img src="{{img:plots/loss.png}}">'
  .. '<img src="{{img:../outside.png}}">'
  .. '<img src="{{img:/etc/passwd}}">'
  .. '<img src="{{img:https://evil.example/a.png}}">'
  .. '<img src="{{img:plots/evil_link.png}}">'
  .. '<img src="{{img:plots/fake.png}}">'
  .. '</body></html>'
local prep, meta = designer.prepare_html(gr, raw_res, 920, 640)
assert(prep and meta.embedded == 1 and meta.skipped == 5, vim.inspect(meta))
assert(prep:find('data:image/png;base64,', 1, true))
assert(prep:find('data:image/svg+xml;base64,', 1, true))
assert(not prep:find('{{img:', 1, true))
assert(prep:find('--bg: #10171c', 1, true) < prep:find('.custom{color:#fff}', 1, true))
assert(prep:find('zoom:2.0000', 1, true))

local prep_m, meta_m = designer.prepare_html(gm, '<img src="{{img:Dashboard/avatars/alex.jpg}}">', 920, 640)
assert(prep_m and meta_m.embedded == 1 and prep_m:find('data:image/jpeg;base64,', 1, true))

-- Budget guard: repeat a ~500 KiB valid PNG 4x -> total stays <= 1,920 KiB.
local big_png = '\137PNG\r\n\26\n' .. string.rep('Z', 500 * 1024)
write_bytes(ws_res .. '/plots/big.png', big_png)
local repeated = string.rep('<img src="{{img:plots/big.png}}">', 4)
local prep_b, meta_b = designer.prepare_html(gr, repeated, 920, 640)
assert(
  prep_b and #prep_b <= designer.max_html_stdin,
  ('exceeded budget: %d'):format(prep_b and #prep_b or -1)
)
assert(meta_b.embedded == 2 and meta_b.skipped == 2, vim.inspect(meta_b))

-- 3. render_png: 5-arg #10171c, SQLite cache hit (0 spawns), exit-2 4-arg fallback.
local fake_helper = root .. '/fake-helper'
local log_file = root .. '/helper-args.log'
write_bytes(fake_helper, table.concat({
  '#!/bin/sh',
  'echo "$#" "$4" >> ' .. vim.fn.shellescape(log_file),
  'cat > /dev/null',
  'printf "\\211PNG\\r\\n\\032\\nFAKEPNG"',
  'printf "2\\n" >&2',
}, '\n') .. '\n')
uv.fs_chmod(fake_helper, tonumber('755', 8))
local saved_helper = intel.helper
intel.helper = fake_helper

local r1_err, r1_res
designer.render_png(gr, '<div class="dash">v1</div>', 920, 640, 1, function(err, res)
  r1_err, r1_res = err, res
end)
assert(vim.wait(3000, function()
  return r1_res ~= nil or r1_err ~= nil
end, 10))
assert(not r1_err and r1_res.pages == 2 and r1_res.cached == false)
local log_lines = vim.fn.readfile(log_file)
assert(#log_lines == 1 and log_lines[1] == '4 #10171c', vim.inspect(log_lines))

-- Wait briefly for async cache.put_render, then verify cache hit makes 0 extra spawns.
assert(vim.wait(3000, function()
  local hit_err, hit_res
  designer.render_png(gr, '<div class="dash">v1</div>', 920, 640, 1, function(err, res)
    hit_err, hit_res = err, res
  end)
  vim.wait(200, function()
    return hit_res ~= nil or hit_err ~= nil
  end, 10)
  return hit_res and hit_res.cached == true
end, 20))
assert(#vim.fn.readfile(log_file) == 1, 'Cache hit must not spawn helper again')

-- Exit-2 fallback retries once with 3 args (4 argv incl binary).
local old_helper = root .. '/old-helper'
local old_log = root .. '/old-args.log'
write_bytes(old_helper, table.concat({
  '#!/bin/sh',
  'echo "$#" >> ' .. vim.fn.shellescape(old_log),
  'cat > /dev/null',
  'if [ "$#" -eq 4 ]; then exit 2; fi',
  'printf "\\211PNG\\r\\n\\032\\nFALLBACK"',
  'printf "1\\n" >&2',
}, '\n') .. '\n')
uv.fs_chmod(old_helper, tonumber('755', 8))
intel.helper = old_helper
local fb_res
designer.render_png(gr, '<div class="dash">fallback-test</div>', 920, 640, 1, function(err, res)
  assert(not err, tostring(err))
  fb_res = res
end)
assert(vim.wait(3000, function()
  return fb_res ~= nil
end, 10))
assert(fb_res.png:find('FALLBACK', 1, true))
assert(vim.deep_equal(vim.fn.readfile(old_log), { '4', '3' }))

-- 4. extract_links: HTML <a>, Markdown, bare URLs, dedup, domain labels, rejects unsafe schemes.
write_bytes(ws_meet .. '/Dashboard/dashboard.html', '<p>ok</p>')
write_bytes(ws_meet .. '/Dashboard/dashboard.md', '# Meet')
local links = designer.extract_links(
  gm,
  '<a href="https://linkedin.com/in/alex-chen">LinkedIn · Alex</a>'
    .. "<a href='https://github.com/alex'></a>"
    .. '<a href="http://insecure.example">no</a>'
    .. '<a href="javascript:alert(1)">xss</a>'
    .. ' https://x.com/alex.',
  '[Personal Site](https://alex.dev) and https://linkedin.com/in/alex-chen'
)
local by_url = {}
for _, l in ipairs(links) do
  if l.url then
    by_url[l.url] = l.title
  end
end
assert(by_url['https://linkedin.com/in/alex-chen'] == 'LinkedIn · Alex')
assert(by_url['https://github.com/alex'] == 'GitHub')
assert(by_url['https://x.com/alex'] == 'X / Twitter')
assert(by_url['https://alex.dev'] == 'Personal Site')
assert(not by_url['http://insecure.example'] and not by_url['javascript:alert(1)'])
local has_browser, has_md = false, false
for _, l in ipairs(links) do
  if l.title == 'Open dashboard in browser' and l.path == ws_meet .. '/Dashboard/dashboard.html' then
    has_browser = true
  elseif l.title == 'Edit Markdown summary' and l.path == ws_meet .. '/Dashboard/dashboard.md' then
    has_md = true
  end
end
assert(has_browser and has_md)

-- 5. find_chat + domain-tailored design prompts + incremental delta brief.
local c_other = { id = 'c1', title = 'Random agent', state = 'working' }
local c_comp =
  { id = 'c2', title = 'Agent X', state = 'idle', companion = ws_meet .. '/Dashboard/dashboard.md' }
local c_named = { id = 'c3', title = 'Dashboard Designer', state = 'idle' }
assert(designer.find_chat({ c_other, c_comp }).id == 'c2')
assert(designer.find_chat({ c_other, c_comp, c_named }).id == 'c3')
assert(designer.find_chat({ c_other }) == nil)

local p_jobs =
  designer.design_prompt({ group = { id = 'gj', name = 'Job Applications', dir = ws_jobs }, jobs = true })
assert(p_jobs:find('expected comp', 1, true) and p_jobs:find('interview questions', 1, true))
assert(p_jobs:find('Dashboard/dashboard.md', 1, true))

local p_res = designer.design_prompt({ group = { id = 'gr', name = 'HyperGate-WM', dir = ws_res } })
assert(p_res:find('Hypotheses', 1, true) and p_res:find('Acceptance confidence', 1, true))
assert(p_res:find('conferences', 1, true) and p_res:find('pros & cons', 1, true))

local p_meet = designer.design_prompt({
  group = { id = 'gm', name = 'Meetings', dir = ws_meet },
  meetings = { agenda = {} },
})
assert(p_meet:find('profile picture', 1, true) and p_meet:find('LinkedIn', 1, true))
assert(p_meet:find('talking points', 1, true))
assert(not p_meet:find('sqlite-open!', 1, true) and p_meet:find('M-x questions', 1, true))
assert(p_meet:find('Write **ONLY** inside this workspace', 1, true))

-- Folderless workspace (dir == '', home == ws_home) resolves dashboards, images, links, export & prompt.
local ws_home = root .. '/ws_home'
assert(vim.fn.mkdir(ws_home .. '/Dashboard', 'p') == 1)
write_bytes(
  ws_home .. '/Dashboard/dashboard.html',
  '<div class="dash"><img src="{{img:Dashboard/avatar.png}}"></div>'
)
write_bytes(ws_home .. '/Dashboard/dashboard.md', '# Practice Summary')
if has_magick then
  local png_res = vim.system({ 'magick', '-size', '16x16', 'xc:#72e2c2', 'png:-' }):wait()
  assert(png_res.code == 0)
  write_bytes(ws_home .. '/Dashboard/avatar.png', png_res.stdout)
else
  write_bytes(ws_home .. '/Dashboard/avatar.png', '\137PNG\r\n\26\n' .. string.rep('H', 32))
end
local g_home = { id = 'grp:prc', name = 'practice', dir = '', home = ws_home }
local hi = designer.inspect(g_home)
assert(
  hi
    and hi.html_path == ws_home .. '/Dashboard/dashboard.html'
    and hi.md_path == ws_home .. '/Dashboard/dashboard.md'
)
local h_html = designer.read_file(g_home, hi.html_path, 4096)
assert(h_html and h_html:find('Practice', 1, true) == nil)
assert(designer.read_file(g_home, secret, 4096) == nil)
local h_prep, h_meta = designer.prepare_html(g_home, h_html, 920, 640)
assert(h_prep and h_meta.embedded == 1 and h_meta.skipped == 0)
assert(
  designer.base_css:find('white-space: nowrap;', 1, true)
    and designer.base_css:find('.table td.mint', 1, true)
)
local ov = require('compos.overview')
assert(ov.dashboard_height(10) == 8 and ov.dashboard_height(36) == 32)
assert(
  cache.export_workspace_cache(g_home, { group = g_home, tasks = {} }) == ws_home .. '/Dashboard/cache.json'
)
local p_home = designer.design_prompt({ group = g_home })
assert(p_home:find(ws_home, 1, true) and not p_home:find('sqlite-open!', 1, true))
-- When both dir and home exist, dir wins while home remains a fallback for missing files.
local g_both = { id = 'grp:both', name = 'both', dir = ws_jobs, home = ws_home }
local bi = designer.inspect(g_both)
assert(bi and bi.html_path == ws_home .. '/Dashboard/dashboard.html' and bi.root == ws_home)

-- Incremental delta brief appears when prior snapshot exists in cache.
local g_jobs = { id = 'grp:jobs', name = 'Job Applications', dir = ws_jobs }
local snap0 = cache.snapshot({ group = g_jobs, tasks = { { id = 'j1', title = 'Old Co', state = 'todo' } } })
cache.put_dashboard({
  group_id = g_jobs.id,
  group_name = g_jobs.name,
  source_fingerprint = cache.fingerprint(snap0),
  snapshot = snap0,
  html_sha256 = 'sha0',
  designed_at = 1700000000,
})
local p_delta = designer.design_prompt({
  group = g_jobs,
  jobs = true,
  tasks = {
    { id = 'j1', title = 'Old Co', state = 'review' },
    { id = 'j2', title = 'New Co', state = 'todo' },
  },
}, true)
assert(p_delta:find('INCREMENTAL DELTA BRIEF', 1, true) and p_delta:find('New Co', 1, true), p_delta)

-- 6. End-to-end Overview UI integration (launcher -> gD -> live auto-reload -> [p/]p -> P -> gx -> e).
local all_groups = { g_jobs, gm }
local cur_tasks = { { id = 'j1', title = 'Old Co', state = 'todo', project = 'applications' } }
local cur_chats = { c_other, c_named }
local sent_msgs = {}
local chat_reads = 0
tasks.list = function(cb)
  cb(nil, all_groups)
end
tasks.list_tasks = function(_, cb)
  cb(nil, cur_tasks, {}, {})
end
chats.list = function(_, cb)
  cb(nil, cur_chats)
end
chats.read = function(_, id, cb)
  chat_reads = chat_reads + 1
  cb(
    nil,
    { id = id, title = 'Dashboard Designer', state = 'working', text = 'read ' .. chat_reads, turns = 1 }
  )
end
chats.send = function(gid, id, text, opts, cb)
  sent_msgs[#sent_msgs + 1] = { gid = gid, id = id, text = text, opts = opts }
  cb(nil, { id = id or 'c3', title = opts.title, delivery = 'accepted' })
end

-- Stub media.available() so headless tests exercise the full reserved dashboard slot.
local orig_media_avail = media.available
media.available = function()
  return true, 'kitty'
end

intel.helper = fake_helper
vim.cmd('runtime plugin/compos.lua')
local session
local orig_new = controller.new
controller.new = function(cfg)
  session = orig_new(cfg)
  return session
end
compos.setup({ refresh_ms = 60000, chat_ms = 60000, inbox = false, question_notifications = false })
controller.new = orig_new

local function press(pane, key)
  assert(layout.focus(session, pane))
  local m = vim.fn.maparg(key, 'n', false, true)
  assert(m.callback, 'Missing map ' .. key .. ' in ' .. pane)
  m.callback()
  vim.cmd('stopinsert')
end

local function pane_text(pane)
  return table.concat(api.nvim_buf_get_lines(session.buffers[pane], 0, -1, false), '\n')
end

vim.o.columns, vim.o.lines = 180, 44
compos.open('Job Applications', 'Overview')
assert(session.tab == 'Overview')
-- Auto-docks Dashboard Designer even though c_other is working!
assert(session.chat and session.chat.id == 'c3', 'Expected Dashboard Designer to auto-dock')
-- Pre-design Overview shows AI Dashboard Designer launcher (no node-edge graph HUD).
assert(pane_text('board'):find('AI DASHBOARD DESIGNER', 1, true))
assert(not session.hud_png)

-- Pressing gD launches composer targeting Dashboard Designer and exports cache.json.
press('board', 'gD')
assert(session.composing and session.compose.id == 'c3')
assert(pane_text('composer'):find('Domain Checklist', 1, true))
assert(uv.fs_stat(ws_jobs .. '/Dashboard/cache.json'))
-- Sending keeps user on Overview with Dashboard Designer docked.
press('composer', '<C-s>')
assert(#sent_msgs == 1 and sent_msgs[1].id == 'c3' and session.tab == 'Overview')

-- Write Dashboard/dashboard.md (+ optional dashboard.html) and trigger live reload via tick()!
-- Native interactive Markdown is now the DEFAULT on Overview (scrollable, foldable, clickable).
write_bytes(
  ws_jobs .. '/Dashboard/dashboard.html',
  '<div class="dash"><h1>Jobs v1</h1><a href="https://acme.example/job">Acme</a></div>'
)
write_bytes(ws_jobs .. '/Dashboard/dashboard.md', table.concat({
  '# Jobs Summary',
  '',
  '> [!WARNING] Verify GitLab before reapplying.',
  '',
  '- **36** Roles tracked',
  '- **5** Receipts confirmed',
  '',
  '## Pipeline',
  '',
  '| Company | Comp | Status |',
  '| --- | --- | --- |',
  '| [Acme Robotics](https://acme.example/job) | $200k | Receipt confirmed |',
  '| Beta Labs | $180k | Review |',
  '',
  '## Visuals',
  '',
  '127 / 180 verified · 70.6%',
  '',
  '## Notes',
  '',
  '- Follow up with [Beta Labs](https://beta.example/careers)',
}, '\n') .. '\n')
session:tick()
assert(session.dash_info and session.dash_staleness.status == 'fresh')
assert(require('compos.overview').is_markdown_mode(session), 'Native Markdown must be default')
local md_board = pane_text('board')
assert(md_board:find('AI DASHBOARD', 1, true), md_board)
assert(md_board:find('PIPELINE', 1, true) and md_board:find('Acme Robotics', 1, true), md_board)
assert(md_board:find('36 Roles tracked', 1, true) and md_board:find('70.6%', 1, true), md_board)

-- Smooth line-by-line scrolling (j / k / G / gg) and section jumping ([[ / ]]).
api.nvim_win_set_cursor(session.wins.board, { 1, 0 })
press('board', 'j')
assert(api.nvim_win_get_cursor(session.wins.board)[1] == 2, 'j must scroll line by line')
press('board', 'G')
assert(api.nvim_win_get_cursor(session.wins.board)[1] == api.nvim_buf_line_count(session.buffers.board))
press('board', 'gg')
assert(api.nvim_win_get_cursor(session.wins.board)[1] == 1)
press('board', ']]')
local sec1_line = api.nvim_win_get_cursor(session.wins.board)[1]
assert(
  api.nvim_buf_get_lines(session.buffers.board, sec1_line - 1, sec1_line, false)[1]:find('PIPELINE', 1, true)
)
press('board', ']]')
local sec2_line = api.nvim_win_get_cursor(session.wins.board)[1]
assert(sec2_line > sec1_line)
press('board', '[[')
assert(api.nvim_win_get_cursor(session.wins.board)[1] == sec1_line)

-- Folding section with Enter / za and zM / zR.
press('board', '<CR>')
assert(not pane_text('board'):find('Acme Robotics', 1, true), 'Section should collapse on Enter')
press('board', 'za')
assert(pane_text('board'):find('Acme Robotics', 1, true), 'Section should expand on za')
press('board', 'zM')
assert(not pane_text('board'):find('Beta Labs', 1, true), 'zM collapses all sections')
press('board', 'zR')
assert(pane_text('board'):find('Beta Labs', 1, true), 'zR expands all sections')

-- Adding a task flips staleness to STALE·1.
cur_tasks[#cur_tasks + 1] = { id = 'j2', title = 'New Role', state = 'todo', project = 'applications' }
session:refresh(true)
assert(session.dash_staleness and session.dash_staleness.status == 'stale')
assert(pane_text('board'):find('STALE·1', 1, true), pane_text('board'))

-- / filters sections in native Markdown mode.
session.filter = 'beta'
session:draw('board')
assert(pane_text('board'):find('Beta Labs', 1, true) and not pane_text('board'):find('70.6%', 1, true))
session.filter = ''
session:draw('board')

-- P still toggles optional HTML PNG preview + [p / ]p paging when dashboard.html exists!
press('board', 'P')
assert(not require('compos.overview').is_markdown_mode(session))
assert(vim.wait(3000, function()
  return session.dash_png ~= nil and session.dash_pages == 2
end, 15))
assert(pane_text('board'):find('Page 1/2', 1, true), pane_text('board'))
press('board', ']p')
assert(session.dash_page == 2)
assert(vim.wait(3000, function()
  return session.dash_png and session.dash_png.page == 2
end, 15))
press('board', '[p')
assert(session.dash_page == 1)
press('board', 'P')
assert(require('compos.overview').is_markdown_mode(session))

-- Context-aware gx: on a non-link line opens full link picker; on a link line opens directly.
api.nvim_win_set_cursor(session.wins.board, { 1, 0 })
local picked_items
local orig_select = vim.ui.select
vim.ui.select = function(items, _, cb)
  picked_items = items
  cb(nil)
end
press('board', 'gx')
vim.ui.select = orig_select
assert(picked_items and picked_items[1] and picked_items[1].url == 'https://acme.example/job')

-- e opens Dashboard/dashboard.md in a tab (mocking clean buffer check in Compos).
local rpc = require('compos.rpc')
local saved_rpc = rpc.request
rpc.request = function(_, cb)
  cb(nil, false)
end
local tabs_before = vim.fn.tabpagenr('$')
press('board', 'e')
rpc.request = saved_rpc
assert(vim.fn.tabpagenr('$') == tabs_before + 1)
assert(vim.fn.expand('%:p') == ws_jobs .. '/Dashboard/dashboard.md')
vim.cmd('tabclose')

-- Live reload on Dashboard/dashboard.md update during tick() (pure Markdown history too!).
uv.sleep(20)
write_bytes(ws_jobs .. '/Dashboard/dashboard.md', '# Jobs v2 live\n\n## Status\n\n- Updated live!\n')
session:tick()
assert(session.dash_md and session.dash_md:find('Updated live!', 1, true))
assert(pane_text('board'):find('Updated live!', 1, true))
assert(#cache.list_history(g_jobs.id) >= 2)

-- Display-width sweep across 1..273 for single and double ambiwidth.
local scratch = api.nvim_create_buf(false, true)
for _, ambi in ipairs({ 'single', 'double' }) do
  vim.o.ambiwidth = ambi
  for _, w in ipairs({ 1, 2, 4, 9, 15, 24, 30, 48, 74, 96, 138, 273 }) do
    session.tab, session.all_ops, session.dash_text_mode = 'Overview', false, false
    view.render(scratch, 'board', session, w, 30)
    for _, line in ipairs(api.nvim_buf_get_lines(scratch, 0, -1, false)) do
      assert(vim.fn.strdisplaywidth(line) <= w, ('dash visual %s %d: %s'):format(ambi, w, line))
    end
    session.dash_text_mode = true
    view.render(scratch, 'board', session, w, 30)
    for _, line in ipairs(api.nvim_buf_get_lines(scratch, 0, -1, false)) do
      assert(vim.fn.strdisplaywidth(line) <= w, ('dash text %s %d: %s'):format(ambi, w, line))
    end
    session.dash_text_mode = false
    local saved_info = session.dash_info
    session.dash_info = nil
    view.render(scratch, 'board', session, w, 30)
    for _, line in ipairs(api.nvim_buf_get_lines(scratch, 0, -1, false)) do
      assert(vim.fn.strdisplaywidth(line) <= w, ('launcher %s %d: %s'):format(ambi, w, line))
    end
    session.dash_info = saved_info
    view.render(scratch, 'rail', session, w, 30)
    for _, line in ipairs(api.nvim_buf_get_lines(scratch, 0, -1, false)) do
      assert(vim.fn.strdisplaywidth(line) <= w, ('rail %s %d: %s'):format(ambi, w, line))
    end
  end
end
vim.o.ambiwidth = 'single'
api.nvim_buf_delete(scratch, { force = true })

compos.close()
media.available = orig_media_avail
intel.helper = saved_helper
cache.backend, cache.db_path, cache.fallback_path, cache.socket_key = nil, nil, nil, nil
cache.reset_memory()
assert(vim.fn.delete(root, 'rf') == 0)
print('AI Dashboard Designer tests passed')
