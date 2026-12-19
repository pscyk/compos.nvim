-- Unit & security tests for lua/compos/cache.lua (SQLite + JSON fallback).
local uv = vim.uv
local cache = require('compos.cache')

local tmp = assert(uv.fs_mkdtemp(vim.fn.tempname() .. '.XXXXXX'))
local root = assert(uv.fs_realpath(tmp))

local function make_png(tag)
  return '\137PNG\r\n\26\n' .. (tag or '') .. string.rep('A', 64)
end

local function run_suite(backend)
  local sub = root .. '/' .. backend
  assert(vim.fn.mkdir(sub, 'p') == 1)
  cache.backend = backend
  cache.db_path = sub .. '/dashboard-cache.sqlite'
  cache.fallback_path = sub .. '/dashboard-cache.json'
  cache.socket_key = 'sock-' .. backend
  cache.max_render_entries = 3
  cache.max_render_bytes = 1200
  cache.max_history_per_group = 3
  cache.reset_memory()

  local ok, active = cache.available()
  assert(ok and active == backend, ('expected %s backend, got %s'):format(backend, tostring(active)))

  -- SQL injection & special character safety on dashboards.
  local evil_gid = "grp'); DROP TABLE dashboards; --"
  local snap1 = cache.snapshot({
    group = { id = evil_gid, dir = sub },
    tasks = { { id = 't1', title = "Apply 'Acme'", state = 'todo', project = 'applications' } },
    chats = { { id = 'c1', title = 'Designer', state = 'idle' } },
    reports = { { id = 'r1', title = 'HyperGate Run 1', updated = '2026-12-19', claims = { {}, {} } } },
    files = {
      { path = sub .. '/plot.png', name = 'plot.png', dir = false },
      { path = sub .. '/Dashboard/dashboard.html', name = 'dashboard.html', dir = false },
    },
    meetings = { agenda = { { id = 'm1', title = 'Sync', start = 1700000000 } } },
    inbox_rows = {
      { key = 'i1', group = evil_gid, title = 'Recruiter reply', kind = 'review', technical = false },
    },
  })
  local fp1 = cache.fingerprint(snap1)
  assert(#fp1 == 24)
  assert(not snap1.files['dashboard.html'], 'Dashboard/ artifacts must not affect staleness fingerprint')
  assert(snap1.files['plot.png'] == true)

  assert(cache.put_dashboard({
    group_id = evil_gid,
    group_name = 'Jobs "Test"',
    html_path = sub .. '/Dashboard/dashboard.html',
    md_path = sub .. '/Dashboard/dashboard.md',
    html_sha256 = 'abc123',
    source_fingerprint = fp1,
    snapshot = snap1,
    designed_at = 1700000000,
  }))
  -- Verify DB file permissions are strictly 0600 on disk.
  local st = assert(uv.fs_stat(cache.path()))
  assert(
    bit.band(st.mode, tonumber('777', 8)) == tonumber('600', 8),
    ('expected 0600, got %o'):format(st.mode)
  )

  -- Cold reload verifies persistence on disk (not just memory).
  cache.reset_memory()
  local got = cache.get_dashboard(evil_gid)
  assert(got and got.group_id == evil_gid and got.html_sha256 == 'abc123')
  assert(got.snapshot and got.snapshot.tasks and got.snapshot.tasks.t1)
  assert(cache.peek_dashboards()[evil_gid] ~= nil)

  -- Staleness: fresh when unchanged, stale with exact delta when changed.
  local st_fresh = cache.staleness({
    group = { id = evil_gid, dir = sub },
    tasks = { { id = 't1', title = "Apply 'Acme'", state = 'todo', project = 'applications' } },
    chats = { { id = 'c1', title = 'Designer', state = 'idle' } },
    reports = { { id = 'r1', title = 'HyperGate Run 1', updated = '2026-12-19', claims = { {}, {} } } },
    files = {
      { path = sub .. '/plot.png', name = 'plot.png', dir = false },
      { path = sub .. '/Dashboard/dashboard.html', name = 'dashboard.html', dir = false },
    },
    meetings = { agenda = { { id = 'm1', title = 'Sync', start = 1700000000 } } },
    inbox_rows = {
      { key = 'i1', group = evil_gid, title = 'Recruiter reply', kind = 'review', technical = false },
    },
  }, true)
  assert(st_fresh.status == 'fresh' and st_fresh.changes == 0)

  local st_stale = cache.staleness({
    group = { id = evil_gid, dir = sub },
    tasks = {
      { id = 't1', title = "Apply 'Acme'", state = 'review', project = 'applications' },
      { id = 't2', title = 'Apply Beta', state = 'todo', project = 'applications' },
    },
    chats = { { id = 'c1', title = 'Designer', state = 'idle' } },
    reports = { { id = 'r1', title = 'HyperGate Run 1', updated = '2026-12-19', claims = { {}, {} } } },
    files = { { path = sub .. '/plot.png', name = 'plot.png', dir = false } },
    meetings = { agenda = { { id = 'm1', title = 'Sync', start = 1700000000 } } },
    inbox_rows = {
      { key = 'i1', group = evil_gid, title = 'Recruiter reply', kind = 'review', technical = false },
    },
  }, true)
  assert(st_stale.status == 'stale' and st_stale.changes == 2, tostring(st_stale.changes))
  assert(#st_stale.delta.lines == 2)

  -- render_cache rejects non-PNG bytes and enforces count-based LRU eviction.
  assert(not cache.put_render({ cache_key = 'bad', png = 'not-a-png' }))
  assert(cache.put_render({
    cache_key = 'r1',
    group_id = evil_gid,
    page = 1,
    pages = 2,
    png = make_png('1'),
    accessed_at = 10,
  }))
  assert(cache.put_render({
    cache_key = 'r2',
    group_id = evil_gid,
    page = 1,
    pages = 2,
    png = make_png('2'),
    accessed_at = 20,
  }))
  assert(cache.put_render({
    cache_key = 'r3',
    group_id = evil_gid,
    page = 1,
    pages = 2,
    png = make_png('3'),
    accessed_at = 30,
  }))
  -- Access r1 in cold DB so r2 becomes oldest LRU!
  cache.reset_memory()
  local hit_r1 = cache.get_render('r1')
  assert(hit_r1 and hit_r1.png == make_png('1') and hit_r1.pages == 2)
  assert(cache.put_render({
    cache_key = 'r4',
    group_id = evil_gid,
    page = 1,
    pages = 2,
    png = make_png('4'),
    accessed_at = os.time() + 5,
  }))
  cache.reset_memory()
  assert(cache.get_render('r2') == nil, 'LRU should evict r2')
  assert(cache.get_render('r4') ~= nil)

  -- Byte-budget LRU eviction.
  local big = '\137PNG\r\n\26\n' .. string.rep('B', 700)
  assert(cache.put_render({ cache_key = 'big1', png = big, accessed_at = os.time() + 10 }))
  assert(cache.put_render({ cache_key = 'big2', png = big, accessed_at = os.time() + 20 }))
  cache.reset_memory()
  assert(cache.get_render('big1') == nil and cache.get_render('big2') ~= nil, 'Byte cap should evict big1')

  -- facts_cache round-trip & SQL injection safety.
  local evil_key = "people:x'); DELETE FROM facts_cache; --"
  assert(cache.put_fact('meetings', evil_key, { role = 'PI', socials = { 'https://github.com/a' } }))
  local fact = cache.get_fact('meetings', evil_key)
  assert(fact and fact.role == 'PI' and fact.socials[1] == 'https://github.com/a')
  local facts = cache.list_facts('meetings')
  assert(#facts == 1 and facts[1].fact_key == evil_key)

  -- dashboard_history dedups consecutive identical sha and keeps latest N.
  assert(cache.push_history(evil_gid, 'h1', '<div>1</div>', '# 1') == true)
  assert(cache.push_history(evil_gid, 'h1', '<div>1</div>', '# 1') == false)
  assert(cache.push_history(evil_gid, 'h2', '<div>2</div>', '# 2') == true)
  assert(cache.push_history(evil_gid, 'h3', '<div>3</div>', '# 3') == true)
  assert(cache.push_history(evil_gid, 'h4', '<div>4</div>', '# 4') == true)
  local hist = cache.list_history(evil_gid)
  assert(#hist == 3 and hist[1].html_sha256 == 'h4' and hist[3].html_sha256 == 'h2')

  -- export_workspace_cache creates Dashboard/cache.json safely and refuses symlinks.
  local ws = sub .. '/ws'
  assert(vim.fn.mkdir(ws, 'p') == 1)
  local exported = cache.export_workspace_cache({ id = evil_gid, name = 'WS', dir = ws }, {
    group = { id = evil_gid, dir = ws },
    tasks = {},
  })
  assert(exported == ws .. '/Dashboard/cache.json')
  local raw_json = table.concat(vim.fn.readfile(exported), '\n')
  local parsed = vim.json.decode(raw_json)
  assert(parsed.workspace == 'WS' and parsed.source_fingerprint)

  -- Symlinked DB path and SQLite WAL sidecar must be refused cleanly.
  local link_dir = sub .. '/linktest'
  assert(vim.fn.mkdir(link_dir, 'p') == 1)
  local real_target = link_dir .. '/target'
  assert(vim.fn.writefile({ 'keep' }, real_target) == 0)
  local sym_db = link_dir .. '/sym.' .. (backend == 'sqlite' and 'sqlite' or 'json')
  assert(uv.fs_symlink(real_target, sym_db))
  cache.db_path = sym_db
  cache.fallback_path = sym_db
  cache.reset_memory()
  assert(cache.put_dashboard({ group_id = 'x', html_sha256 = 'y' }) == false)
  assert(vim.fn.readfile(real_target)[1] == 'keep')
  if backend == 'sqlite' then
    local wal_db = link_dir .. '/waltest.sqlite'
    assert(uv.fs_symlink(real_target, wal_db .. '-wal'))
    cache.db_path = wal_db
    cache.reset_memory()
    assert(cache.put_dashboard({ group_id = 'x', html_sha256 = 'y' }) == false)
    assert(vim.fn.readfile(real_target)[1] == 'keep')
  end

  -- Symlinked Dashboard/cache.json must be refused cleanly.
  local ws_sym = sub .. '/ws_sym'
  assert(vim.fn.mkdir(ws_sym .. '/Dashboard', 'p') == 1)
  assert(uv.fs_symlink(real_target, ws_sym .. '/Dashboard/cache.json'))
  assert(cache.export_workspace_cache({ id = 'x', name = 'Sym', dir = ws_sym }, {}) == nil)
end

run_suite('sqlite')
run_suite('json')

-- Restore defaults.
cache.backend = nil
cache.db_path = nil
cache.fallback_path = nil
cache.socket_key = nil
cache.reset_memory()

assert(vim.fn.delete(root, 'rf') == 0)
print('Cache tests (SQLite + JSON fallback, LRU, 0600, injection & symlink refusal) passed')
