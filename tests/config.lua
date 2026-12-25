local config = require('compos.config')
local api = vim.api
local defaults = config.resolve()
assert(defaults.default_workspace == nil and defaults.workspace_tabs)
assert(defaults.live.graphics and defaults.live.layout == 'halves')
local live = config.resolve({ live = { graphics = false, layout = 'keep', refresh_ms = 3000 } })
assert(not live.live.graphics and live.live.layout == 'keep')
assert(defaults.jobs_workspace == 'Job Applications' and defaults.refresh_ms == 4500)
assert(defaults.inbox and defaults.question_notifications and defaults.markdown.inline_images)

assert(defaults.inline.keys.line == 'g!!' and defaults.inline.max_lines == 10)
assert(config.resolve({ inline = { keys = false } }).inline.keys == false)
assert(config.resolve({ inline = { keys = { ask = false } } }).inline.keys.line == false)
assert(config.resolve({ inline = { keys = { ask = 'gQ', line = 'gQQ' } } }).inline.keys.line == 'gQQ')
local opts = {
  socket = '/tmp/compos-config-smoke/absent.sock',
  jobs_workspace = 'Hiring',
  chat_ms = 50,
  refresh_ms = 500,
  inbox = false,
  calendar = { days = 7, self_emails = { 'a@example.org' } },
  markdown = { inline_images = false, keys = { ask = 'gQ', peek = false } },
}
local cfg = config.resolve(opts)
assert(cfg.chat_ms == 300 and cfg.refresh_ms == 1000 and cfg.timeout_ms == 15000)
assert(cfg.inbox == false and cfg.calendar.all_google and cfg.calendar.days == 7)
assert(cfg.calendar.provider == 'auto')
assert(config.is_jobs_workspace({ group = { name = 'Hiring' }, config = cfg }))
assert(not config.is_jobs_workspace({ group = { name = 'Job Applications' }, config = cfg }))
assert(not config.is_jobs_workspace({ config = cfg }))
local help = table.concat(require('compos.help').lines(cfg), '\n')
assert(help:find('gQip', 1, true) and not help:find('g!ip', 1, true))
assert(not help:find('Peek at evidence', 1, true))
local disabled = config.resolve({ markdown = { keys = false } })
assert(not table.concat(require('compos.help').lines(disabled), '\n'):find('g!ip', 1, true))
cfg.calendar.self_emails[1] = 'changed'
cfg.markdown.keys.ask = 'gT'
defaults.calendar.days = 2
assert(opts.calendar.self_emails[1] == 'a@example.org' and opts.markdown.keys.ask == 'gQ')
assert(config.resolve({}).calendar.days == 30)
assert(config.resolve().markdown.keys == nil)
assert(config.resolve({ calendar = {}, markdown = {} }).markdown.inline_images)

for _, bad in ipairs({
  { false, 'compos' },
  { { inline = false }, 'inline' },
  { { inline = { keys = 1 } }, 'inline.keys' },
  { { inline = { keys = { extra = 'xx' } } }, 'inline.keys.extra' },
  { { inline = { keys = { menu = 'g!' } } }, 'inline.keys' },
  { { inline = { keys = { ask = 'g' } } }, 'overlaps' },
  { { inline = { poll_ms = 1 } }, 'inline.poll_ms' },
  { { inline = { max_lines = 45 } }, 'inline.max_lines' },
  { { timer = 1 }, 'timer' },
  { { live = false }, 'live' },
  { { live = { executable = 'obsolete' } }, 'Unknown option live.executable' },
  { { live = { refresh_ms = false } }, 'live.refresh_ms' },
  { { live = { graphics = 1 } }, 'live.graphics' },
  { { live = { layout = 'one' } }, 'live.layout' },
  { { socket = '' }, 'socket' },
  { { default_workspace = '  ' }, 'default_workspace' },
  { { inbox = 'yes' }, 'inbox' },
  { { workspace_tabs = 'on' }, 'workspace_tabs' },
  { { timeout_ms = 0 }, 'timeout_ms' },
  { { chat_ms = 5.5 }, 'chat_ms' },
  { { refresh_ms = 1 / 0 }, 'refresh_ms' },
  { { calendar = false }, 'calendar' },
  { { calendar = { days = 91 } }, 'calendar.days' },
  { { calendar = { provider = 'web' } }, 'calendar.provider' },
  { { calendar = { self_emails = { hidden = true } } }, 'calendar.self_emails' },
  { { calendar = { self_emails = { false } } }, 'calendar.self_emails' },
  { { markdown = { key = {} } }, 'markdown.key' },
  { { markdown = { keys = { task = 'g!' } } }, 'markdown.keys' },
}) do
  local ok, err = pcall(config.resolve, bad[1])
  assert(not ok and tostring(err):find(bad[2], 1, true), vim.inspect({ bad, err }))
end

local comp = require('compos')
local rpc = require('compos.rpc')
local controller = require('compos.controller')
rpc.request = function()
  error('setup made a daemon request')
end
local new, session = controller.new
controller.new = function(resolved)
  session = new(resolved)
  return session
end
comp.setup(opts)
assert(rpc.socket() == opts.socket and session.dash_hide_images)
assert(not pcall(comp.setup, { socket = ' ' }) and rpc.socket() == opts.socket)
local function count()
  return #api.nvim_get_autocmds({ group = 'ComposNvim' })
end
local n = count()
comp.setup(opts)
assert(n > 0 and count() == n)
session.open = function(_, target, tab)
  assert(target == 'Hiring' and tab == 'Pending')
  session.opened = true
end
comp.jobs()
assert(session.opened)
print('compos.nvim configuration tests passed')
