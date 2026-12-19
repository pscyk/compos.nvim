-- Unit tests for pure Lua intelligence aggregator, offline Palantir SVG
-- generator, async render cancellation, hover dossiers, and Graph view.
local uv = vim.uv
local intel = require('compos.intel')
local intel_view = require('compos.intel_view')
local view_text = require('compos.view_text')

local snapshot = {
  groups = {
    { id = 'grp:1', name = 'Research Ops' },
    { id = 'grp:2', name = 'Meetings' },
  },
  reports = {
    {
      id = 'r1.report.json',
      title = 'Acme Latency <script>alert(1)</script> %% %s',
      topic = 'Systems',
      updated = '2026-12-10',
      summary = 'Investigating Acme Claims',
      sources = {
        { title = 'Bench "A" & B', url = 'https://acme.io/bench' },
        { title = 'Tracker', url = 'https://example.org/issue' },
      },
      entities = {
        {
          name = 'Alice Researcher',
          kind = 'person',
          org = 'Acme Inc.',
          summary = 'Published benchmarks\0 with notes.',
          links = { { title = 'Profile', url = 'https://acme.io/alice' } },
        },
        {
          name = 'Acme',
          kind = 'org',
          summary = 'Target organization.',
          links = { { title = 'Site', url = 'https://acme.io' } },
        },
        {
          name = 'Bob',
          kind = 'person',
          summary = 'Short single-word name should not falsely bridge.',
        },
      },
      claims = {
        {
          id = 'c1',
          text = 'Latency fell 40% at Acme',
          confidence = 0.85,
          status = 'verified',
          sources = { 1 },
        },
        {
          id = 'c2',
          text = 'Zero regressions across devices',
          confidence = 0.25,
          status = 'disputed',
          sources = { 1, 2 },
          counter = 'Issue #99 shows 3x tail spike',
        },
      },
      timeline = {
        { date = '2026-11-01', event = 'v2 released', source = 'Blog' },
        { date = '2026-09-15', event = 'v1 baseline', source = 'Paper' },
      },
      matrix = {
        sources = { 'Bench', 'Tracker' },
        rows = {
          {
            claim = 'Zero regressions',
            cells = { 'yes', 'no' },
            diff = {
              left_title = 'Bench',
              left_quote = 'No regressions observed.',
              right_title = 'Tracker',
              right_quote = 'Tail latency spiked 3x on arm64.',
            },
          },
        },
      },
    },
    {
      id = 'r2.report.json',
      title = 'Follow-up Check',
      summary = 'Re-evaluating regressions',
      claims = {
        {
          id = 'c1',
          text = 'Latency fell 40% at Acme',
          confidence = 0.30,
          status = 'disputed',
          sources = {},
        },
      },
    },
  },
  tasks = {
    {
      id = 't1',
      title = 'Prepare Acme interview prep',
      project = 'applications',
      state = 'todo',
      assignee = 'chat:1',
    },
    { id = 't2', title = 'Meet Bob later', project = 'notes', state = 'todo' },
  },
  chats = {
    { id = 'chat:1', title = 'Ops Agent', state = 'working', task_id = 't1' },
  },
  inbox_rows = {
    { id = 't1', kind = 'blocked', group = 'grp:1', title = 'Need review' },
  },
  meetings = {
    agenda = {
      {
        id = 'ev1',
        title = 'Acme Architecture Sync',
        start = 1766100000,
        finish = 1766103600,
        attendees = {
          { name = 'alice researcher', email = 'alice@acme.io', organization = 'Acme LLC' },
        },
      },
    },
    people = {
      {
        person = 'p1',
        title = 'Carol Example',
        profile = { name = 'Carol Example', organization = 'Other Corp' },
        links = { { title = 'GitHub', url = 'https://github.com/carol' } },
      },
    },
  },
}

