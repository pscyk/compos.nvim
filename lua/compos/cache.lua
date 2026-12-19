-- Durable SQLite cache (with atomic JSON fallback) for per-workspace AI
-- dashboards, Retina PNG renders, extracted facts, and revision history.
-- All SQLite writes/reads use parameterized ? queries via python3 -I -B stdin
-- JSON; zero untrusted values are ever interpolated into SQL strings.
local uv = vim.uv
local rpc = require('compos.rpc')
local files = require('compos.files')
local M = {}

M.max_render_entries = 64
M.max_render_bytes = 20 * 1024 * 1024
M.max_history_per_group = 10
M.max_html_bytes = 1024 * 1024
M.max_md_bytes = 512 * 1024
M.max_png_bytes = 4 * 1024 * 1024

-- Optional overrides for isolated unit tests.
M.db_path = nil
M.fallback_path = nil
M.socket_key = nil
M.backend = nil

local mem = {
  db_key = nil,
  dashboards = nil,
  renders = {},
  render_order = {},
  render_bytes = 0,
}

local function sha256(s)
  return vim.fn.sha256(tostring(s or ''))
end

function M.socket()
  if type(M.socket_key) == 'string' and M.socket_key ~= '' then
    return M.socket_key
  end
  local ok, sock = pcall(rpc.socket)
  return sha256(ok and sock or vim.env.COMPOS_NVIM_SOCKET or 'default'):sub(1, 16)
end

local function state_dir()
  local ok, base = pcall(vim.fn.stdpath, 'state')
  if not ok or type(base) ~= 'string' or base == '' then
    base = vim.env.XDG_STATE_HOME or vim.fs.joinpath(vim.env.HOME or '/tmp', '.local/state')
  end
  return vim.fs.joinpath(base, 'compos.nvim')
end

local function sqlite_file()
  if type(M.db_path) == 'string' and M.db_path ~= '' then
    return M.db_path
  end
  return vim.fs.joinpath(state_dir(), 'dashboard-cache.sqlite')
end

local function json_file()
  if type(M.fallback_path) == 'string' and M.fallback_path ~= '' then
    return M.fallback_path
  end
  return (sqlite_file():gsub('%.sqlite$', '')) .. '.json'
end

local function find_python()
  if vim.fn.executable('/usr/bin/python3') == 1 then
    return '/usr/bin/python3'
  end
  if vim.fn.executable('python3') == 1 then
    return 'python3'
  end
end

local function active_backend()
  if M.backend == 'json' then
    return 'json', nil
  end
  local py = find_python()
  if M.backend == 'sqlite' then
    return py and 'sqlite' or nil, py
  end
  if py then
    return 'sqlite', py
  end
  return 'json', nil
end

function M.available()
  local b = active_backend()
  return b ~= nil, b
end

function M.sqlite_path()
  return sqlite_file()
end

function M.path()
  local b = active_backend()
  return b == 'sqlite' and sqlite_file() or json_file()
end

local function ensure_memory_scope()
  local key = (M.path() or '') .. '|' .. M.socket()
  if mem.db_key ~= key then
    mem.db_key = key
    mem.dashboards = nil
    mem.renders = {}
    mem.render_order = {}
    mem.render_bytes = 0
  end
end

function M.reset_memory()
  mem.db_key = nil
  mem.dashboards = nil
  mem.renders = {}
  mem.render_order = {}
  mem.render_bytes = 0
end

local function ensure_secure_dir(path)
  local parent = vim.fs.dirname(path)
  if not parent or parent == '' then
    return false
  end
  local lst = uv.fs_lstat(parent)
  if lst then
    if lst.type ~= 'directory' then
      return false
    end
  else
    if vim.fn.mkdir(parent, 'p', tonumber('700', 8)) ~= 1 then
      return false
    end
    lst = uv.fs_lstat(parent)
    if not lst or lst.type ~= 'directory' then
      return false
    end
  end
  local fst = uv.fs_lstat(path)
  if fst and fst.type == 'link' then
    return false
  end
  if fst and fst.type ~= 'file' then
    return false
  end
  return true
end

