local M = {}
function M.check()
  local h = vim.health
  h.start('Compos Neovim client')
  if vim.fn.has('nvim-0.12') == 1 then
    h.ok('Neovim ' .. tostring(vim.version()))
  else
    h.warn('This client is tested on Neovim 0.12.2')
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
  if done.forms then
    h.ok('background-forms is discoverable')
  else
    h.info('Optional background-forms skill is absent. Review job drafts before sending.')
  end
end
return M
