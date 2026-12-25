if vim.g.loaded_compos_nvim then
  return
end
vim.g.loaded_compos_nvim = true
local cmd = vim.api.nvim_create_user_command
cmd('Compos', function(c)
  require('compos').open(c.args ~= '' and c.args or nil)
end, { nargs = '?', desc = 'Open Compos or switch workspace' })
cmd('ComposDemo', function(c)
  require('compos').demo(c.args)
end, {
  desc = 'Open the bundled incident dashboard or editable field notes',
  nargs = '?',
  complete = function()
    return { 'notes' }
  end,
})
cmd('ComposApp', function(c)
  require('compos').app(c.args)
end, {
  nargs = '?',
  complete = function(prefix)
    return require('compos.catalog').complete(prefix)
  end,
  desc = 'Open a native app or run an exact Compos command',
})
cmd('ComposApps', function()
  require('compos').app('app-registry')
end, { desc = 'Browse the native Compos app registry' })
cmd('ComposPackages', function()
  require('compos').app('packages')
end, { desc = 'Manage packages in the native Compos frontend' })
cmd('ComposPick', function(c)
  local kind = c.fargs[1] or 'apps'
  if not vim.tbl_contains({ 'apps', 'packages', 'commands' }, kind) then
    return vim.notify('Use :ComposPick apps, packages or commands', vim.log.levels.WARN)
  end
  require('compos').pick(kind, table.concat(c.fargs, ' ', 2))
end, {
  nargs = '*',
  complete = function()
    return { 'apps', 'packages', 'commands' }
  end,
  desc = 'Search daemon packages, apps and commands in Neovim',
})
cmd('ComposAction', function()
  require('compos.live').actions()
end, { desc = 'Pick an action from the current Scheme buffer' })
cmd('ComposKey', function(c)
  require('compos.live').key(c.args)
end, { nargs = 1, desc = 'Send one Compos key to the current app pane' })
cmd('ComposPrompt', function()
  require('compos.live').prompt()
end, { desc = 'Answer or cancel the current Compos app prompt' })
cmd('ComposLiveClose', function(c)
  require('compos.live').close(c.bang)
end, { bang = true, desc = 'Close native app panes, ! keeps pending edits as unlinked buffers' })
cmd('ComposAppReload', function(c)
  require('compos.live').reload(c.bang)
end, { bang = true, desc = 'Reload the current app buffer from Compos' })
cmd('ComposAppDiff', function()
  require('compos.live').diff()
end, { desc = 'Compare local app edits with the current Compos text' })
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
cmd('ComposExplore', function(c)
  require('compos').explore(c.args)
end, { nargs = '*', desc = 'Browse a visual collection or draft a plan in the current workspace' })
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
end, { desc = 'Open the configured job applications board' })
cmd('ComposFolder', function(c)
  require('compos').folder(c.args)
end, { nargs = '?', complete = 'dir', desc = 'Open or register a Compos workspace folder' })
cmd('ComposRefresh', function()
  require('compos').refresh()
end, { desc = 'Refresh the Compos dashboard' })
cmd('ComposClose', function()
  require('compos').close()
end, { desc = 'Close the Compos dashboard only' })