local py_script = [[
import base64, json, os, sqlite3, sys, time

os.umask(0o077)
req = json.loads(sys.stdin.read())
db_path = req["db_path"]
op = req["op"]
data = req.get("data") or {}
parent = os.path.dirname(db_path) or "."
os.makedirs(parent, mode=0o700, exist_ok=True)
if os.path.islink(parent):
    sys.stderr.write("symlink parent\n")
    sys.exit(3)
for suffix in ("", "-wal", "-shm"):
    if os.path.islink(db_path + suffix):
        sys.stderr.write("symlink db\n")
        sys.exit(3)

conn = sqlite3.connect(db_path, timeout=3.0)
conn.row_factory = sqlite3.Row
try:
    os.chmod(db_path, 0o600)
except OSError:
    pass
conn.execute("PRAGMA journal_mode=WAL")
conn.execute("PRAGMA busy_timeout=3000")
conn.executescript("""
CREATE TABLE IF NOT EXISTS dashboards (
  socket_key TEXT NOT NULL,
  group_id TEXT NOT NULL,
  group_name TEXT,
  html_path TEXT,
  md_path TEXT,
  html_sha256 TEXT,
  source_fingerprint TEXT,
  snapshot_json TEXT,
  updated_at INTEGER NOT NULL,
  designed_at INTEGER NOT NULL,
  PRIMARY KEY (socket_key, group_id)
);
CREATE TABLE IF NOT EXISTS render_cache (
  cache_key TEXT PRIMARY KEY,
  group_id TEXT,
  html_sha256 TEXT,
  width INTEGER,
  height INTEGER,
  page INTEGER,
  pages INTEGER,
  png_blob BLOB NOT NULL,
  accessed_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS facts_cache (
  socket_key TEXT NOT NULL,
  scope TEXT NOT NULL,
  fact_key TEXT NOT NULL,
  payload_json TEXT NOT NULL,
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (socket_key, scope, fact_key)
);
CREATE TABLE IF NOT EXISTS dashboard_history (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  socket_key TEXT NOT NULL,
  group_id TEXT NOT NULL,
  html_sha256 TEXT NOT NULL,
  html_text TEXT,
  md_text TEXT,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_hist_group ON dashboard_history (socket_key, group_id, id DESC);
CREATE INDEX IF NOT EXISTS idx_render_lru ON render_cache (accessed_at ASC);
""")

now = int(time.time())
out = None

if op == "get_dashboard":
    row = conn.execute(
        "SELECT * FROM dashboards WHERE socket_key=? AND group_id=?",
        (data["socket_key"], data["group_id"]),
    ).fetchone()
    out = dict(row) if row else None
elif op == "list_dashboards":
    rows = conn.execute(
        "SELECT * FROM dashboards WHERE socket_key=?",
        (data["socket_key"],),
    ).fetchall()
    out = [dict(r) for r in rows]
elif op == "put_dashboard":
    conn.execute(
        """INSERT INTO dashboards
           (socket_key, group_id, group_name, html_path, md_path, html_sha256,
            source_fingerprint, snapshot_json, updated_at, designed_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
           ON CONFLICT(socket_key, group_id) DO UPDATE SET
             group_name=excluded.group_name,
             html_path=excluded.html_path,
             md_path=excluded.md_path,
             html_sha256=excluded.html_sha256,
             source_fingerprint=excluded.source_fingerprint,
             snapshot_json=excluded.snapshot_json,
             updated_at=excluded.updated_at,
             designed_at=excluded.designed_at""",
        (
            data["socket_key"], data["group_id"], data.get("group_name") or "",
            data.get("html_path") or "", data.get("md_path") or "",
            data.get("html_sha256") or "", data.get("source_fingerprint") or "",
            data.get("snapshot_json") or "{}", int(data.get("updated_at") or now),
            int(data.get("designed_at") or now),
        ),
    )
    conn.commit()
    out = True
elif op == "get_render":
    row = conn.execute(
        "SELECT cache_key, group_id, html_sha256, width, height, page, pages, png_blob FROM render_cache WHERE cache_key=?",
        (data["cache_key"],),
    ).fetchone()
    if row:
        conn.execute("UPDATE render_cache SET accessed_at=? WHERE cache_key=?", (now, data["cache_key"]))
        conn.commit()
        out = {
            "cache_key": row["cache_key"],
            "group_id": row["group_id"],
            "html_sha256": row["html_sha256"],
            "width": row["width"],
            "height": row["height"],
            "page": row["page"],
            "pages": row["pages"],
            "png_b64": base64.b64encode(row["png_blob"]).decode("ascii"),
        }
elif op == "put_render":
    blob = base64.b64decode(data["png_b64"], validate=True)
    max_entries = max(1, int(data.get("max_entries") or 64))
    max_bytes = max(1024, int(data.get("max_bytes") or 20 * 1024 * 1024))
    conn.execute(
        """INSERT INTO render_cache
           (cache_key, group_id, html_sha256, width, height, page, pages, png_blob, accessed_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
           ON CONFLICT(cache_key) DO UPDATE SET
             group_id=excluded.group_id,
             html_sha256=excluded.html_sha256,
             width=excluded.width,
             height=excluded.height,
             page=excluded.page,
             pages=excluded.pages,
             png_blob=excluded.png_blob,
             accessed_at=excluded.accessed_at""",
        (
            data["cache_key"], data.get("group_id") or "", data.get("html_sha256") or "",
            int(data.get("width") or 0), int(data.get("height") or 0),
            int(data.get("page") or 1), int(data.get("pages") or 1),
            blob, int(data.get("accessed_at") or now),
        ),
    )
    rows = conn.execute(
        "SELECT cache_key, LENGTH(png_blob) AS sz FROM render_cache ORDER BY accessed_at ASC, rowid ASC"
    ).fetchall()
    total_bytes = sum(int(r["sz"] or 0) for r in rows)
    count = len(rows)
    for r in rows:
        if count <= max_entries and total_bytes <= max_bytes:
            break
        conn.execute("DELETE FROM render_cache WHERE cache_key=?", (r["cache_key"],))
        count -= 1
        total_bytes -= int(r["sz"] or 0)
    conn.commit()
    out = True
elif op == "get_fact":
    row = conn.execute(
        "SELECT scope, fact_key, payload_json, updated_at FROM facts_cache WHERE socket_key=? AND scope=? AND fact_key=?",
        (data["socket_key"], data["scope"], data["fact_key"]),
    ).fetchone()
    out = dict(row) if row else None
elif op == "put_fact":
    conn.execute(
        """INSERT INTO facts_cache (socket_key, scope, fact_key, payload_json, updated_at)
           VALUES (?, ?, ?, ?, ?)
           ON CONFLICT(socket_key, scope, fact_key) DO UPDATE SET
             payload_json=excluded.payload_json,
             updated_at=excluded.updated_at""",
        (
            data["socket_key"], data["scope"], data["fact_key"],
            data["payload_json"], int(data.get("updated_at") or now),
        ),
    )
    conn.commit()
    out = True
elif op == "list_facts":
    if data.get("scope"):
        rows = conn.execute(
            "SELECT scope, fact_key, payload_json, updated_at FROM facts_cache WHERE socket_key=? AND scope=? ORDER BY fact_key ASC",
            (data["socket_key"], data["scope"]),
        ).fetchall()
    else:
        rows = conn.execute(
            "SELECT scope, fact_key, payload_json, updated_at FROM facts_cache WHERE socket_key=? ORDER BY scope ASC, fact_key ASC",
            (data["socket_key"],),
        ).fetchall()
    out = [dict(r) for r in rows]
elif op == "push_history":
    latest = conn.execute(
        "SELECT html_sha256 FROM dashboard_history WHERE socket_key=? AND group_id=? ORDER BY id DESC LIMIT 1",
        (data["socket_key"], data["group_id"]),
    ).fetchone()
    if latest and latest["html_sha256"] == data["html_sha256"]:
        out = False
    else:
        conn.execute(
            """INSERT INTO dashboard_history
               (socket_key, group_id, html_sha256, html_text, md_text, created_at)
               VALUES (?, ?, ?, ?, ?, ?)""",
            (
                data["socket_key"], data["group_id"], data["html_sha256"],
                data.get("html_text") or "", data.get("md_text") or "",
                int(data.get("created_at") or now),
            ),
        )
        keep = max(1, int(data.get("keep") or 10))
        conn.execute(
            """DELETE FROM dashboard_history
               WHERE socket_key=? AND group_id=? AND id NOT IN (
                 SELECT id FROM dashboard_history
                 WHERE socket_key=? AND group_id=?
                 ORDER BY id DESC LIMIT ?
               )""",
            (data["socket_key"], data["group_id"], data["socket_key"], data["group_id"], keep),
        )
        conn.commit()
        out = True
elif op == "list_history":
    rows = conn.execute(
        """SELECT id, html_sha256, html_text, md_text, created_at
           FROM dashboard_history
           WHERE socket_key=? AND group_id=?
           ORDER BY id DESC""",
        (data["socket_key"], data["group_id"]),
    ).fetchall()
    out = [dict(r) for r in rows]
else:
    sys.exit(2)

conn.close()
for suffix in ("", "-wal", "-shm"):
    p = db_path + suffix
    if os.path.exists(p) and not os.path.islink(p):
        try:
            os.chmod(p, 0o600)
        except OSError:
            pass
sys.stdout.write(json.dumps(out))
]]

