-- This integration test uses the disposable, isolated test-daemon.sh home.
local rpc = require('compos.rpc')
assert(vim.env.COMPOS_NVIM_SOCKET and rpc.socket() == vim.env.COMPOS_NVIM_SOCKET)
local function ask(expr)
  local err, result, done
  rpc.request(expr, function(e, r)
    err, result, done = e, r, true
  end)
  assert(
    vim.wait(16000, function()
      return done
    end, 10),
    'Timed out'
  )
  assert(not err, err)
  return result
end
local home = assert(vim.uv.fs_realpath(ask('(compos-home)')))
assert(
  home:match('^/private/tmp/compos%-nvim%-test%.') or home:match('^/tmp/compos%-nvim%-test%.'),
  'Disposable daemon only'
)
local catalog = require('compos.catalog')
local snapshot = [[(list (current-buffer) (active-window) (window-list)
  (length (buffer-list)) (map symbol->string *features*) (length (command-names))
  (catalog-generation) (featurep 'packages) (boundp 'packages--scan-cache)
  (boundp 'packages--source-cache))]]
local before = ask(snapshot)
local function rows(kind)
  local done, err, result
  catalog.read(kind, function(e, r)
    assert(not done)
    done, err, result = true, e, r
  end)
  assert(vim.wait(10000, function()
    return done
  end, 10))
  assert(not err, err)
  assert(vim.islist(result) and #result > 0)
  local by_name = {}
  for _, row in ipairs(result) do
    assert(not by_name[row.name], 'Duplicate ' .. row.name)
    by_name[row.name] = row
  end
  print(kind, #result)
  return by_name
end
local apps = rows('apps')
assert(apps['app-registry'].entry == 'app-registry')
assert(vim.islist(apps['app-registry'].modes))
local commands = rows('commands')
assert(commands.packages.entry == 'packages')
assert(commands.packages.doc:find('package', 1, true))
assert(vim.tbl_count(commands) == ask('(length (command-names))'))
assert(vim.tbl_contains(catalog.complete('pack'), 'packages'))
local packages = rows('packages')
assert(packages.editor.tier == 'core', vim.inspect(packages.editor))
assert(packages['app-registry'].tier == 'stdlib' and packages['app-registry'].loaded)
assert(packages.packages and not packages.packages.entry)
assert(packages.packages.loaded == ask("(featurep 'packages)"))
assert(vim.deep_equal(before, ask(snapshot)), 'Reading the catalog changed the daemon')
print('Compos catalog read without opening a page or loading packages')
