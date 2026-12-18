local api = vim.api
local style = require('compos.style')
local chatbar = require('compos.chatbar')
local M = {}
local panes = { 'rail', 'board', 'detail', 'composer', 'inbox' }

local function buffer(s, pane)
  local b = s.buffers[pane]
  if b and api.nvim_buf_is_valid(b) then
    return b
  end
  b = api.nvim_create_buf(false, true)
  s.buffers[pane] = b
  vim.b[b].compos_pane = pane
  api.nvim_buf_set_name(b, ('compos://%d/%s'):format(b, pane))
  vim.bo[b].buftype = 'nofile'
  vim.bo[b].bufhidden = 'hide'
  vim.bo[b].swapfile = false
  vim.bo[b].undofile = false
  vim.bo[b].modeline = false
  vim.bo[b].filetype = pane == 'composer' and 'compos-input' or 'compos'
  vim.bo[b].modifiable = pane == 'composer'
  s.mappings(b, pane)
  return b
end

function M.valid(s, pane)
  local w = s.wins[pane]
  return w
    and api.nvim_win_is_valid(w)
    and api.nvim_win_get_buf(w) == s.buffers[pane]
    and api.nvim_win_get_tabpage(w) == s.page
end

function M.focus(s, pane)
  if M.valid(s, pane) and api.nvim_get_current_tabpage() == s.page then
    api.nvim_set_current_win(s.wins[pane])
    return true
  end
end

local function status(s, pane)
  local keys = '%#ComposStatusKey#'
  local text = '%#ComposStatus#'
  local answering = s.compose and s.compose.question
  local hint = ({
    inbox = ' Enter ' .. text .. 'open  ' .. keys .. 'q ' .. text .. 'hide',
    rail = ' Tab ' .. text .. 'focus  ' .. keys .. 'o ' .. text .. 'folder',
    board = ' [t ]t '
      .. text
      .. 'views  '
      .. keys
      .. 'c '
      .. text
      .. 'task  '
      .. keys
      .. 'a '
      .. text
      .. 'link  '
      .. keys
      .. '? '
      .. text
      .. 'keys',
    detail = require('compos.questions').current(s)
        and (' i ' .. text .. 'answer  ' .. keys .. 'q ' .. text .. 'back')
      or ' i ' .. text .. 'chat  ' .. keys .. 'e ' .. text .. 'edit  ' .. keys .. 'q ' .. text .. 'back',
    composer = ' Ctrl+s '
      .. text
      .. (answering and 'review  ' or 'send  ')
      .. keys
      .. 'Esc '
      .. text
      .. 'normal  '
      .. keys
      .. 'q '
      .. text
      .. 'hide',
  })[pane]
  if
    pane == 'board'
    and s.group
    and s.group.name == 'Job Applications'
    and s.task
    and s.task.project == 'applications'
    and vim.tbl_contains({ 'Pending', 'Blocked', 'Review' }, s.tab)
  then
    if require('compos.jobs').verify(s.task) then
      hint = ' ' .. text .. 'Check receipt  ' .. keys .. 'd ' .. text .. 'record only'
    elseif require('compos.questions').current(s) then
      hint = ' i ' .. text .. 'answer  ' .. keys .. 'gb ' .. text .. 'inbox'
    else
      hint = ' f '
        .. text
        .. 'apply + submit  '
        .. keys
        .. 'F '
        .. text
        .. 'draft only  '
        .. keys
        .. 'i '
        .. text
        .. 'chat'
    end
  end
  if s.tab == 'Files' and pane == 'board' then
    hint = ' h/l '
      .. text
      .. 'tree  '
      .. keys
      .. 'r '
      .. text
      .. 'rename  '
      .. keys
      .. 'd '
      .. text
      .. 'delete  '
      .. keys
      .. 'E '
      .. text
      .. 'explorer  '
      .. keys
      .. 'R '
      .. text
      .. 'refresh'
  end
  if pane == 'board' or pane == 'detail' then
    local hints = {
      Research = { 'D', 'research', 'gx', 'sources', 'e', 'edit' },
      Meetings = { 'p', 'person', 'gx', 'links', 'i', 'brief' },
      People = { 'p', 'search', 's', 'review', 'gx', 'open' },
    }
    local h = hints[s.tab]
    if h then
      hint = ' '
        .. h[1]
        .. ' '
        .. text
        .. h[2]
        .. '  '
        .. keys
        .. h[3]
        .. ' '
        .. text
        .. h[4]
        .. '  '
        .. keys
        .. h[5]
        .. ' '
        .. text
        .. h[6]
    end
  end
  if pane == 'detail' and s.tab == 'Files' and s.document then
    local doc = s.document
    hint = ' gx ' .. text .. 'open  ' .. keys .. 'q ' .. text .. 'back'
    local html = doc.kind == 'html'
    if (html and doc.html) or (doc.result and doc.result.png and doc.result.text ~= '') then
      local toggle = doc.source and 'render' or html and 'source' or 'text'
      hint = ' P ' .. text .. toggle .. '  ' .. keys .. hint
    end
    if (doc.pages or 1) > 1 and not (html and doc.source) then
      hint = ' [p ]p ' .. text .. 'page  ' .. keys .. hint
    end
  end
  local label = ({
    inbox = 'INBOX',
    rail = 'SPACES',
    board = 'BOARD',
    detail = ({ Research = 'REPORT', Meetings = 'BRIEF', People = 'PERSON' })[s.tab] or 'DETAIL',
    composer = answering and 'ANSWER' or 'DRAFT',
  })[pane]
  return '%#ComposStatusActive# ' .. label .. ' ' .. keys .. hint .. '%=' .. text .. ' '