local function sqlite_call(op, data, cb)
  local _, py = active_backend()
  local db = sqlite_file()
  if not py or not ensure_secure_dir(db) then
    if cb then
      vim.schedule(function()
        cb(nil)
      end)
    end
    return nil
  end
  local payload = vim.json.encode({ db_path = db, op = op, data = data or {} })
  if cb then
    local ok = pcall(
      vim.system,
      { py, '-I', '-B', '-c', py_script },
      { stdin = payload, timeout = 8000 },
      vim.schedule_wrap(function(res)
        if res.code ~= 0 or not res.stdout or res.stdout == '' then
          return cb(nil)
        end
        local ok_d, val = pcall(vim.json.decode, res.stdout, { luanil = { object = true } })
        cb(ok_d and val or nil)
      end)
    )
    if not ok then
      vim.schedule(function()
        cb(nil)
      end)
    end
    return nil
  end
  local ok, proc = pcall(vim.system, { py, '-I', '-B', '-c', py_script }, { stdin = payload, timeout = 8000 })
  if not ok or not proc then
    return nil
  end
  local res = proc:wait()
  if res.code ~= 0 or not res.stdout or res.stdout == '' then
    return nil
  end
  local ok_d, val = pcall(vim.json.decode, res.stdout, { luanil = { object = true } })
  return ok_d and val or nil
end

-- Pure Lua atomic JSON fallback (identical schema, 0600, symlink refusal).
local function json_load()
  local path = json_file()
  if not ensure_secure_dir(path) then
    return { dashboards = {}, render_cache = {}, facts_cache = {}, dashboard_history = {} }
  end
  local flags = uv.constants.O_RDONLY + (uv.constants.O_NONBLOCK or 0) + (uv.constants.O_NOFOLLOW or 0)
  local fd = uv.fs_open(path, flags, 0)
  if not fd then
    return { dashboards = {}, render_cache = {}, facts_cache = {}, dashboard_history = {} }
  end
  local st = uv.fs_fstat(fd)
  local raw
  if st and st.type == 'file' and st.size > 0 and st.size <= 32 * 1024 * 1024 then
    raw = uv.fs_read(fd, st.size, 0)
  end
  uv.fs_close(fd)
  if not raw then
    return { dashboards = {}, render_cache = {}, facts_cache = {}, dashboard_history = {} }
  end
  local ok, parsed = pcall(vim.json.decode, raw, { luanil = { object = true } })
  if not ok or type(parsed) ~= 'table' then
    return { dashboards = {}, render_cache = {}, facts_cache = {}, dashboard_history = {} }
  end
  parsed.dashboards = type(parsed.dashboards) == 'table' and parsed.dashboards or {}
  parsed.render_cache = type(parsed.render_cache) == 'table' and parsed.render_cache or {}
  parsed.facts_cache = type(parsed.facts_cache) == 'table' and parsed.facts_cache or {}
  parsed.dashboard_history = type(parsed.dashboard_history) == 'table' and parsed.dashboard_history or {}
  return parsed
