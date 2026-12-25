local M = {}
function M.check()
  local h = vim.health
  h.start('Compos Neovim client')
  if vim.fn.has('nvim-0.12') == 1 then
    h.ok('Neovim ' .. tostring(vim.version()))
  else
    h.warn('This client is tested on Neovim 0.12.2')
  end
  local live, problem = require('compos.live_runtime').argv()
  if live then
    h.ok('Playwright helper installed for :ComposApp')
  else
    h.info('Optional interactive apps: ' .. problem)
  end
  if vim.fn.executable('jq') == 1 then
    h.ok('jq available for expanded JSON results')
  else
    h.warn('Install jq to inspect JSON tool results')
  end
  if vim.treesitter.language.add('markdown_inline') then
    h.ok('Markdown inline parser available')
  else
    h.info('Inline Markdown will appear as plain text')
  end
  local ok, backend = require('compos.media').available()
  if ok then
    h.ok('Local image preview · ' .. backend)
  else
    h.warn(backend)
  end
  local installed, md = pcall(require, 'render-markdown')
  if installed and type(md.render) == 'function' and vim.treesitter.language.add('markdown') then
    h.ok('Markdown preview · render-markdown.nvim')
  else
    h.info('Markdown preview · built-in formatting')
  end
  if require('compos.documents').html_available() then
    h.ok('HTML preview · local WebKit')
  else
    h.info('HTML source only. Build the WebKit helper on macOS to preview pages.')
  end
  for _, cmd in ipairs({ 'pdfinfo', 'pdftoppm', 'pdftotext' }) do
    if vim.fn.executable(cmd) == 1 then
      h.ok('PDF preview · ' .. cmd)
    else
      h.info('Install Poppler for ' .. cmd)
    end
  end
  local exa = require('compos.people')
  if exa.configured() then
    h.info('Profile search · ' .. exa.provider() .. ' on request')
  else
    h.warn('curl missing for Exa')
  end
  local rpc = require('compos.rpc')
  local path = rpc.socket()
  h.info('Socket ' .. path)
  if (vim.uv.fs_stat(path) or {}).type ~= 'socket' then
    h.error('No Compos socket. Start the local daemon or check COMPOS_NVIM_SOCKET.')
    return
  end
  local done, problem
  local cancel = rpc.request(
    [[
    (list 'groups (boundp 'group-list)
          'tasks (and (boundp 'todo-get) (boundp 'todo-tasks) (boundp 'todo-create))
          'agents (and (boundp 'agent-blocks) (boundp 'chat-record) (boundp 'agent--tool-block) (boundp 'chat-list) (boundp 'chat-state) (boundp 'agent-chat-context-once) (boundp 'llm-session-send!) (boundp 'agent-note-turn-source!))
          'archives (boundp 'chats-archived-rows)
          'events (and (boundp 'compos-nvim-watch-v1) (boundp 'compos-nvim-unwatch-v1))
          'recall (boundp 'recall-note)
          'learned (if (boundp 'fast-learned-names) (length (fast-learned-names)) 0)
          'providers (if (boundp 'google-accounts) (length (google-accounts)) 0)
          'charts (boundp 'chart-svg) 'html (boundp 'html-edit!) 'orchestration (boundp 'orchestrate!)
          'calendar (boundp 'calendar-events) 'google (boundp 'google-accounts)
          'forms (and (boundp 'skills) (and (assoc "background-forms" (skills)) #t)))
  ]],
    function(err, data)
      problem = err
      done = data or {}
    end,
    { timeout_ms = 2500 }
  )
  if not vim.wait(3000, function()
    return done ~= nil
  end, 10) then
    if cancel then
      cancel()
    end
    h.error('Timed out waiting for Compos')
    return
  end
  if problem then
    h.error(problem)
    return
  end
  for _, k in ipairs({ 'groups', 'tasks', 'agents', 'archives' }) do
    if done[k] then
      h.ok('Daemon supports ' .. k)
    else
      h.error('Missing Compos APIs for ' .. k)
    end
  end
  for _, k in ipairs({ 'charts', 'html', 'orchestration', 'calendar', 'google' }) do
    if done[k] then
      h.ok('Compos package loaded · ' .. k)
    else
      h.info('Optional Compos package unavailable · ' .. k)
    end
  end
  if not done.events then
    h.info('Workspace events v1 unavailable · using polling')
  elseif require('compos').status().workspace_events then
    h.ok('Workspace events v1 active')
  else
    h.info('Workspace events v1 available · no active subscription')
  end
  if done.recall then
    h.ok('Recall · ' .. done.learned .. ' learned functions')
  else
    h.info('Optional Recall is missing. Load fast-code first.')
  end
  if done.google then
    h.info('Connected Google accounts in Compos · ' .. done.providers)
  end
  if done.forms then
    h.ok('background-forms is discoverable')
  else
    h.info('Optional background-forms skill is absent. Review job drafts before sending.')
  end
end
return M
