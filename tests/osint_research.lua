-- Unit tests for extended OSINT report schema, figure normalization, draft
-- generators, and upgraded Research detail rendering in dashboard_view.
local api, uv = vim.api, vim.uv
local research = require('compos.research')
local view_text = require('compos.view_text')
local cards = require('compos.dashboard_view')

local base = assert(uv.fs_mkdtemp(vim.fn.tempname() .. '.XXXXXX'))
local work = assert(uv.fs_realpath(base))
local group = { id = 'grp:osint', name = 'Deep Research', dir = work .. '/ws' }
assert(vim.fn.mkdir(group.dir .. '/Research', 'p') == 1)

local png_bytes = '\137PNG\r\n\26\n' .. string.rep('\0', 16)
local function write(rel, content)
  local full = vim.fs.joinpath(group.dir, rel)
  local fd = assert(uv.fs_open(full, 'w', 384))
  uv.fs_write(fd, content, 0)
  uv.fs_close(fd)
  return full
end

local fig1 = write('Research/fig1.png', png_bytes)
local fig2 = write('Research/fig2.jpg', '\255\216\255' .. string.rep('\0', 16))
write('Research/bad.svg', '<svg/>')
write('Research/article.md', '# Full report\n')
local outside = work .. '/outside.png'
do
  local fd = assert(uv.fs_open(outside, 'w', 384))
  uv.fs_write(fd, png_bytes, 0)
  uv.fs_close(fd)
end

-- 1. Backwards-compatible minimal legacy report.
write(
  'Research/legacy.report.json',
  vim.json.encode({ title = 'Legacy', summary = 'Minimal report still loads.' })
)

-- 2. Full OSINT report with valid entries mixed with adversarial/invalid ones.
local many_claims = {}
for i = 1, 50 do
  many_claims[i] = { id = 'c' .. i, text = 'Claim ' .. i, confidence = 0.5, status = 'unverified' }
end
many_claims[1] = {
  id = 'c1',
  text = 'Model latency dropped 40% in v2 <script>x</script> %% %s',
  confidence = 0.88,
  status = 'verified',
  sources = { 1, 2, 'bench' },
}
many_claims[2] = {
  id = 'c2',
  text = 'Claimed zero regressions',
  confidence = 0.31,
  status = 'disputed',
  sources = { 1 },
  counter = 'Issue #42 reports p99 spike\0 on arm64',
}
-- Invalid claims must be dropped without breaking the report.
many_claims[3] = { id = 'bad_conf', text = 'Too confident', confidence = 1.5, status = 'verified' }
many_claims[4] = { id = 'neg_conf', text = 'Negative', confidence = -0.1, status = 'verified' }
many_claims[5] = { id = 'bad_status', text = 'Bogus status', confidence = 0.5, status = 'rumor' }
many_claims[6] = { id = 'c1', text = 'Duplicate id ignored', confidence = 0.9, status = 'verified' }

local many_entities = {}
for i = 1, 70 do
  many_entities[i] = { name = 'Entity ' .. i, kind = 'topic' }
end
many_entities[1] = {
  name = 'Alice Researcher',
  kind = 'person',
  role = 'Staff Scientist',
  org = 'Acme Labs',
  summary = 'Leads compact policy research.',
  links = {
    'https://example.org/alice',
    'http://evil.invalid/insecure',
    'javascript:alert(1)',
    'file:///etc/passwd',
    'Research/article.md',
    '../outside.png',
  },
}
many_entities[2] = { name = 'Bad Kind', kind = 'spaceship' }

local many_timeline = {}
for i = 1, 45 do
  many_timeline[i] = { date = '2026-01-' .. string.format('%02d', (i % 28) + 1), event = 'Event ' .. i }
end

