-- Run via tests/lazy_install.sh so setup and the package cache stay isolated.
local api = vim.api
local repo = 'pscyk/compos.nvim'
local root = assert(vim.uv.fs_realpath(vim.fn.stdpath('data') .. '/lazy/compos.nvim'))
-- Nothing external is available, including Node, Playwright, a browser or CLI.
vim.env.PATH = vim.env.HOME .. '/no-executables'
local custom = vim.env.HOME .. '/configured.sock'
local spec = arg[1] == 'opts' and { repo, opts = { socket = custom } } or repo
vim.opt.rtp:prepend(vim.env.LAZY_PATH)
vim.o.loadplugins = true
require('lazy').setup({ spec }, {
  local_spec = false,
  install = { missing = false },
  checker = { enabled = false },
  change_detection = { enabled = false },
  rocks = { enabled = false },
})

local function commands()
  local names = vim.tbl_keys(api.nvim_get_commands({ builtin = false }))
  return vim.tbl_filter(function(name)
    return vim.startswith(name, 'Compos')
  end, names)
end

assert(#require('lazy').plugins() == 2, 'Unexpected plugin dependency')
assert(not package.loaded.compos and not vim.g.loaded_compos_nvim, 'Compos loaded during startup')
local retired = {
  'node_modules',
  'package.json',
  'package-lock.json',
  'live_input.lua',
  'live_runtime.lua',
  'live_screen.lua',
  'live_transport.lua',
}
local stale = vim.fs.find(function(name)
  return name:match('%.cjs$') or vim.tbl_contains(retired, name)
end, { path = root })[1]
assert(not stale, 'Unexpected browser artifact: ' .. tostring(stale))
assert(not vim.uv.fs_stat(root .. '/lua/compos/support/live'), 'Obsolete browser client directory')
local proxies = commands()
for _, name in ipairs({
  'Compos',
  'ComposDemo',
  'ComposApp',
  'ComposApps',
  'ComposPackages',
  'ComposPick',
  'ComposAction',
  'ComposKey',
  'ComposPrompt',
  'ComposAppReload',
  'ComposAppDiff',
  'ComposLiveClose',
}) do
  assert(vim.tbl_contains(proxies, name), 'Missing lazy.nvim handler for :' .. name)
end
-- Exercises a real command without starting a workspace or reaching a daemon.
if arg[1] == 'keys' then
  vim.keymap.set('n', '<F7>', '<Plug>(ComposInlineLine)')
  vim.api.nvim_feedkeys(vim.keycode('<F7>'), 'mx', false)
elseif arg[1] == 'minimal' then
  vim.cmd.ComposAction()
else
  vim.cmd.ComposClose()
end
assert(vim.g.loaded_compos_nvim and package.loaded.compos, 'Command did not load Compos')
assert(#api.nvim_get_autocmds({ group = 'ComposNvim' }) > 0, 'Compos setup did not run')
assert(require('compos.rpc').socket() == (arg[1] == 'opts' and custom or vim.env.COMPOS_NVIM_SOCKET))
assert(vim.deep_equal(vim.fn.sort(proxies), vim.fn.sort(commands())), 'lazy.lua and plugin commands differ')

-- Only the RPC replies are synthetic. Exercise the packaged Scheme paths,
-- native renderer, buffer and close command without optional image support.
if arg[1] == 'minimal' then
  local rpc = require('compos.rpc')
  local original, request = api.nvim_get_current_buf(), rpc.request
  local function bundled(expr, relative)
    local path = root .. '/' .. relative
    assert(vim.fn.filereadable(path) == 1 and expr:find(rpc.str(path), 1, true), 'Missing ' .. relative)
  end
  local closed = false
  rpc.request = function(expr, cb)
    if expr:find("'new ", 1, true) then
      bundled(expr, 'lua/compos/support/app.scm')
      return cb(nil, 'f-lazy')
    elseif expr:find("'open ", 1, true) then
      bundled(expr, 'examples/operations-preview/operations-preview.scm')
      local row = { id = 1, uid = 2, rect = { 0, 0, 1, 1 }, ro = true, name = 'Demo', text = 'Native pane' }
      return cb(nil, { frame = 'f-lazy', active = 1, windows = { row } })
    end
    assert(expr:find("'close ", 1, true), 'Unexpected RPC during lazy.nvim smoke test')
    closed = true
    cb(nil, true)
  end
  vim.cmd.ComposDemo()
  assert(vim.bo.filetype == 'compos-app' and vim.fn.search('Native pane', 'cnw') > 0, 'No native demo pane')
  assert(
    not package.loaded.image and not pcall(require, 'image'),
    'Expected a bare runtime without image.nvim'
  )
  vim.cmd.ComposLiveClose()
  rpc.request = request
  assert(
    closed and api.nvim_get_current_buf() == original,
    'Demo did not release its frame and restore the buffer'
  )
end

local doc = root .. '/doc'
vim.cmd.helptags(vim.fn.fnameescape(doc))
for _, tag in ipairs({
  'compos.nvim',
  'compos-options',
  'compos-markdown',
  'compos-inline',
  'compos-explore',
  'compos-live',
  ':ComposAction',
  ':ComposAppDiff',
  'compos-commands',
}) do
  vim.cmd.help(tag)
  assert(vim.bo.filetype == 'help' and vim.fn.expand('%:t') == 'compos.nvim.txt')
  vim.cmd.helpclose()
end
local help = table.concat(vim.fn.readfile(doc .. '/compos.nvim.txt'), '\n')
for _, name in ipairs({ 'ComposLiveInstall', 'ComposOpenLink' }) do
  assert(not vim.tbl_contains(proxies, name) and not help:find(':' .. name, 1, true), 'Obsolete :' .. name)
end
local tags = table.concat(vim.fn.readfile(doc .. '/tags'), '\n')
for _, command in ipairs(proxies) do
  assert(tags:find(':' .. command .. '\t', 1, true), 'Missing help tag for :' .. command)
end
print(('lazy.nvim %s spec passed (%d commands)'):format(arg[1], #proxies))