-- 1. Build + determinism.
local idx1 = intel.build(snapshot)
local idx2 = intel.build(snapshot)
assert(vim.deep_equal(idx1.stats, idx2.stats))
assert(#idx1.edges == #idx2.edges and #idx1.bridges == #idx2.bridges)
for i = 1, #idx1.edges do
  assert(vim.deep_equal(idx1.edges[i], idx2.edges[i]), 'Edges must be deterministic')
end

-- Timeline sorted chronologically.
assert(
  #idx1.timeline == 2 and idx1.timeline[1].date == '2026-09-15' and idx1.timeline[2].date == '2026-11-01'
)

-- Contradictions detected (disputed claim + cross-report status conflict + matrix diff).
assert(#idx1.contradictions >= 3, 'Expected >= 3 contradictions, got ' .. #idx1.contradictions)
local has_contradicts_edge = false
for _, e in ipairs(idx1.edges) do
  if e.type == 'CONTRADICTS' and e.conflict then
    has_contradicts_edge = true
  end
end
assert(has_contradicts_edge, 'Expected CONTRADICTS edge')

-- Bridges detected across Research <-> Meetings and Research <-> Tasks.
assert(#idx1.bridges >= 2, 'Expected >= 2 bridges, got ' .. vim.inspect(idx1.bridges))
local saw_alice_bridge, saw_acme_task_bridge, saw_bob_bridge = false, false, false
for _, b in ipairs(idx1.bridges) do
  if b.label:lower():find('alice researcher', 1, true) then
    saw_alice_bridge = true
  end
  if b.label:lower():find('acme', 1, true) and vim.tbl_contains(b.surfaces, 'tasks') then
    saw_acme_task_bridge = true
  end
  if b.label:lower():find('bob', 1, true) then
    saw_bob_bridge = true
  end
  assert(idx1.by_id[b.id] == b, 'Bridge must be resolvable via by_id')
end
assert(saw_alice_bridge, 'Expected Research <-> Meetings bridge for Alice Researcher')
assert(saw_acme_task_bridge, 'Expected Research <-> Tasks bridge for Acme')
assert(not saw_bob_bridge, 'Short single-word person name must not bridge')

-- 2. SVG / HTML security & styling invariants.
local html = intel.graph_html(idx1, idx1.bridges[1].id, 960, 540)
assert(not html:lower():find('<script', 1, true), 'SVG HTML must never contain <script>')
assert(not html:lower():find('http://', 1, true), 'SVG HTML must never contain http://')
assert(not html:lower():find('https://', 1, true), 'SVG HTML must never contain https://')
assert(not html:lower():find('javascript:', 1, true), 'SVG HTML must never contain javascript:')
assert(html:find("default%-src 'none'"), 'CSP meta header missing')
assert(html:find('-webkit-print-color-adjust:exact', 1, true), 'Print color adjust missing')
assert(html:find('<rect width="960" height="540" fill="#10171c"/>', 1, true), 'Obsidian canvas rect missing')
assert(html:find('CONTRADICTS', 1, true), 'CONTRADICTS label missing')
assert(html:find('#eda0aa', 1, true), 'Crimson conflict color missing')
assert(html:find('#f3c873', 1, true), 'Bridge gold color missing')
assert(html:find('&lt;script', 1, true), 'Untrusted <script> text must be XML-escaped')
assert(intel.xml_escape('<script>alert(1)</script>') == '&lt;script&gt;alert(1)&lt;/script&gt;')
assert(not html:find('\0', 1, true), 'NUL bytes must not appear in SVG HTML')

-- Cap rendered nodes at <= M.max_nodes even for large graphs.
local big = { reports = { { id = 'big.report.json', title = 'Big', entities = {}, claims = {} } } }
for i = 1, 45 do
  big.reports[1].entities[i] = { name = 'Node Number ' .. i, kind = 'topic' }
end
local big_idx = intel.build(big)
local big_html = intel.graph_html(big_idx, nil, 800, 500)
local _, label_count = big_html:gsub('letter%-spacing="0%.6"', '')
assert(label_count <= intel.max_nodes, 'Rendered nodes exceeded cap: ' .. label_count)
assert(big_html:find('<path d="M', 1, true), 'Expected curved Bezier edges')
assert(not big_html:find('radialGradient', 1, true), 'Avoid WebKit PDF opaque radialGradient bug')
assert(
  big_html:find('#1f4243', 1, true) or big_html:find('#47232c', 1, true),
  'Expected concentric focus reticle'
)

-- Empty graph renders cleanly.
local empty_html = intel.graph_html(intel.build({}), nil, 640, 360)
assert(empty_html:find('NO ENTITIES INDEXED', 1, true))

-- 3. render_graph_png: unavailable fallback + mock helper + cancel guard.
local orig_helper = intel.helper
intel.helper = '/nonexistent/compos-html-preview'
local done_err
intel.render_graph_png(idx1, nil, 640, 360, function(err)
  done_err = err
end)
assert(vim.wait(1000, function()
  return done_err ~= nil
end))
assert(done_err == 'unavailable', 'Expected unavailable, got ' .. tostring(done_err))

-- Mock executable helper returning synthetic PNG bytes.
local tmp = assert(uv.fs_mkdtemp(vim.fn.tempname() .. '.XXXXXX'))
local fake = tmp .. '/fake-preview'
local script = table.concat({
  '#!/bin/sh',
  'cat >/dev/null',
  'printf "\\211PNG\\r\\n\\032\\nfakebytes"',
  'printf "1\\n" >&2',
}, '\n')
local fd = assert(uv.fs_open(fake, 'w', 493)) -- 0755
uv.fs_write(fd, script, 0)
uv.fs_close(fd)
intel.helper = fake

local got_err, got_png
intel.render_graph_png(idx1, nil, 640, 360, function(err, png)
  got_err, got_png = err, png
end)
assert(vim.wait(5000, function()
  return got_png ~= nil or got_err ~= nil
end))
assert(not got_err and vim.startswith(got_png, '\137PNG\r\n\26\n'))

-- Cancel suppresses callback.
local cancelled_fired = false
local cancel = intel.render_graph_png(idx1, nil, 640, 360, function()
  cancelled_fired = true
end)
cancel()
vim.wait(150, function()
  return false
end)
assert(not cancelled_fired, 'Cancelled render must not invoke callback')
intel.helper = orig_helper
assert(vim.fn.delete(tmp, 'rf') == 0)

-- 4. hover_lines for entity, claim, bridge, and missing id.
local ent_lines, ent_title = intel.hover_lines(idx1, 'ent:person:alice researcher')
assert(ent_title:find('Alice Researcher', 1, true))
assert(table.concat(ent_lines, '\n'):find('Relations', 1, true))

local clm_lines, clm_title = intel.hover_lines(idx1, 'claim:r1.report.json#c2')
assert(clm_title == 'Claim')
assert(table.concat(clm_lines, '\n'):find('DISPUTED', 1, true))
assert(table.concat(clm_lines, '\n'):find('Counter-evidence', 1, true))

-- Verifier regression checks: entity_id normalization, NODES X/Y denominator, deduped bridge label.
local punct_idx = intel.build({
  reports = {
    {
      id = 'p.report.json',
      title = 'Punctuation',
      entities = { { name = 'Acme, Inc.', kind = 'org' } },
      claims = {
        { id = 'c1', text = 'C1', status = 'verified' },
        { id = 'c2', text = 'C2', status = 'disputed', counter = 'No' },
      },
    },
  },
})
assert(punct_idx.by_id[intel.entity_id('org', 'Acme, Inc.')] ~= nil)
local p_html = intel.graph_html(punct_idx, nil, 640, 360)
local shown_n, total_n = p_html:match('NODES (%d+)/(%d+)')
assert(
  shown_n and total_n and tonumber(shown_n) <= tonumber(total_n),
  'NODES X/Y invalid: ' .. tostring(shown_n) .. '/' .. tostring(total_n)
)
for _, b in ipairs(idx1.bridges) do
  local a, bn = idx1.by_id[b.a], idx1.by_id[b.b]
  if a and bn and a.name:lower() == bn.name:lower() then
    assert(not b.label:find('⟁', 1, true), 'Identical-name bridge label must not repeat ⟁: ' .. b.label)
  end
end

local br_lines, br_title = intel.hover_lines(idx1, idx1.bridges[1].id)
assert(br_title:find('⟁', 1, true))
assert(table.concat(br_lines, '\n'):find('BRIDGE', 1, true))

local miss_lines = intel.hover_lines(idx1, 'does-not-exist')
assert(miss_lines[1] == 'Nothing selected.')

-- 5. intel_view.board rendering: Unicode fallback, PNG figure slot, matrix diff, width sweep.
local media = require('compos.media')
local orig_avail = media.available
media.available = function()
  return true, 'blocks'
end

local fake_png = '\137PNG\r\n\26\n' .. string.rep('\0', 16)
-- Verify v2 Day-1 workspace mining, companion/linked edges, Retina sizing, helper lookup,
-- safe_data_uri bounds, overview_hud_html (Jobs + Research embedded image), and all_ops_hud_html.
local v2_dir = assert(uv.fs_mkdtemp(vim.fn.tempname() .. '.XXXXXX'))
local v2_root = assert(uv.fs_realpath(v2_dir))
local v2_group = { id = 'grp:jobs', name = 'Job Applications', dir = v2_root }
local img_path = v2_root .. '/chart.png'
do
  local fd_i = assert(uv.fs_open(img_path, 'w', 384))
  uv.fs_write(fd_i, fake_png, 0)
  uv.fs_close(fd_i)
end
local outside_png = v2_root .. '-outside.png'
do
  local fd_o = assert(uv.fs_open(outside_png, 'w', 384))
  uv.fs_write(fd_o, fake_png, 0)
  uv.fs_close(fd_o)
end
local sym_png = v2_root .. '/sym.png'
uv.fs_symlink(outside_png, sym_png)
local bad_magic = v2_root .. '/fake.png'
do
  local fd_b = assert(uv.fs_open(bad_magic, 'w', 384))
  uv.fs_write(fd_b, 'not-a-real-png', 0)
  uv.fs_close(fd_b)
end

-- Helper resolution honors override + COMPOS_HTML_PREVIEW env, AND falls through
-- when COMPOS_HTML_PREVIEW is nil (no ipairs nil-hole truncation!).
local orig_env = vim.env.COMPOS_HTML_PREVIEW
local orig_xdg_data = vim.env.XDG_DATA_HOME
local orig_xdg_cache = vim.env.XDG_CACHE_HOME
local h_tmp = assert(uv.fs_mkdtemp(vim.fn.tempname() .. '.XXXXXX'))
local h_fake = h_tmp .. '/hp'
do
  local fd_h = assert(uv.fs_open(h_fake, 'w', 493))
  uv.fs_write(fd_h, '#!/bin/sh\ncat >/dev/null\nprintf "\\211PNG\\r\\n\\032\\nok"\n', 0)
  uv.fs_close(fd_h)
end
intel.helper = intel.default_helper
vim.env.COMPOS_HTML_PREVIEW = h_fake
assert(intel.resolve_helper() == h_fake)
-- Regression: when COMPOS_HTML_PREVIEW is nil, XDG_DATA_HOME / XDG_CACHE_HOME still resolve.
local xdg_data_dir = h_tmp .. '/data/compos.nvim/current/lua/compos/support'
vim.fn.mkdir(xdg_data_dir, 'p')
local h_installed = xdg_data_dir .. '/html-preview'
do
  local fd_i = assert(uv.fs_open(h_installed, 'w', 493))
  uv.fs_write(fd_i, '#!/bin/sh\nexit 0\n', 0)
  uv.fs_close(fd_i)
end
vim.env.COMPOS_HTML_PREVIEW = nil
vim.env.XDG_DATA_HOME = h_tmp .. '/data'
vim.env.XDG_CACHE_HOME = h_tmp .. '/empty-cache'
local resolved_when_nil_env = intel.resolve_helper()
assert(
  resolved_when_nil_env == intel.default_helper or resolved_when_nil_env == h_installed,
  'resolve_helper must not stop on nil COMPOS_HTML_PREVIEW'
)
vim.env.COMPOS_HTML_PREVIEW = orig_env
vim.env.XDG_DATA_HOME = orig_xdg_data
vim.env.XDG_CACHE_HOME = orig_xdg_cache

-- Retina 2x stays inside html-preview's 4,194,304 px budget even for huge viewports.
local _, _, rpx_w, rpx_h = intel.retina_size(960, 540)
assert(rpx_w == 1920 and rpx_h == 1080)
local _, _, huge_w, huge_h = intel.retina_size(1600, 1200)
assert(huge_w * huge_h <= 4194304, 'Retina clamp exceeded html-preview limit')

-- safe_data_uri accepts contained valid PNG, rejects traversal/symlink/bad magic.
local orig_check = require('compos.media').check
require('compos.media').check = function()
  return true
end
local ok_uri = intel.safe_data_uri(v2_group, img_path)
assert(ok_uri and vim.startswith(ok_uri, 'data:image/png;base64,'))
assert(intel.safe_data_uri(v2_group, outside_png) == nil)
assert(intel.safe_data_uri(v2_group, sym_png) == nil)
assert(intel.safe_data_uri(v2_group, bad_magic) == nil)
local too_big = v2_root .. '/huge.png'
do
  local fd_big = assert(uv.fs_open(too_big, 'w', 384))
  uv.fs_write(fd_big, '\137PNG\r\n\26\n' .. string.rep('\0', 1400 * 1024), 0)
  uv.fs_close(fd_big)
end
assert(
  intel.safe_data_uri(v2_group, too_big) == nil,
  'Oversized PNG exceeding base64 stdin budget must be rejected'
)

local day1_snap = {
  group = v2_group,
  groups = { v2_group, { id = 'grp:res', name = 'Research' } },
  tasks = {
    {
      id = 'j1',
      title = 'Stripe · Staff Systems Engineer',
      state = 'doing',
      source = 'https://boards.greenhouse.io/stripe/jobs/123',
      notes = 'See https://github.com/stripe',
      assignee = 'c1',
    },
    {
      id = 'j2',
      title = 'Anthropic - Robotics Engineer',
      state = 'blocked',
      status = 'Need portfolio link',
      source = 'https://jobs.lever.co/anthropic/456',
    },
    {
      id = 'j3',
      title = 'TODO: Clean inbox',
      state = 'todo',
    },
    {
      id = 'j4',
      title = 'Deep research · HyperGate-WM hypothesis and evidence · 18 Dec 2026',
      state = 'todo',
    },
    {
      id = 'j5',
      title = 'Audit interrupted Humanoid R2R2 · seed 14',
      state = 'todo',
    },
  },
  chats = {
    { id = 'c1', title = 'Lead Agent', state = 'working', task_id = 'j1', companion = img_path },
    { id = 'c2', title = 'Scout Agent', state = 'waiting', parent = 'c1', linked = v2_root .. '/notes.md' },
  },
  inbox_rows = {
    { id = 'j2', group = 'grp:jobs', kind = 'blocked', title = 'Need portfolio link' },
  },
  files = {
    { name = 'chart.png', path = img_path, dir = false },
  },
  reports = {},
}
local day1_idx = intel.build(day1_snap)
assert(day1_idx.by_id[intel.entity_id('org', 'Stripe')], 'Company · Role must mine ORG node')
assert(day1_idx.by_id[intel.entity_id('org', 'Anthropic')], 'Company - Role must mine ORG node')
assert(not day1_idx.by_id[intel.entity_id('org', 'TODO')], 'Generic TODO prefix must not mine ORG')
assert(
  not day1_idx.by_id[intel.entity_id('org', 'Deep research')],
  'Action phrase Deep research must not mine ORG'
)
assert(
  not day1_idx.by_id[intel.entity_id('org', 'Audit interrupted Humanoid R2R2')],
  'Verb phrase Audit ... must not mine ORG'
)
assert(not day1_idx.by_id['ws:grp:res'], 'Unrelated workspace must not pollute single-workspace graph')
assert(
  day1_idx.entities[1].conflict or day1_idx.entities[1].degree > 0,
  'Entity directory must sort connected/conflict hubs first'
)

-- Ordinary Research reports without explicit entities[]/claims[] must still connect
-- via topic, linked artifacts/domains, and active workspace hub (no 0-edge isolation).
local hg_snap = vim.deepcopy(day1_snap)
hg_snap.reports = {
  {
    id = 'replay.report.json',
    title = 'What should the replay gate trust?',
    summary = 'Summary without explicit entities array.',
    topic = 'Replay Gate',
    links = {
      { title = 'Full review', path = v2_root .. '/Review.md' },
      { title = 'Paper', url = 'https://arxiv.org/abs/2612.0001' },
    },
  },
  {
    id = 'isolated.report.json',
    title = 'Minimal report',
    summary = 'Report with no topic or links.',
    links = {},
  },
}
local hg_idx = intel.build(hg_snap)
assert(
  hg_idx.by_id['report:replay.report.json'].degree >= 3,
  'Ordinary report must connect to topic, artifact and domain'
)
assert(
  hg_idx.by_id['report:isolated.report.json'].degree >= 1,
  'Minimal report must anchor to active workspace hub'
)
assert(day1_idx.by_id['domain:greenhouse.io'], 'Source URL must mine DOMAIN node')
assert(day1_idx.by_id['domain:github.com'], 'Notes URL must mine DOMAIN node')
assert(day1_idx.by_id['domain:lever.co'], 'Lever URL must mine DOMAIN node')
assert(day1_idx.by_id['artifact:' .. img_path], 'Workspace file must mine ARTIFACT node')
assert(#day1_idx.figures == 1 and day1_idx.figures[1].path == img_path)
local edge_types = {}
for _, e in ipairs(day1_idx.edges) do
  edge_types[e.type] = true
end
assert(
  edge_types.ROLE_AT
    and edge_types.HOSTED_ON
    and edge_types.SPAWNED
    and edge_types.ASSIGNED_TO
    and edge_types.BLOCKED_BY
    and edge_types.NEEDS_YOU
    and edge_types.WORKING_ON
    and edge_types.LINKED_TO,
  'Missing expected v2 edge types: ' .. vim.inspect(edge_types)
)

-- HUD with embedded base64 figure (Research/files mode) and without (pure bar-chart mode).
local hud_with_img = intel.overview_hud_html(day1_snap, day1_idx, 960, 520, 1920, 1040)
assert(hud_with_img:find('OP // JOB APPLICATIONS', 1, true))
assert(hud_with_img:find('DAY%-1 INTEL'))
assert(hud_with_img:find('data:image/png;base64,', 1, true))
assert(hud_with_img:find('SWARM / AGENTS', 1, true))
assert(not hud_with_img:lower():find('<script', 1, true))
assert(not hud_with_img:lower():find('https://', 1, true))

local day1_no_files = vim.deepcopy(day1_snap)
day1_no_files.files = {}
local hud_bars = intel.overview_hud_html(day1_no_files, intel.build(day1_no_files), 960, 520, 1920, 1040)
assert(hud_bars:find('PIPELINE &amp; TOP ENTITIES', 1, true))
assert(hud_bars:find('TOP ORGS &amp; DOMAINS', 1, true))
assert(not hud_bars:find('data:image/', 1, true))

local all_ops_html = intel.all_ops_hud_html(day1_snap, day1_idx, 960, 520, 1920, 1040)
assert(all_ops_html:find('ALL OPS // GLOBAL COMMAND', 1, true))
assert(all_ops_html:find('WORKSPACE TELEMETRY MATRIX', 1, true))
assert(all_ops_html:find('GLOBAL ATTENTION QUEUE', 1, true))
assert(not all_ops_html:lower():find('<script', 1, true))

-- render_overview_png executes helper with Retina 2x dimensions.
intel.helper = h_fake
local ov_err, ov_png
intel.render_overview_png(day1_snap, day1_idx, 640, 360, function(err, png)
  ov_err, ov_png = err, png
end)
assert(vim.wait(5000, function()
  return ov_png ~= nil or ov_err ~= nil
end))
assert(not ov_err and vim.startswith(ov_png, '\137PNG\r\n\26\n'))
intel.helper = intel.default_helper
require('compos.media').check = orig_check
assert(vim.fn.delete(h_tmp, 'rf') == 0)
assert(vim.fn.delete(v2_dir, 'rf') == 0)
uv.fs_unlink(outside_png)

local s_fallback = {
  intel = idx1,
  filter = '',
  group = snapshot.groups[1],
  matrix_diff_id = 'matrix:r1.report.json#1',
}
local s_png = {
  intel = idx1,
  filter = '',
  group = snapshot.groups[1],
  graph_png = { key = 'k', png = fake_png },
  matrix_diff_id = 'matrix:r1.report.json#1',
}

for _, ambi in ipairs({ 'single', 'double' }) do
  vim.o.ambiwidth = ambi
  for _, w in ipairs({ 1, 2, 3, 5, 8, 12, 20, 35, 50, 72, 100, 140, 200, 273 }) do
    for _, st in ipairs({ s_fallback, s_png }) do
      local f = view_text.frame(w, 42)
      intel_view.board(f, st)
      for _, line in ipairs(f.lines) do
        local dw = vim.fn.strdisplaywidth(line)
        assert(dw <= w, ('graph overflow ambi=%s w=%d dw=%d line=%q'):format(ambi, w, dw, line))
      end
      if w == 100 and ambi == 'single' then
        local body = table.concat(f.lines, '\n')
        assert(body:find('ONTOLOGY GRAPH', 1, true))
        assert(body:find('FOCUSED INSPECTOR', 1, true))
        assert(body:find('CROSS-SURFACE BRIDGES', 1, true))
        assert(body:find('ENTITY DIRECTORY', 1, true))
        assert(body:find('EVIDENCE MATRIX', 1, true))
        assert(body:find('Tail latency spiked 3x on arm64.', 1, true))
        local kinds = {}
        for _, e in ipairs(f.entries) do
          kinds[e.kind] = true
        end
        assert(kinds.entity and kinds.bridge and kinds.matrix_row)
        if st == s_png then
          assert(f.figure and f.figure.slot == 'graph' and f.figure.png == fake_png)
          assert(f.figure.height == math.max(12, math.min(34, math.floor(42 * 0.65))))
          assert(f.figures and #f.figures == 1)
        else
          assert(not f.figure)
          assert(body:find('TARGET', 1, true) or body:find('CONTRADICTS', 1, true))
        end
      end
    end
  end
end
vim.o.ambiwidth = 'single'
media.available = orig_avail

print('Intel aggregator, SVG security, async render, hover cards and Graph view passed')