end

-- Only rewrite the bars that actually changed. Board refreshes and
-- streaming transcript updates run at different intervals.
function M.status(s, only)
  for _, pane in ipairs(panes) do
    if (not only or only == pane) and M.valid(s, pane) then
      local w = s.wins[pane]
      local window = vim.wo[w]
      local chat = pane == 'detail' and s.chat
      local width = api.nvim_win_get_width(w)
      local header = chat and chatbar.header(s, width) or ''
      if pane == 'detail' and s.file and (vim.b[s.buffers.detail].compos_preview or s.document) then
        header = require('compos.documents').header(s)
      end
      local footer = chat and chatbar.footer(s, width) or status(s, pane)
      if window.winbar ~= header then
        window.winbar = header
      end
      if window.statusline ~= footer then
        window.statusline = footer
      end
    end
  end
end

local function configure(s, pane, w)
  s.wins[pane] = w
  local o = vim.wo[w]
  o.number = false
  o.relativenumber = false
  o.signcolumn = 'no'
  o.foldcolumn = '0'
  o.statuscolumn = ''
  o.foldenable = false
  o.list = false
  o.fillchars = 'eob: '
  o.spell = false
  o.cursorline = pane == 'board' or pane == 'rail'
  o.wrap = pane == 'composer' or vim.b[s.buffers[pane]].compos_preview ~= nil
  o.linebreak = o.wrap
  o.conceallevel = 0
  if pane == 'detail' then
    o.concealcursor = ''
  end
  o.colorcolumn = ''
  o.winbar = ''
  o.winhighlight = style.winhighlight
  o.scrolloff = 2
  M.status(s, pane)
end

-- Reuse one buffer per kind. The window and the detail keymaps stay put.
function M.detail_buffer(s, lang)
  local win, old = s.wins.detail, s.buffers.detail
  local previous = vim.b[old].compos_preview
  if previous == lang then
    return
  end
  s.detail_buffers = s.detail_buffers or {}
  s.detail_buffers[previous or 'plain'] = old
  s.buffers.detail = s.detail_buffers[lang or 'plain']
  local buf = buffer(s, 'detail')
  if lang and not vim.b[buf].compos_preview then
    require('compos.preview_text').attach(buf, lang)
    vim.b[buf].compos_preview = lang
  end
  api.nvim_win_set_buf(win, buf)
  configure(s, 'detail', win)
end

function M.active(s)
  return s.page and api.nvim_tabpage_is_valid(s.page) and s.page == api.nvim_get_current_tabpage()
end

function M.open(s)
  style.setup()
  if s.page and not M.valid(s, 'board') then
    s:detach()
    M.cleanup(s)
  end
  if s.page and api.nvim_tabpage_is_valid(s.page) and M.valid(s, 'board') then
    api.nvim_set_current_tabpage(s.page)
    return
  end
  s.wins = {}
  vim.cmd('tab sbuffer ' .. buffer(s, 'board'))
  s.page = api.nvim_get_current_tabpage()
  configure(s, 'board', api.nvim_get_current_win())
end

local function drop(s, pane)
  if M.valid(s, pane) and #api.nvim_tabpage_list_wins(s.page) > 1 then
    api.nvim_win_close(s.wins[pane], true)
  end
  s.wins[pane] = nil
end

local function add(s, pane, base, side)
  if not M.valid(s, pane) then
    local win = api.nvim_open_win(buffer(s, pane), false, { split = side, win = s.wins[base] })
    configure(s, pane, win)
  end
  return s.wins[pane]
end

