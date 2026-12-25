-- Run via tests/lazy_install.sh so setup and the package cache stay isolated.
local api = vim.api
local repo = 'pscyk/compos.nvim'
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
local proxies = commands()
assert(vim.tbl_contains(proxies, 'Compos'), 'Missing lazy.nvim command handlers')
-- Exercises a real command without starting a workspace or reaching a daemon.
if arg[1] == 'keys' then
  vim.keymap.set('n', '<F7>', '<Plug>(ComposInlineLine)')
  vim.api.nvim_feedkeys(vim.keycode('<F7>'), 'mx', false)
else
  vim.cmd.ComposClose()
end
assert(vim.g.loaded_compos_nvim and package.loaded.compos, 'Command did not load Compos')
assert(#api.nvim_get_autocmds({ group = 'ComposNvim' }) > 0, 'Compos setup did not run')
assert(require('compos.rpc').socket() == (arg[1] == 'opts' and custom or vim.env.COMPOS_NVIM_SOCKET))
assert(vim.deep_equal(vim.fn.sort(proxies), vim.fn.sort(commands())), 'lazy.lua and plugin commands differ')
local doc = vim.fn.stdpath('data') .. '/lazy/compos.nvim/doc'
vim.cmd.helptags(vim.fn.fnameescape(doc))
for _, tag in ipairs({
  'compos.nvim',
  'compos-options',
  'compos-markdown',
  'compos-inline',
  'compos-explore',
  'compos-commands',
}) do
  vim.cmd.help(tag)
  assert(vim.bo.filetype == 'help' and vim.fn.expand('%:t') == 'compos.nvim.txt')
  vim.cmd.helpclose()
end
local tags = table.concat(vim.fn.readfile(doc .. '/tags'), '\n')
for _, command in ipairs(proxies) do
  assert(tags:find(':' .. command .. '\t', 1, true), 'Missing help tag for :' .. command)
end
print(('lazy.nvim %s spec passed (%d commands)'):format(arg[1], #proxies))
