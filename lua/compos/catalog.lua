-- These are three different lists. A package can export several apps or none,
-- and M-x knows autoloaded commands before the corresponding apps are live.
local rpc = require('compos.rpc')
local M = {}

local queries = {
  apps = [[
    (if (and (featurep 'app-registry) (boundp 'app-registry-apps))
        (app-registry-apps)
        (error "Compos app registry unavailable. Try the commands picker."))]],
  -- A single pass over the catalog is considerably cheaper than looking up
  -- each command. The live command table also includes undocumented commands.
  commands = [[
    (list 'names (command-names)
          'meta (map (lambda (e)
                       (list 'name (plist-get e 'name) 'doc (plist-get e 'doc)
                             'package (plist-get e 'package) 'effects (plist-get e 'effects)
                             'modes (plist-get e 'modes) 'autoload (if (plist-get e 'autoload) #t #f)))
                     (filter (lambda (e) (equal? (plist-get e 'kind) "command")) (catalog))))]],
  -- Do not open or autoload packages-mode here. Its normal refresh scans all
  -- Scheme files, invokes git and contacts package sources. Use the catalog,
  -- boot load path, local package names and already cached rows instead.
  packages = [[
    (let* ((std (and (boundp 'stdlib-root) (string-append stdlib-root "/")))
           (sources (and (boundp 'packages--source-cache) packages--source-cache))
           (scan (and (boundp 'packages--scan-cache) packages--scan-cache))
           (brief (lambda (r)
                    (list 'name (plist-get r 'name) 'tier (plist-get r 'tier)
                          'section (plist-get r 'section) 'repo (plist-get r 'repo)
                          'source (plist-get r 'source) 'doc (plist-get r 'description)))))
      (list 'installed (if (boundp 'package-list) (package-list) '())
            'personal (if (boundp '*personal-packages*) *personal-packages* '())
            'features (map symbol->string *features*)
            'stdlib (if std (filter (lambda (d) (string-prefix? std d)) load-path) '())
            'registered (catalog-facet 'package)
            'core (fold (lambda (ns e)
                          (let ((n (plist-get e 'package)))
                            (if (and (member (plist-get e 'origin) '("builtin" "bundled"))
                                     (not (member n ns))) (cons n ns) ns)))
                        '() (catalog))
            'rows (map brief (append (if (list? scan) scan '()) (if (list? sources) sources '())))
            'pins (if (boundp 'package-core-pins)
                      (map (lambda (p) (list 'name (car p) 'repo (package-github-repo (cadr p))
                                             'pin (caddr p))) (package-core-pins)) '())
            'sources (if (boundp 'packages-sources) packages-sources '("compos-dev"))
            'cached (and (not sources) (boundp 'cache-get)
                         (ignore-errors (lambda () (cache-get 'packages "sources"))))))]],
}

local function valid(name)
  return type(name) == 'string' and name ~= '' and not name:find('%c')
end

local function index(rows, key)
  local out = {}
  for _, row in ipairs(rows) do
    local name = key and row[key] or row
    if valid(name) then
      out[name] = row
    end
  end
  return out
end

-- On a cold daemon the source parser is in an unloaded package. The durable
-- cache contains "@@source OWNER" headers followed by gh JSON, sometimes a
-- diagnostic instead. Ignore failed, archived and disabled sources.
local function offers(data, add)
  if type(data.cached) ~= 'string' then
    return
  end
  local enabled = index(data.sources)
  for _, block in ipairs(vim.split(data.cached, '@@source ', { plain = true })) do
    local source, body = block:match('^([^\n]+)\n(.*)')
    if enabled[source] then
      local ok, repos = pcall(vim.json.decode, body)
      if ok and type(repos) == 'table' then
        local one = source:find('/', 1, true)
        for _, repo in ipairs(one and { repos } or repos) do
          local name = type(repo) == 'table' and repo.name
          if valid(name) and repo.isArchived ~= true and (one or vim.startswith(name, 'compos-')) then
            add(name:gsub('^compos%-', ''), 'available', {
              repo = one and source or source .. '/' .. name,
              source = source,
              doc = repo.description,
            })
          end
        end
      end
    end
  end
end

local function packages(data)
  local by_name, loaded = {}, index(data.features)
  local function add(name, tier, metadata)
    if valid(name) then
      local row = by_name[name] or { name = name, tier = tier, loaded = loaded[name] ~= nil }
      by_name[name] = row
      for key, value in pairs(metadata or {}) do
        if valid(value) and not row[key] then
          row[key] = value
        end
      end
    end
  end
  for _, name in ipairs(data.installed) do
    add(name, 'installed')
  end
  for _, name in ipairs(data.personal) do
    add(name, 'personal')
  end
  for _, path in ipairs(data.stdlib) do
    add(vim.fs.basename(path), 'stdlib')
  end
  for _, name in ipairs(data.core) do
    add(name, 'core')
  end
  for _, row in ipairs(data.rows) do
    add(row.name, row.tier, row)
  end
  for _, name in ipairs(data.registered) do
    add(name, 'registered')
  end
  offers(data, add)
  for _, row in ipairs(data.pins) do
    add(row.name, 'release pin', row)
  end
  return vim.tbl_values(by_name)
end

local cached = {}
local function remember(socket, names)
  cached = { socket = socket, names = names, time = vim.uv.now() }
end

-- Completion must return synchronously. Never wait for the daemon or reuse
-- command names from a different socket.
function M.complete(prefix)
  local socket = rpc.socket()
  if cached.socket ~= socket then
    cached = { socket = socket, names = {} }
  end
  if not cached.pending and (not cached.time or vim.uv.now() - cached.time > 30000) then
    local request = cached
    request.pending = true
    rpc.request('(command-names)', function(err, names)
      if request == cached then
        request.pending = false
        if not err and type(names) == 'table' then
          names = vim.tbl_filter(valid, names)
          table.sort(names)
          remember(socket, names)
        end
      end
    end, { timeout_ms = 3000, max_response_bytes = 1024 * 1024 })
  end
  return vim.tbl_filter(function(n)
    return vim.startswith(n, prefix or '')
  end, cached.names)
end

local function normalize(kind, data, socket)
  if kind == 'packages' then
    data = packages(data)
  elseif kind == 'commands' then
    local commands, meta, names = {}, index(data.meta, 'name'), {}
    for _, name in ipairs(data.names) do
      if valid(name) then
        local row = meta[name] or { name = name }
        row.entry = name
        commands[#commands + 1] = row
        names[#names + 1] = name
      end
    end
    table.sort(names)
    remember(socket, names)
    data = commands
  end
  local rows = vim.tbl_filter(function(r)
    return valid(r.name) and (kind == 'packages' or valid(r.entry))
  end, data)
  table.sort(rows, function(a, b)
    return a.name < b.name
  end)
  return rows
end

function M.read(kind, cb)
  local socket = rpc.socket()
  return rpc.request(assert(queries[kind]), function(err, data)
    if err then
      return cb(err)
    end
    local ok, rows = pcall(normalize, kind, data, socket)
    if not ok then
      return cb('Unexpected Compos ' .. kind .. ' catalog')
    end
    cb(nil, rows)
  end, { timeout_ms = 8000, max_response_bytes = 4 * 1024 * 1024 })
end

local generation = 0
function M.open(kind, on_choose, query)
  generation = generation + 1
  local ticket, socket = generation, rpc.socket()
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  local function current()
    return ticket == generation
      and socket == rpc.socket()
      and win == vim.api.nvim_get_current_win()
      and buf == vim.api.nvim_get_current_buf()
  end
  return M.read(kind, function(err, rows)
    if not current() then
      return
    end
    if err or #rows == 0 then
      return vim.notify(err or ('No Compos ' .. kind .. ' found'), vim.log.levels.WARN)
    end
    require('compos.catalog_view').open(kind, rows, function(entry)
      if current() then
        on_choose(entry)
      end
    end, query)
  end)
end

return M
