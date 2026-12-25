local M = {}
local navigation = {
  '  NAVIGATE',
  '  j k         Move between rows             Tab / Shift+Tab   Cycle panes',
  '  [t ]t       Previous / next view          1 … 9             Board views',
  '  Enter       Open or focus details         Backspace         Back to board',
  '  /           Filter this list              Esc               Clear filter',
  '  r           Refresh outside Files         q                 Close / back',
  '  [w ]w       Previous / next workspace     gw                All workspaces',
  '  o           Add a folder',
  '',
  '  APPS',
  '  :ComposPick packages   Inspect packages   :ComposPick   Find an app',
  '  :ComposPackages        Live manager       :ComposApps   App registry',
  '  :ComposApp <command>   Run M-x             :ComposDemo   Try a sample',
  '',
  '  EXPLORE    gV or :ComposExplore [brief]',
  '  j k         Pick in index                 Enter     Open item / link',
  '  [i ]i       Previous / next item          [f ]f     Switch photos',
  '  gx          Map, Wikipedia or local note  BS        Show index',
  '  i           Ask about the selection       e         Edit source',
  '  gD          Plan the collection           gO        Overview',
  '',
  '  COCKPIT AND FOCUS',
  '  gO          Overview / AI Dashboard gD                Design / update Markdown dash',
  '  gG          Ontology Graph          gA                ALL OPS global command',
  '  [[ / ]]     Jump dashboard sections Enter / za        Fold section or preview image',
  '  zM / zR     Fold / unfold all       I                 Toggle inline images',
  '  gx          Open link on line/list  P                 Toggle optional HTML preview',
  '  gp          Pin / unpin chat        [p / ]p           HTML page prev / next',
  '  e           Edit Dashboard/dashboard.md               (live auto-reloads on save)',
  '  z / <C-w>z  Maximize current pane   Z                 Split-Focus pair',
  '  1 … 4       Swap pane while zoomed  (1=Spaces 2=Inbox 3=Canvas 4=Chat)',
  '  [a / ]a     Cycle active chat       [f / ]f           Cycle visual figures',
  '  K           Entity / claim dossier  X                 Red-team claim brief',
  '  G           Target OSINT dossier brief',
  '',
  '  MARKDOWN   Overview or a Markdown file preview',
}

local commands = {
  { 'menu', 'Actions at cursor' },
  { 'peek', 'Peek at evidence and agent' },
  { 'ask', 'Ask about a motion or selection' },
  { 'task', 'Create or visit linked task' },
  { 'agent', 'Assign or visit agent' },
  { 'outline', 'Heading picker' },
  { 'previous', 'Previous unchecked item' },
  { 'next', 'Next unchecked item' },
  { 'edit', 'Stage line or cell edit' },
  { 'apply', 'Apply edit' },
  { 'discard', 'Discard edit' },
  { 'copy', 'Yank Markdown or proposal' },
  { 'sort', 'Sort Overview table' },
  { 'filter', 'Filter Overview table' },
  { 'link', 'Open link' },
  { 'file', 'Open local file' },
  { 'redo', 'Redo Markdown edit' },
  { 'mouse', 'Open context menu' },
}

local other = {
  '  i           Ask about this row            e         Edit source at cursor',
  '  Enter       Check, edit cell, follow link or review a pending edit',
  '  u           Undo Markdown edit            Esc       Reset table view',
  '  gK          Overview dossier',
  '',
  '  INBOX',
  '  gb          All workspaces                 gB                Blocked here',
  '  Enter       Go to request                  q                 Hide inbox',
  '  i           Answer the question            Ctrl+C            Permission',
  '',
  '  TASKS',
  '  c           New task                      +                 Child task',
  '  a           Track an HTTPS link           N                 Append note',
  '  u           Change state                  R                 Rename task',
  '  d           Complete / confirm applied / reopen',
  '  m           Assign to an agent after confirmation',
  '  f           Apply and submit once on the configured jobs board',
  '  F           Prepare a draft only          gb                Inbox',
  '  s           Draft a search for roles open to applicants in India',
  '',
  '  RESEARCH AND MEETINGS',
  '  D           Start a research draft        e                 Edit report',
  '  p           Search a public profile       s                 Review source',
  '  gx          Open source or local media    i                 Draft a brief',
  '  A           Add a public link directly, without a search',
  '  Esc         Clear filter or leave search results',
  '',
  '  CHATS AND FILES',
  '  i           Reply or ask about this row   C                 New chat',
  '  [v / ]v     Previous / next chat view     Summary · Info · Log',
  '  Enter / za  Expand or collapse thoughts, tool calls and results in chat',
  '  i           Choose or type a live answer, or draft a task answer',
  '  Ctrl+C      Review a permission in the selected chat (Normal mode)',
  '  Ctrl+Y      Allow once in review          Ctrl+N            Deny once',
  '  x           Interrupt a working agent after confirmation',
  '  Alt+s       Steer running turn from composer (:ComposSteer / :ComposUnqueue)',
  '  Alt+p/n     Cycle prompt history in composer  Alt+v  Paste clipboard image',
  '  Alt+/       Insert /skill in composer         *      Star chat in Agents',
  '  .           Hide or show attached chats in Agents',
  '  M           Switch model/backend/effort across all connectors (:ComposModel)',
  '              Also works in the draft composer (M in Normal, Alt+m in Insert)',
  '  Commands    :ComposArchive  :ComposCompact  :ComposUnstick  :ComposReset',
  '              :ComposRetitle  :ComposCwd      :ComposHeal     :ComposUsage',
  '              :ComposMode     :ComposPermMode :ComposSkill    :ComposStar',
  '              :ComposKillRuntime              :ComposRefreshTools',
  '              :ComposAttach[!] <img|clear>    :ComposPasteImage',
  '              :\'<,\'>ComposSend [prompt]       Send selection from any buffer',
  '  e           Edit selected file in Neovim  y                 Copy link/path',
  '  Files only  h Parent / collapse   l Open / expand   H Hidden files',
  '              r Rename   d Delete   R Refresh   E Snacks Explorer',
  '  HTML / PDF  [p ]p Previous / next page   P Switch between page and text',
  '              gx Open original in default browser or PDF viewer',
  '  Ctrl+S      Review answer or send draft   Enter in Insert   New line',
  '  Esc then q  Hide the draft without sending it',
  '',
  '  Your desktop session stays independent. Closing this tab never stops',
  '  an agent. Use desktop Compos for unverified requests and other grants.',
}

function M.lines(config)
  local keys = require('compos.md_keys')
  local lines = vim.list_extend({}, navigation)
  local column
  for _, pair in ipairs(commands) do
    local key = keys.get(config, pair[1])
    if key then
      local entry = ('  %-12s%s'):format(key, pair[2])
      if column and vim.fn.strdisplaywidth(column) < 41 then
        lines[#lines + 1] = ('%-41s%s'):format(column, entry)
        column = nil
      else
        if column then
          lines[#lines + 1] = column
        end
        column = entry
      end
    end
  end
  if column then
    lines[#lines + 1] = column
  end
  local ask = keys.get(config, 'ask')
  if ask then
    lines[#lines + 1] = ('  %sip  Ask about a paragraph     V then %s  Ask about selected rows'):format(
      ask,
      ask
    )
  end
  return vim.list_extend(lines, other)
end

return M
