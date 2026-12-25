local rpc = require('compos.rpc')
local catalog = require('compos.catalog')
local requests, notices, chosen = {}, {}, {}
local socket = 'one'
rpc.socket = function()
  return socket
end
rpc.request = function(expr, cb, opts)
  assert(opts.timeout_ms <= 8000 and opts.max_response_bytes <= 4 * 1024 * 1024)
  for _, op in ipairs({
    'require',
    'load',
    'run-command',
    'packages-scan',
    'packages--all',
    'package-fetch!',
    'packages-fetch-sources!',
    'package-git-status',
    'shell-command',
    'set!',
  }) do
    assert(not expr:find('(' .. op .. ' ', 1, true) and not expr:find('(' .. op .. ')', 1, true), op)
  end
  requests[#requests + 1] = cb
end
vim.notify = function(msg)
  notices[#notices + 1] = msg
end
local function choose(entry)
  chosen[#chosen + 1] = entry
end
local function reply(value)
  table.remove(requests, 1)(nil, value)
end
local apps = {
  {
    name = 'alpha',
    entry = 'open-alpha',
    package = 'suite',
    doc = 'See projects',
    modes = { 'alpha-mode' },
    commands = { 'alpha-details' },
  },
  { name = 'beta', entry = 'open-beta', package = 'suite' },
  { name = 'orphan', entry = false },
}
local commands = {
  names = { 'open-alpha', 'unknown', 'open-beta', 'bad\nname' },
  meta = {
    { name = 'open-alpha', package = 'suite', doc = 'Open app', autoload = true, effects = { 'display' } },
    { name = 'removed' },
  },
}
local packages = {
  registered = { 'one', 'suite' },
  core = { 'one' },
  stdlib = { '/stdlib/library' },
  personal = { 'personal' },
  installed = { 'suite' },
  features = { 'one', 'suite' },
  rows = { { name = 'offered', tier = 'available', repo = 'author/new' } },
  pins = { { name = 'pinned', pin = '1234' }, { name = 'suite', pin = '5678' } },
  sources = { 'org', 'author/single', 'failed' },
  cached = [[@@source org
[{"name":"compos-suite","description":"Still installed"},{"name":"other"},{"name":"compos-archived","isArchived":true},{"name":"compos-new","description":"A new package"}]
@@source unrelated
[{"name":"compos-excluded"}]
@@source failed
client error
@@source author/single
{"name":"single"}
]],
}
-- No waits, duplicate requests, or command completion leaks between daemons.
assert(#catalog.complete('o') == 0 and #catalog.complete('op') == 0 and #requests == 1)
reply({ 'one', 'other', 'bad\nname' })
assert(vim.deep_equal(catalog.complete('o'), { 'one', 'other' }))
socket = 'two'
assert(#catalog.complete('o') == 0)
reply({ 'two' })

-- The plain picker honors a query, shows every registered entry from the same
-- package, never launches on cancel or a stale reply, and uses the real entry.
vim.o.columns = 72
local select_opts
vim.ui.select = function(items, opts, callback)
  select_opts = { items = items, opts = opts, confirm = callback }
end
catalog.open('apps', choose)
catalog.open('apps', choose, 'beta')
reply(apps)
assert(not select_opts)
reply(apps)
assert(#select_opts.items == 1 and select_opts.opts.format_item(select_opts.items[1]):find('beta'))
select_opts.confirm(nil)
assert(#chosen == 0)
select_opts.confirm(select_opts.items[1])
assert(vim.deep_equal(chosen, { 'open-beta' }))
catalog.open('apps', choose)
reply(apps)
assert(#select_opts.items == 2)
socket = 'different'
select_opts.confirm(select_opts.items[1])
assert(#chosen == 1, 'Never launch a selection in another daemon')

-- A cached offer or release pin is not evidence of installation. Inspecting
-- package metadata can never execute a same-named command or install it.
catalog.open('packages', choose)
reply(packages)
local by_name = {}
for _, item in ipairs(select_opts.items) do
  by_name[item.name] = item
end
assert(vim.tbl_count(by_name) == 8)
assert(by_name.one.label == 'core · loaded' and by_name.library.label == 'stdlib')
assert(by_name.suite.label == 'installed · loaded' and by_name.suite.preview.text:find('5678'))
assert(by_name.pinned.label == 'release pin' and by_name.personal.label == 'personal')
assert(by_name.single.label == 'available' and by_name.offered.label == 'available')
select_opts.confirm(by_name.new)
assert(#chosen == 1 and notices[#notices]:find('A new package', 1, true))

-- Wide picker has a native preview and requires explicit confirmation even
-- for an exact one-item search. Entry names stay data all the way through.
vim.o.columns = 150
vim.o.lines = 38
local picker
package.loaded.snacks = { picker = {
  pick = function(opts)
    picker = opts
  end,
} }
catalog.open('commands', choose, 'open-alpha')
reply(commands)
assert(picker and picker.pattern == 'open-alpha' and picker.auto_confirm == false)
assert(#picker.items == 3 and #chosen == 1)
picker.matcher.on_match({ pattern = picker.items[1].name }, picker.items[1])
assert(picker.items[1].exact == 1 and picker.sort.fields[1] == 'exact:desc')
picker.matcher.on_match({ pattern = 'open' }, picker.items[1])
assert(picker.items[1].exact == 0)
assert(vim.deep_equal(catalog.complete('open'), { 'open-alpha', 'open-beta' }))
assert(picker.preview == 'preview' and picker.items[1].preview.text:find('display'))
local closed
picker.confirm({
  close = function()
    closed = true
  end,
}, picker.items[1])
assert(closed and vim.wait(500, function()
  return #chosen == 2
end))
assert(chosen[2] == 'open-alpha')

-- An old reply cannot open a picker over work in a different tab.
picker = nil
catalog.open('commands', choose)
vim.cmd('tabnew')
reply(commands)
assert(not picker and #chosen == 2)
vim.cmd('tabclose')
catalog.open('commands', choose)
table.remove(requests, 1)('Cannot reach Compos')
assert(#chosen == 2 and notices[#notices] == 'Cannot reach Compos')
print('Compos catalog metadata, filtering and explicit selection passed')