function M.resize(s)
  if not M.active(s) or not M.valid(s, 'board') or s.sizing then
    return
  end
  s.sizing = true
  local ok, why = pcall(function()
    local total = vim.o.columns
    local was_small = s.small
    local focused = api.nvim_get_current_win()
    local restore
    s.narrow = total < 138
    s.small = total < 96
    if was_small ~= nil and was_small ~= s.small then
      for _, pane in ipairs({ 'composer', 'detail' }) do
        if s.wins[pane] == focused and M.valid(s, pane) then
          restore = { pane, api.nvim_win_get_cursor(focused) }
          if pane == 'detail' then
            s.show_detail = true
          end
        end
        drop(s, pane)
      end
    end
    local inbox_base = s.narrow and 'board' or 'rail'
    if s.inbox_base ~= inbox_base or not s.inbox_open or vim.o.lines < 12 then
      drop(s, 'inbox')
    end
    if s.narrow then
      drop(s, 'rail')
    else
      add(s, 'rail', 'board', 'left')
    end
    if s.small and (not s.show_detail or s.composing) then
      drop(s, 'detail')
    else
      add(s, 'detail', 'board', s.small and 'below' or 'right')
    end
    if s.composing then
      local base = M.valid(s, 'detail') and 'detail' or 'board'
      local win = add(s, 'composer', base, 'below')
      api.nvim_win_set_height(win, math.max(3, math.min(10, math.floor(vim.o.lines * 0.24))))
    else
      drop(s, 'composer')
    end
    if s.inbox_open and vim.o.lines >= 12 and not (s.small and s.composing) then
      local win = add(s, 'inbox', inbox_base, 'below')
      s.inbox_base = inbox_base
      api.nvim_win_set_height(win, math.max(4, math.floor(vim.o.lines * (s.narrow and 0.31 or 0.45))))
    else
      drop(s, 'inbox')
    end
    if not s.narrow then
      api.nvim_win_set_width(s.wins.rail, math.min(42, math.floor(total * 0.22)))
    end
    if not s.small then
      local left = total - (M.valid(s, 'rail') and api.nvim_win_get_width(s.wins.rail) + 1 or 0)
      api.nvim_win_set_width(s.wins.board, math.floor(left * 0.47))
    end
    if restore and M.focus(s, restore[1]) then
      api.nvim_win_set_cursor(s.wins[restore[1]], restore[2])
    end
    M.status(s)
  end)
  s.sizing = false
  if not ok then
    vim.notify('Compos layout: ' .. tostring(why), vim.log.levels.WARN)
  end
end

-- A native :q or :edit can remove the board independently of :ComposClose.
-- Never change the current tab or close an unrelated editor window here.
function M.cleanup(s)
  if s.page and api.nvim_tabpage_is_valid(s.page) then
    for _, p in ipairs({ 'composer', 'detail', 'inbox', 'rail' }) do
      drop(s, p)
    end
    if #api.nvim_tabpage_list_wins(s.page) == 1 then
      local w = api.nvim_tabpage_list_wins(s.page)[1]
      local b = api.nvim_win_get_buf(w)
      if vim.tbl_contains(s.buffers, b) and vim.b[b].compos_pane then
        if #api.nvim_list_tabpages() > 1 then
          api.nvim_win_close(w, true)
        else
          api.nvim_win_set_buf(w, api.nvim_create_buf(true, false))
        end
      end
    end
  end
  s.wins = {}
  s.page = nil
end

function M.close(s)
  -- Never close a user-created split or an unrelated file in our tab.
  local keep = {}
  for _, w in ipairs(api.nvim_tabpage_list_wins(s.page)) do
    if not vim.b[api.nvim_win_get_buf(w)].compos_pane then
      keep[w] = true
    end
  end
  if next(keep) then
    for _, p in ipairs(panes) do
      drop(s, p)
    end
  elseif #api.nvim_list_tabpages() > 1 then
    vim.cmd('tabclose')
  else
    for _, p in ipairs({ 'composer', 'detail', 'inbox', 'rail' }) do
      drop(s, p)
    end
    vim.cmd('enew')
  end
  s.wins = {}
  s.page = nil
end

function M.popup(lines, title)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].modeline = false
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  local width = math.max(12, math.min(76, vim.o.columns - 6))
  local height = math.max(2, math.min(#lines, vim.o.lines - 6))
  local win = api.nvim_open_win(buf, true, {
    relative = 'editor',
    border = 'rounded',
    style = 'minimal',
    title = title or ' Compos · keys ',
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2) - 1),
  })
  vim.wo[win].winhighlight = 'Normal:ComposNormal,FloatBorder:ComposMint,FloatTitle:ComposAccent'
  for _, key in ipairs({ 'q', '<Esc>', '?', '<C-c>' }) do
    vim.keymap.set('n', key, function()
      api.nvim_win_close(win, true)
    end, { buffer = buf, nowait = true })
  end
  return win, buf
end
return M