end

local function json_save(db)
  local path = json_file()
  if not ensure_secure_dir(path) then
    return false
  end
  local encoded = vim.json.encode(db)
  local tmp = path .. '.tmp.' .. tostring(uv.hrtime())
  local flags = uv.constants.O_WRONLY
    + uv.constants.O_CREAT
    + uv.constants.O_EXCL
    + (uv.constants.O_NOFOLLOW or 0)
  local fd = uv.fs_open(tmp, flags, tonumber('600', 8))
  if not fd then
    return false
  end
  local ok = uv.fs_write(fd, encoded, 0) == #encoded
  uv.fs_close(fd)
  if not ok then
    pcall(uv.fs_unlink, tmp)
    return false
  end
  pcall(uv.fs_chmod, tmp, tonumber('600', 8))
  local renamed = uv.fs_rename(tmp, path)
  if not renamed then
    pcall(uv.fs_unlink, tmp)
    return false
  end
  return true
end

local function mem_render_put(entry)
  local k = entry.cache_key
  local sz = #(entry.png or '')
  if sz == 0 or sz > M.max_png_bytes then
    return
  end
  local prev = mem.renders[k]
  if prev then
    mem.render_bytes = mem.render_bytes - #(prev.png or '')
    for i, existing in ipairs(mem.render_order) do
      if existing == k then
        table.remove(mem.render_order, i)
        break
      end
    end
  end
  mem.renders[k] = entry
  mem.render_order[#mem.render_order + 1] = k
  mem.render_bytes = mem.render_bytes + sz
  while #mem.render_order > 16 or mem.render_bytes > 8 * 1024 * 1024 do
    local drop = table.remove(mem.render_order, 1)
    if mem.renders[drop] then
      mem.render_bytes = mem.render_bytes - #(mem.renders[drop].png or '')
      mem.renders[drop] = nil
    end
  end
end

local function mem_render_get(k)
  local hit = mem.renders[k]
  if not hit then
    return nil
  end
  for i, existing in ipairs(mem.render_order) do
    if existing == k then
      table.remove(mem.render_order, i)
      mem.render_order[#mem.render_order + 1] = k
      break
    end
  end
  return hit
end

local function decode_dashboard(row)
  if type(row) ~= 'table' then
    return nil
  end
  local out = vim.deepcopy(row)
  if type(out.snapshot_json) == 'string' and out.snapshot_json ~= '' then
    local ok, snap = pcall(vim.json.decode, out.snapshot_json, { luanil = { object = true } })
    out.snapshot = ok and type(snap) == 'table' and snap or {}
  else
    out.snapshot = type(out.snapshot) == 'table' and out.snapshot or {}
  end
  return out
end

function M.peek_dashboards()
  if not mem.dashboards then
    return {}
  end
  local key = (M.path() or '') .. '|' .. M.socket()
  if mem.db_key ~= key then
    return {}
  end
  return mem.dashboards
end

function M.list_dashboards()
  ensure_memory_scope()
  if mem.dashboards then
    return mem.dashboards
  end
  local map = {}
  local sk = M.socket()
  local backend = active_backend()
  if backend == 'sqlite' then
    local rows = sqlite_call('list_dashboards', { socket_key = sk }) or {}
    for _, row in ipairs(rows) do
      local d = decode_dashboard(row)
      if d and d.group_id then
        map[d.group_id] = d
      end
    end
  elseif backend == 'json' then
    local db = json_load()
    for _, row in pairs(db.dashboards) do
      if type(row) == 'table' and row.socket_key == sk and row.group_id then
        map[row.group_id] = decode_dashboard(row)
      end
    end
  end
  mem.dashboards = map
  return map
end

function M.get_dashboard(group_id)
  if type(group_id) ~= 'string' or group_id == '' then
    return nil
  end
  return M.list_dashboards()[group_id]
end

function M.put_dashboard(entry)
  if type(entry) ~= 'table' or type(entry.group_id) ~= 'string' or entry.group_id == '' then
    return false
  end
  ensure_memory_scope()
  local now = os.time()
  local sk = M.socket()
  local snap_json = type(entry.snapshot_json) == 'string' and entry.snapshot_json
    or vim.json.encode(entry.snapshot or {})
  local row = {
    socket_key = sk,
    group_id = entry.group_id,
    group_name = tostring(entry.group_name or ''),
    html_path = tostring(entry.html_path or ''),
    md_path = tostring(entry.md_path or ''),
    html_sha256 = tostring(entry.html_sha256 or ''),
    source_fingerprint = tostring(entry.source_fingerprint or ''),
    snapshot_json = snap_json,
    updated_at = tonumber(entry.updated_at) or now,
    designed_at = tonumber(entry.designed_at) or now,
  }
  local backend = active_backend()
  local ok = false
  if backend == 'sqlite' then
    ok = sqlite_call('put_dashboard', row) == true
  elseif backend == 'json' then
    local db = json_load()
    db.dashboards[sk .. '|' .. row.group_id] = row
    ok = json_save(db)
  end
  if mem.dashboards then
    mem.dashboards[row.group_id] = decode_dashboard(row)
  else
    mem.dashboards = { [row.group_id] = decode_dashboard(row) }
  end
  return ok
end

function M.get_render(cache_key)
  if type(cache_key) ~= 'string' or cache_key == '' then
    return nil
  end
  ensure_memory_scope()
  local hot = mem_render_get(cache_key)
  if hot then
    return hot
  end
  local backend = active_backend()
  local row
  if backend == 'sqlite' then
    row = sqlite_call('get_render', { cache_key = cache_key })
  elseif backend == 'json' then
    local db = json_load()
    local hit = db.render_cache[cache_key]
    if type(hit) == 'table' then
      hit.accessed_at = os.time()
      json_save(db)
      row = hit
    end
  end
  if type(row) ~= 'table' or type(row.png_b64) ~= 'string' then
    return nil
  end
  local ok_b, png = pcall(vim.base64.decode, row.png_b64)
  if not ok_b or type(png) ~= 'string' or not vim.startswith(png, '\137PNG\r\n\26\n') then
    return nil
  end
  local entry = {
    cache_key = row.cache_key,
    group_id = row.group_id,
    html_sha256 = row.html_sha256,
    width = row.width,
    height = row.height,
    page = row.page,
    pages = row.pages,
    png = png,
  }
  mem_render_put(entry)
  return entry
end

function M.put_render(entry, cb)
  if
    type(entry) ~= 'table'
    or type(entry.cache_key) ~= 'string'
    or type(entry.png) ~= 'string'
    or #entry.png == 0
    or #entry.png > M.max_png_bytes
    or not vim.startswith(entry.png, '\137PNG\r\n\26\n')
  then
    if cb then
      vim.schedule(function()
        cb(false)
      end)
    end
    return false
  end
  ensure_memory_scope()
  local clean = {
    cache_key = entry.cache_key,
    group_id = tostring(entry.group_id or ''),
    html_sha256 = tostring(entry.html_sha256 or ''),
    width = tonumber(entry.width) or 0,
    height = tonumber(entry.height) or 0,
    page = tonumber(entry.page) or 1,
    pages = tonumber(entry.pages) or 1,
    png = entry.png,
  }
  mem_render_put(clean)
  local payload = {
    cache_key = clean.cache_key,
    group_id = clean.group_id,
    html_sha256 = clean.html_sha256,
    width = clean.width,
    height = clean.height,
    page = clean.page,
    pages = clean.pages,
    png_b64 = vim.base64.encode(clean.png),
    accessed_at = tonumber(entry.accessed_at) or os.time(),
    max_entries = M.max_render_entries,
    max_bytes = M.max_render_bytes,
  }
  local backend = active_backend()
  if backend == 'sqlite' then
    if cb then
      sqlite_call('put_render', payload, function(res)
        cb(res == true)
      end)
      return true
    end
    return sqlite_call('put_render', payload) == true
  elseif backend == 'json' then
    local db = json_load()
    db.render_cache[payload.cache_key] = {
      cache_key = payload.cache_key,
      group_id = payload.group_id,
      html_sha256 = payload.html_sha256,
      width = payload.width,
      height = payload.height,
      page = payload.page,
      pages = payload.pages,
      png_b64 = payload.png_b64,
      accessed_at = payload.accessed_at,
    }
    local list = {}
    local total = 0
    for k, v in pairs(db.render_cache) do
      local sz = math.floor((#(v.png_b64 or '') * 3) / 4)
      total = total + sz
      list[#list + 1] = { k = k, at = tonumber(v.accessed_at) or 0, sz = sz }
    end
    table.sort(list, function(a, b)
      if a.at ~= b.at then
        return a.at < b.at
      end
      return a.k < b.k
    end)
    local count = #list
    for _, item in ipairs(list) do
      if count <= M.max_render_entries and total <= M.max_render_bytes then
        break
      end
      db.render_cache[item.k] = nil
      count = count - 1
      total = total - item.sz
    end
    local saved = json_save(db)
    if cb then
      vim.schedule(function()
        cb(saved)
      end)
    end
    return saved
  end
  if cb then
    vim.schedule(function()
      cb(false)
    end)
  end
  return false
end

function M.get_fact(scope, fact_key)
  if type(scope) ~= 'string' or scope == '' or type(fact_key) ~= 'string' or fact_key == '' then
    return nil
  end
  local sk = M.socket()
  local backend = active_backend()
  local row
  if backend == 'sqlite' then
    row = sqlite_call('get_fact', { socket_key = sk, scope = scope, fact_key = fact_key })
  elseif backend == 'json' then
    local db = json_load()
    row = db.facts_cache[sk .. '|' .. scope .. '|' .. fact_key]
  end
  if type(row) ~= 'table' or type(row.payload_json) ~= 'string' then
    return nil
  end
  local ok, decoded = pcall(vim.json.decode, row.payload_json, { luanil = { object = true } })
  if not ok then
    return nil
  end
  return decoded, row.updated_at
end

function M.put_fact(scope, fact_key, payload)
  if type(scope) ~= 'string' or scope == '' or type(fact_key) ~= 'string' or fact_key == '' then
    return false
  end
  local sk = M.socket()
  local encoded = type(payload) == 'string' and payload or vim.json.encode(payload)
  local now = os.time()
  local backend = active_backend()
  if backend == 'sqlite' then
    return sqlite_call('put_fact', {
      socket_key = sk,
      scope = scope,
      fact_key = fact_key,
      payload_json = encoded,
      updated_at = now,
    }) == true
  elseif backend == 'json' then
    local db = json_load()
    db.facts_cache[sk .. '|' .. scope .. '|' .. fact_key] = {
      socket_key = sk,
      scope = scope,
      fact_key = fact_key,
      payload_json = encoded,
      updated_at = now,
    }
    return json_save(db)
  end
  return false
end

function M.list_facts(scope)
  local sk = M.socket()
  local backend = active_backend()
  local rows = {}
  if backend == 'sqlite' then
    rows = sqlite_call('list_facts', { socket_key = sk, scope = scope or '' }) or {}
  elseif backend == 'json' then
    local db = json_load()
    for _, r in pairs(db.facts_cache) do
      if type(r) == 'table' and r.socket_key == sk and (not scope or scope == '' or r.scope == scope) then
        rows[#rows + 1] = r
      end
    end
    table.sort(rows, function(a, b)
      if a.scope ~= b.scope then
        return tostring(a.scope) < tostring(b.scope)
      end
      return tostring(a.fact_key) < tostring(b.fact_key)
    end)
  end
  local out = {}
  for _, r in ipairs(rows) do
    local ok, payload = pcall(vim.json.decode, r.payload_json or 'null', { luanil = { object = true } })
    out[#out + 1] = {
      scope = r.scope,
      fact_key = r.fact_key,
      payload = ok and payload or nil,
      updated_at = r.updated_at,
    }
  end
  return out
end

function M.push_history(group_id, html_sha256, html_text, md_text)
  if type(group_id) ~= 'string' or group_id == '' or type(html_sha256) ~= 'string' or html_sha256 == '' then
    return false
  end
  local sk = M.socket()
  local h = type(html_text) == 'string' and html_text:sub(1, M.max_html_bytes) or ''
  local m = type(md_text) == 'string' and md_text:sub(1, M.max_md_bytes) or ''
  local now = os.time()
  local backend = active_backend()
  if backend == 'sqlite' then
    return sqlite_call('push_history', {
      socket_key = sk,
      group_id = group_id,
      html_sha256 = html_sha256,
      html_text = h,
      md_text = m,
      created_at = now,
      keep = M.max_history_per_group,
    }) == true
  elseif backend == 'json' then
    local db = json_load()
    local bucket_key = sk .. '|' .. group_id
    local bucket = type(db.dashboard_history[bucket_key]) == 'table' and db.dashboard_history[bucket_key]
      or {}
    if bucket[1] and bucket[1].html_sha256 == html_sha256 then
      return false
    end
    local next_id = (bucket[1] and tonumber(bucket[1].id) or 0) + 1
    table.insert(bucket, 1, {
      id = next_id,
      html_sha256 = html_sha256,
      html_text = h,
      md_text = m,
      created_at = now,
    })
    while #bucket > M.max_history_per_group do
      table.remove(bucket)
    end
    db.dashboard_history[bucket_key] = bucket
    return json_save(db)
  end
  return false
end

function M.list_history(group_id)
  if type(group_id) ~= 'string' or group_id == '' then
    return {}
  end
  local sk = M.socket()
  local backend = active_backend()
  if backend == 'sqlite' then
    return sqlite_call('list_history', { socket_key = sk, group_id = group_id }) or {}
  elseif backend == 'json' then
    local db = json_load()
    local bucket = db.dashboard_history[sk .. '|' .. group_id]
    return type(bucket) == 'table' and vim.deepcopy(bucket) or {}
  end
  return {}
end

------------------------------------------------- workspace snapshot & deltas

local function norm_str(v, max)
  if type(v) ~= 'string' then
    return ''
  end
  v = vim.trim((v:gsub('[%c]', ' '):gsub('%s+', ' ')))
  max = max or 120
  if #v > max then
    v = v:sub(1, max)
  end
  return v
end

local function is_dashboard_artifact(path)
  if type(path) ~= 'string' then
    return false
  end
  local norm = path:gsub('\\', '/'):lower()
  return norm:find('/dashboard/', 1, true) ~= nil
    or norm:match('^dashboard/') ~= nil
    or norm:match('/dashboard%.html$') ~= nil
    or norm == 'dashboard.html'
end

local function cap_keys(tbl, limit)
  local keys = {}
  for k in pairs(tbl) do
    keys[#keys + 1] = tostring(k)
  end
  table.sort(keys)
  local out = {}
  for i = 1, math.min(#keys, limit) do
    out[keys[i]] = tbl[keys[i]]
  end
  return out
end

function M.snapshot(s)
  local tasks_map, chats_map, reports_map, files_map, meetings_map, inbox_map = {}, {}, {}, {}, {}, {}
  local gid = s and s.group and s.group.id or ''
  for _, t in ipairs(s and s.tasks or {}) do
    if type(t) == 'table' and t.id then
      tasks_map[tostring(t.id)] = {
        title = norm_str(t.title, 80),
        state = norm_str(t.state, 24),
        updated = norm_str(t.updated, 32),
        project = norm_str(t.project, 24),
        stalled = t.stalled == true,
        applied = t.applied == true,
      }
    end
  end
  for _, c in ipairs(s and s.chats or {}) do
    if type(c) == 'table' and c.id then
      chats_map[tostring(c.id)] = {
        title = norm_str(c.title, 80),
        state = norm_str(c.state, 24),
      }
    end
  end
  for _, r in ipairs(s and s.reports or {}) do
    if type(r) == 'table' and r.id then
      reports_map[tostring(r.id)] = {
        title = norm_str(r.title, 80),
        updated = norm_str(r.updated, 32),
        claims = type(r.claims) == 'table' and #r.claims or 0,
      }
    end
  end
  for _, f in ipairs(s and s.files or {}) do
    if type(f) == 'table' and not f.dir and f.path and not is_dashboard_artifact(f.path) then
      local key = norm_str(f.name or vim.fs.basename(f.path), 80)
      if key ~= '' then
        files_map[key] = true
      end
    end
  end
  local agenda = s and s.meetings and s.meetings.agenda or {}
  for _, ev in ipairs(agenda) do
    if type(ev) == 'table' and ev.id then
      meetings_map[tostring(ev.id)] = {
        title = norm_str(ev.title, 80),
        start = tonumber(ev.start) or 0,
      }
    end
  end
  for _, row in ipairs(s and s.inbox_rows or {}) do
    if type(row) == 'table' and (gid == '' or not row.group or row.group == gid) then
      local key = tostring(row.key or row.id or '')
      if key ~= '' then
        inbox_map[key] = {
          title = norm_str(row.title, 80),
          kind = norm_str(row.kind or row.label, 24),
          technical = row.technical == true,
        }
      end
    end
  end
  return {
    tasks = cap_keys(tasks_map, 400),
    chats = cap_keys(chats_map, 80),
    reports = cap_keys(reports_map, 100),
    files = cap_keys(files_map, 120),
    meetings = cap_keys(meetings_map, 80),
    inbox = cap_keys(inbox_map, 200),
  }
end

local function canonical_json(v)
  local tv = type(v)
  if tv == 'table' then
    local keys = {}
    for k in pairs(v) do
      keys[#keys + 1] = k
    end
    table.sort(keys, function(a, b)
      return tostring(a) < tostring(b)
    end)
    local parts = {}
    for _, k in ipairs(keys) do
      parts[#parts + 1] = vim.json.encode(tostring(k)) .. ':' .. canonical_json(v[k])
    end
    return '{' .. table.concat(parts, ',') .. '}'
  end
  return vim.json.encode(v)
end

function M.fingerprint(snap)
  return sha256(canonical_json(snap or {})):sub(1, 24)
end

local function diff_bucket(prev, cur)
  prev, cur = type(prev) == 'table' and prev or {}, type(cur) == 'table' and cur or {}
  local added, changed, removed = {}, {}, {}
  for k, v in pairs(cur) do
    if prev[k] == nil then
      added[#added + 1] = { key = k, val = v }
    elseif canonical_json(prev[k]) ~= canonical_json(v) then
      changed[#changed + 1] = { key = k, val = v }
    end
  end
  for k, v in pairs(prev) do
    if cur[k] == nil then
      removed[#removed + 1] = { key = k, val = v }
    end
  end
  local function by_key(a, b)
    return a.key < b.key
  end
  table.sort(added, by_key)
  table.sort(changed, by_key)
  table.sort(removed, by_key)
  return added, changed, removed
end

function M.diff_snapshots(prev, cur)
  prev, cur = type(prev) == 'table' and prev or {}, type(cur) == 'table' and cur or {}
  local ta, tc, tr = diff_bucket(prev.tasks, cur.tasks)
  local ca, cc, cr = diff_bucket(prev.chats, cur.chats)
  local ra, rc, rr = diff_bucket(prev.reports, cur.reports)
  local fa, _, fr = diff_bucket(prev.files, cur.files)
  local ma, mc, mr = diff_bucket(prev.meetings, cur.meetings)
  local ia, ic, ir = diff_bucket(prev.inbox, cur.inbox)
  local total = #ta
    + #tc
    + #tr
    + #ca
    + #cc
    + #cr
    + #ra
    + #rc
    + #rr
    + #fa
    + #fr
    + #ma
    + #mc
    + #mr
    + #ia
    + #ic
    + #ir
  local lines = {}
  local function label(item)
    if type(item.val) == 'table' and type(item.val.title) == 'string' and item.val.title ~= '' then
      return item.val.title
    end
    return item.key
  end
  local function summarize(verb, items, noun)
    if #items == 0 then
      return
    end
    local names = {}
    for i = 1, math.min(#items, 3) do
      names[#names + 1] = label(items[i])
    end
    local more = #items > 3 and (' (+' .. (#items - 3) .. ' more)') or ''
    lines[#lines + 1] = ('%s %d %s: %s%s'):format(verb, #items, noun, table.concat(names, ', '), more)
  end
  summarize('Added', ta, 'task(s)')
  summarize('Updated', tc, 'task(s)')
  summarize('Removed', tr, 'task(s)')
  summarize('New', ia, 'inbox item(s)')
  summarize('Updated', ic, 'inbox item(s)')
  summarize('Cleared', ir, 'inbox item(s)')
  summarize('Added', ra, 'report(s)')
  summarize('Updated', rc, 'report(s)')
  summarize('Removed', rr, 'report(s)')
  summarize('Added', ma, 'meeting(s)')
  summarize('Updated', mc, 'meeting(s)')
  summarize('Removed', mr, 'meeting(s)')
  summarize('Added', fa, 'file(s)')
  summarize('Removed', fr, 'file(s)')
  summarize('New', ca, 'chat(s)')
  summarize('Updated', cc, 'chat(s)')
  summarize('Removed', cr, 'chat(s)')
  return {
    total = total,
    added_tasks = ta,
    changed_tasks = tc,
    removed_tasks = tr,
    added_chats = ca,
    changed_chats = cc,
    added_reports = ra,
    changed_reports = rc,
    added_files = fa,
    added_meetings = ma,
    added_inbox = ia,
    removed_inbox = ir,
    lines = lines,
  }
end

function M.staleness(s, has_html)
  local g = s and s.group
  if not g or not g.id then
    return { status = 'missing', changes = 0 }
  end
  local rec = M.get_dashboard(g.id)
  if not has_html and not rec then
    return { status = 'missing', changes = 0 }
  end
  if not has_html then
    return { status = 'missing', changes = 0, designed_at = rec and rec.designed_at }
  end
  if not rec or not rec.source_fingerprint or rec.source_fingerprint == '' then
    return { status = 'fresh', changes = 0, untracked = true }
  end
  local cur_snap = M.snapshot(s)
  local cur_fp = M.fingerprint(cur_snap)
  if cur_fp == rec.source_fingerprint then
    return {
      status = 'fresh',
      changes = 0,
      designed_at = rec.designed_at,
      html_sha256 = rec.html_sha256,
    }
  end
  local delta = M.diff_snapshots(rec.snapshot or {}, cur_snap)
  return {
    status = 'stale',
    changes = math.max(1, delta.total),
    delta = delta,
    designed_at = rec.designed_at,
    html_sha256 = rec.html_sha256,
  }
end

-- Safe atomic write of <workspace>/Dashboard/cache.json for the Designer agent.
function M.export_workspace_cache(group, s, extra_facts)
  if not group then
    return nil
  end
  local target_group = group
  if not target_group.dir or target_group.dir == '' then
    if type(group.home) == 'string' and group.home ~= '' then
      target_group = { id = group.id, name = group.name, dir = group.home }
    else
      return nil
    end
  end
  local root = files.resolve(target_group)
  if not root then
    return nil
  end
  local dash_dir = vim.fs.joinpath(root, 'Dashboard')
  local st = uv.fs_lstat(dash_dir)
  if st then
    if st.type ~= 'directory' or files.resolve(target_group, dash_dir) ~= dash_dir then
      return nil
    end
  else
    if vim.fn.mkdir(dash_dir, 'p', tonumber('700', 8)) ~= 1 then
      return nil
    end
    st = uv.fs_lstat(dash_dir)
    if not st or st.type ~= 'directory' or files.resolve(target_group, dash_dir) ~= dash_dir then
      return nil
    end
  end
  local out_path = vim.fs.joinpath(dash_dir, 'cache.json')
  local existing = uv.fs_lstat(out_path)
  if existing and (existing.type == 'link' or existing.type ~= 'file') then
    return nil
  end
  local rec = M.get_dashboard(group.id)
  local snap = M.snapshot(s)
  local delta = rec and M.diff_snapshots(rec.snapshot or {}, snap) or nil
  local facts = extra_facts or M.list_facts(group.id)
  local payload = {
    workspace = group.name,
    group_id = group.id,
    exported_at = os.time(),
    designed_at = rec and rec.designed_at or nil,
    source_fingerprint = M.fingerprint(snap),
    previous_fingerprint = rec and rec.source_fingerprint or nil,
    delta = delta and { total = delta.total, lines = delta.lines } or nil,
    facts = facts,
    snapshot = snap,
  }
  local encoded = vim.json.encode(payload)
  local tmp = out_path .. '.tmp.' .. tostring(uv.hrtime())
  local flags = uv.constants.O_WRONLY
    + uv.constants.O_CREAT
    + uv.constants.O_EXCL
    + (uv.constants.O_NOFOLLOW or 0)
  local fd = uv.fs_open(tmp, flags, tonumber('600', 8))
  if not fd then
    return nil
  end
  local ok = uv.fs_write(fd, encoded, 0) == #encoded
  uv.fs_close(fd)
  if not ok then
    pcall(uv.fs_unlink, tmp)
    return nil
  end
  if not uv.fs_rename(tmp, out_path) then
    pcall(uv.fs_unlink, tmp)
    return nil
  end
  return out_path
end

return M
