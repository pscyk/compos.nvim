if vim.g.loaded_compos_nvim then
  return
end
vim.g.loaded_compos_nvim = true
local cmd = vim.api.nvim_create_user_command
cmd('Compos', function(c)
  require('compos').open(c.args ~= '' and c.args or nil)
end, { nargs = '?', desc = 'Open Compos or switch workspace' })
cmd('ComposJobs', function()
  require('compos').jobs()
end, { desc = 'Open the Job Applications board', force = true })
cmd('ComposFolder', function(c)
  require('compos').folder(c.args)
end, { nargs = '?', complete = 'dir', desc = 'Open or register a Compos workspace folder' })
cmd('ComposRefresh', function()
  require('compos').refresh()
end, { desc = 'Refresh the Compos dashboard' })
cmd('ComposClose', function()
  require('compos').close()
end, { desc = 'Close the Compos dashboard only' })
