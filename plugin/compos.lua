if vim.g.loaded_compos_nvim then
  return
end
vim.g.loaded_compos_nvim = true
local cmd = vim.api.nvim_create_user_command
cmd('Compos', function(c)
  require('compos').open(c.args ~= '' and c.args or nil)
end, { nargs = '?', desc = 'Open Compos or switch workspace' })
cmd('ComposOverview', function(c)
  require('compos').overview(c.args)
end, {
  nargs = '?',
  complete = function(prefix)
    return vim.tbl_filter(function(opt)
      return vim.startswith(opt, prefix)
    end, { 'all' })
  end,
  desc = 'Open the Overview dashboard or ALL OPS command view',
})
cmd('ComposDesign', function(c)
  require('compos').design(c.args)
end, { nargs = '?', desc = 'Open or update the AI Dashboard Designer draft for this workspace' })
cmd('ComposFocus', function(c)
  require('compos').focus(c.args)
end, {
  nargs = '?',
  complete = function(prefix)
    return vim.tbl_filter(function(opt)
      return vim.startswith(opt, prefix)
    end, { 'rail', 'inbox', 'board', 'detail', 'pair', 'off' })
  end,
  desc = 'Toggle focus zoom on a Compos pane',
})
cmd('ComposInbox', function()
  require('compos').inbox()
end, { desc = 'Open requests and blockers from all Compos workspaces' })
cmd('ComposApply', function()
  require('compos').apply()
end, { desc = 'Apply to the selected job and submit once when verified' })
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

cmd('ComposView', function(c)
  if not vim.tbl_contains(require('compos.chatbar').levels, c.args) then
    return vim.notify('Use :ComposView summary, info or log', vim.log.levels.WARN)
  end
  if not require('compos').chat_view(c.args) then
    vim.notify('Select a Compos chat first', vim.log.levels.INFO)
  end
end, {
  nargs = 1,
  complete = function(prefix)
    return vim.tbl_filter(function(level)
      return vim.startswith(level, prefix)
    end, require('compos.chatbar').levels)
  end,
  desc = 'Set the selected Compos chat view',
})
cmd('ComposModel', function(c)
  require('compos').model(c.args)
end, { nargs = '?', desc = 'Switch model, effort, backend or saved preset for the active Compos chat' })

cmd('ComposResearch', function(c)
  require('compos').research(c.args)
end, { nargs = '?', desc = 'Open a research dashboard' })
cmd('ComposMeetings', function()
  require('compos').meetings()
end, { desc = 'Open upcoming meetings' })
cmd('ComposPeople', function()
  require('compos').meetings('People')
end, { desc = 'Open reviewed profiles and Exa lookup' })
cmd('ComposCalendarConnect', function()
  require('compos').calendar_connect()
end, { desc = 'Connect Apple Calendar with confirmation' })
cmd('ComposGoogleConnect', function()
  require('compos').google_connect()
end, { desc = 'Connect Google Calendar through Compos with read-only access' })