local docs, cache, errs = research.load(group)
assert(#errs == 0, 'Unexpected report errors: ' .. vim.inspect(errs))
assert(#docs == 1)
assert(cache[vim.fs.joinpath(group.dir, 'Research/legacy.report.json')])

local legacy = docs[1]
assert(legacy and legacy.id == 'legacy.report.json' and legacy.title == 'Legacy')
assert(#legacy.claims == 0 and #legacy.entities == 0 and #legacy.timeline == 0)
assert(#legacy.figures == 0 and legacy.matrix == nil)
assert(#research.figures(legacy) == 0)

write(
  'Research/osint.report.json',
  vim.json.encode({
    title = 'OSINT Evaluation',
    topic = 'Latency & Policy',
    updated = '2026-12-18',
    summary = 'Disputed regression findings need red-teaming.',
    article = 'Research/article.md',
    image = 'Research/fig1.png',
    caption = 'Primary figure',
    figures = {
      { path = 'Research/fig1.png', caption = 'Duplicate of legacy image' },
      { path = 'Research/fig2.jpg', caption = 'Secondary figure' },
      { path = '../outside.png', caption = 'Traversal rejected' },
      { path = '/etc/passwd', caption = 'Absolute rejected' },
      { path = 'Research/bad.svg', caption = 'Non-raster rejected' },
      { path = 'https://example.org/remote.png', caption = 'Remote rejected' },
    },
    claims = many_claims,
    entities = many_entities,
    timeline = many_timeline,
    sources = {
      { title = 'Primary bench', url = 'https://example.org/bench' },
      { title = 'Issue tracker', url = 'https://example.org/issues' },
    },
    bars = { { label = 'Verified', value = 1, total = 2 } },
    matrix = {
      sources = { 'Bench', 'Tracker', 'Blog', 'Paper', 'Docs', 'S6', 'S7', 'S8', 'S9' },
      rows = {
        {
          claim = 'Zero p99 regressions',
          cells = { 'yes', 'no', 'partial', 'bogus' },
          diff = {
            left_title = 'Bench',
            left_quote = 'Median and p99 stayed flat.',
            right_title = 'Tracker',
            right_quote = 'p99 rose 3x on arm64 devices.',
          },
        },
      },
    },
  })
)

docs, cache, errs = research.load(group, cache)
assert(#errs == 0, vim.inspect(errs))
local osint
for _, d in ipairs(docs) do
  if d.id == 'osint.report.json' then
    osint = d
  end
end
assert(osint)

-- Claims capped at 40, invalid entries filtered, NUL cleaned.
assert(#osint.claims <= research.limits.claims)
local c_by_id = {}
for _, c in ipairs(osint.claims) do
  c_by_id[c.id] = c
end
assert(c_by_id.c1 and c_by_id.c1.status == 'verified' and c_by_id.c1.confidence == 0.88)
assert(c_by_id.c2 and c_by_id.c2.counter:find('reports p99 spike', 1, true))
assert(not c_by_id.c2.counter:find('\0', 1, true))
assert(not c_by_id.bad_conf and not c_by_id.neg_conf and not c_by_id.bad_status)

-- Entities capped at 60, unsafe links filtered, invalid kind rejected.
assert(#osint.entities <= research.limits.entities)
local alice = osint.entities[1]
assert(alice.name == 'Alice Researcher' and alice.kind == 'person')
assert(#alice.links == 2, 'Expected only https + workspace-relative link, got ' .. vim.inspect(alice.links))
assert(alice.links[1].url == 'https://example.org/alice')
assert(alice.links[2].path == vim.fs.joinpath(group.dir, 'Research/article.md'))

-- Timeline capped at 40.
assert(#osint.timeline == research.limits.timeline)

-- Figures deduplicated and strictly local rasters only.
local figs = research.figures(osint)
assert(#figs == 2, vim.inspect(figs))
assert(figs[1].path == fig1 and figs[1].caption == 'Primary figure')
assert(figs[2].path == fig2 and figs[2].caption == 'Secondary figure')

-- Matrix capped at 8 sources; invalid cell coerced to unknown.
assert(#osint.matrix.sources == 8)
assert(#osint.matrix.rows == 1)
assert(osint.matrix.rows[1].cells[1] == 'yes')
assert(osint.matrix.rows[1].cells[2] == 'no')
assert(osint.matrix.rows[1].cells[3] == 'partial')
assert(osint.matrix.rows[1].cells[4] == 'unknown')
assert(osint.matrix.rows[1].diff.left_title == 'Bench')

-- 3. Draft generators.
local d = research.draft('Compact RL policies')
assert(d:find('claims', 1, true) and d:find('entities', 1, true) and d:find('matrix', 1, true))
assert(d:find('Compact RL policies', 1, true))

local rt = research.redteam_draft(osint, c_by_id.c2)
assert(rt:find('Research/osint.report.json', 1, true))
assert(rt:find('"c2"', 1, true))
assert(rt:find('Claimed zero regressions', 1, true))
assert(rt:find('counter', 1, true))

local dos = research.dossier_draft(
  'Alice <alice@private.invalid> Researcher',
  'Acme https://secret.invalid',
  'Met at\0 conf'
)
assert(dos:find('Alice Researcher', 1, true))
assert(not dos:find('private.invalid', 1, true))
assert(not dos:find('secret.invalid', 1, true))
assert(not dos:find('\0', 1, true))
assert(dos:find('dossier-alice-researcher-', 1, true))

local delta = research.delta_draft(osint)
assert(delta:find('2026-12-18', 1, true))
assert(delta:find('Research/osint.report.json', 1, true))
assert(delta:find('c2=disputed', 1, true))

-- 4. dashboard_view.confidence_bar + reserve_figure + carousel + width sweep.
local media = require('compos.media')
local orig_avail = media.available
media.available = function()
  return true, 'blocks'
end
media.check = function(path)
  return path == fig1 or path == fig2, 'bad image'
end

local frame = view_text.frame(80, 30)
assert(cards.reserve_figure(frame, nil, 'Graph slot', group, 'graph', png_bytes))
assert(frame.figure and frame.figure.slot == 'graph' and frame.figure.png == png_bytes)
assert(#frame.figures == 1)
assert(cards.reserve_figure(frame, fig2, 'Second slot', group, 'secondary', nil))
assert(#frame.figures == 2 and frame.figure.slot == 'graph')

-- Reject corrupt in-memory PNG.
local bad_frame = view_text.frame(40, 20)
assert(not cards.reserve_figure(bad_frame, nil, 'Bad', group, 'bad', 'not-a-png'))
assert(not bad_frame.figures or #bad_frame.figures == 0)

-- Multi-figure carousel switches on figure_idx.
local s_detail = {
  tab = 'Research',
  group = group,
  card = osint,
  figure_idx = 2,
  matrix_diff_id = 'matrix:osint.report.json#1',
}
local b = api.nvim_create_buf(false, true)
for _, ambi in ipairs({ 'single', 'double' }) do
  vim.o.ambiwidth = ambi
  for _, w in ipairs({ 1, 2, 3, 5, 8, 12, 20, 35, 50, 72, 100, 140, 200, 273 }) do
    local f = view_text.frame(w, 40)
    cards.detail(f, s_detail)
    for _, line in ipairs(f.lines) do
      local dw = vim.fn.strdisplaywidth(line)
      assert(dw <= w, ('detail overflow ambi=%s w=%d dw=%d line=%q'):format(ambi, w, dw, line))
    end
    if w == 100 and ambi == 'single' then
      local joined = table.concat(f.lines, '\n')
      assert(joined:find('FIGURE 2/2', 1, true))
      assert(joined:find('CLAIMS', 1, true))
      assert(joined:find('DISPUTED', 1, true))
      assert(joined:find('ENTITIES', 1, true))
      assert(joined:find('TIMELINE', 1, true))
      assert(joined:find('EVIDENCE MATRIX', 1, true))
      assert(joined:find('p99 rose 3x on arm64 devices.', 1, true))
      assert(f.figure and f.figure.path == fig2)
    end
  end
end
vim.o.ambiwidth = 'single'
api.nvim_buf_delete(b, { force = true })
media.available = orig_avail

assert(vim.fn.delete(work, 'rf') == 0)
print('OSINT research schema, drafts, carousel and width sweep passed')