cmd('ComposArchives', function(c)
  require('compos').history('archives', c.args)
end, {
  nargs = '?',
  complete = function()
    return { 'next', 'prev', 'first' }
  end,
  desc = 'Page archived Compos chats in Agents',
})
cmd('ComposOlder', function()
  require('compos').history('older')
end, { desc = 'Read earlier messages in this Compos chat' })
cmd('ComposLatest', function()
  require('compos').history('latest')
end, { desc = 'Return to the latest messages in this Compos chat' })
cmd('ComposResume', function()
  require('compos').history('resume')
end, { desc = 'Restore the selected archived Compos chat without sending' })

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
cmd('ComposSteer', function(c)
  require('compos').steer(c.args)
end, { nargs = '*', desc = 'Steer the running Compos chat turn with a message or oldest queued prompt' })
cmd('ComposUnqueue', function()
  require('compos').unqueue()
end, { desc = 'Pop the newest queued prompt back into the Neovim composer' })
cmd('ComposArchive', function()
  require('compos').archive()
end, { desc = 'Stop and archive the selected live Compos chat' })
cmd('ComposCompact', function()
  require('compos').compact()
end, { desc = 'Compact earlier turns in the selected live Compos chat' })
cmd('ComposUnstick', function()
  require('compos').unstick()
end, { desc = 'Clear a stuck working flag on the selected Compos chat' })
cmd('ComposReset', function()
  require('compos').reset()
end, { desc = 'Save archive and reset the selected live Compos chat' })
cmd('ComposMode', function(c)
  require('compos').mode(c.args)
end, { nargs = '?', desc = 'Switch backend session mode (e.g. plan, acceptEdits) on the selected chat' })
cmd('ComposAttach', function(c)
  require('compos').attach(c.args, c.bang)
end, {
  bang = true,
  nargs = '?',
  complete = 'file',
  desc = 'Attach a local image file to the current Compos chat draft (! clears staged)',
})
cmd('ComposPasteImage', function()
  require('compos').paste_image()
end, { desc = 'Paste a clipboard PNG image and attach it to the current Compos chat draft' })
cmd('ComposRetitle', function(c)
  require('compos').retitle(c.args)
end, { nargs = '*', desc = 'Rename the selected live Compos chat (blank asks the model)' })
cmd('ComposCwd', function(c)
  require('compos').cwd(c.args)
end, { nargs = '?', complete = 'dir', desc = 'Move the selected live Compos chat to a new working directory' })
cmd('ComposHeal', function()
  require('compos').heal()
end, { desc = 'Repair orphaned tool calls/results in the selected live Compos chat' })
cmd('ComposRefreshTools', function()
  require('compos').refresh_tools()
end, { desc = 'Adopt the editor live MCP/tool surface in the selected Compos chat' })
cmd('ComposKillRuntime', function()
  require('compos').kill_runtime()
end, { desc = 'Stop the agent runtime of the selected chat while keeping its transcript' })
cmd('ComposStar', function()
  require('compos').star()
end, { desc = 'Star or unstar the selected live Compos chat' })
cmd('ComposUsage', function()
  require('compos').usage()
end, { desc = 'Show token, cache hit-rate, context window, and cost breakdown for the chat' })
cmd('ComposPermMode', function(c)
  require('compos').perm_mode(c.args)
end, {
  nargs = '?',
  complete = function()
    return { 'approve', 'auto', 'ask' }
  end,
  desc = 'Cycle or set the per-chat permission mode (approve, auto, ask)',
})
cmd('ComposSkill', function(c)
  require('compos').skill(c.args)
end, { nargs = '?', desc = 'Browse Compos skills and insert /skill into the chat composer' })
cmd('ComposSend', function(c)
  require('compos').send_region(c.args, { line1 = c.line1, line2 = c.line2 })
end, {
  range = true,
  nargs = '*',
  desc = 'Send the selected lines from any buffer to the active Compos chat composer',
})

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
end, { desc = 'Choose access and connect Google Calendar through Compos' })

-- Ordinary buffers keep all their native keys. The plug targets are also
-- available for users who prefer to opt in with their own global mappings.
-- Ex ranges identify whole lines. Old Visual marks can have the same
-- line numbers, so only the Visual mapping requests exact characters.
cmd('ComposInline', function(c)
  require('compos').inline(c.args, { line1 = c.line1, line2 = c.line2 })
end, { range = true, nargs = '*', desc = 'Ask a Compos agent about the current line or a line range' })
cmd('ComposReply', function(c)
  local action, question = c.args:match('^%s*(%S*)%s*(.*)$')
  if question ~= '' and action ~= 'follow' then
    return vim.notify('Only :ComposReply follow takes a question.', vim.log.levels.WARN)
  end
  require('compos').reply(action, question)
end, {
  nargs = '*',
  desc = 'Act on the inline reply in this buffer',
  complete = function(prefix)
    return require('compos.inline').complete(prefix)
  end,
})
vim.keymap.set('n', '<Plug>(ComposInlineAsk)', function()
  return require('compos.operator').begin(function(kind)
    require('compos').inline(nil, { motion = kind })
  end)
end, { expr = true, silent = true, desc = 'Compos ask about a motion' })
vim.keymap.set('x', '<Plug>(ComposInlineAsk)', function()
  require('compos').inline(nil, { visual = vim.fn.mode() })
end, { silent = true, desc = 'Compos ask about a selection' })
vim.keymap.set('n', '<Plug>(ComposInlineLine)', function()
  local first = vim.api.nvim_win_get_cursor(0)[1]
  require('compos').inline(
    nil,
    { line1 = first, line2 = math.min(vim.api.nvim_buf_line_count(0), first + vim.v.count1 - 1) }
  )
end, { silent = true, desc = 'Compos ask about these lines' })
vim.keymap.set('n', '<Plug>(ComposInlineReply)', function()
  require('compos').reply()
end, { silent = true, desc = 'Compos inline reply actions' })
