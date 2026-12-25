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

function M.primary_pane(s)
  local z = s and s.zoom
  if z == 'rail' or z == 'inbox' or z == 'detail' then
    return z
  end
  return 'board'
end

local function any_valid(s)
  for _, p in ipairs({ 'board', 'detail', 'rail', 'inbox', 'composer' }) do
    if M.valid(s, p) then
      return p
    end
  end
end

local function literal(v)
  return (require('compos.view_text').clean(v):gsub('%%', '%%%%'))
end

local function pane_of(s, win)
  for _, p in ipairs(panes) do
    if s.wins[p] == win and M.valid(s, p) then
      return p
    end
  end
end

local function zoom_label(pane)
  return ({
    rail = 'SPACES',
    inbox = 'INBOX',
    board = 'CANVAS',
    detail = 'CHAT',
    pair = 'SPLIT FOCUS',
  })[pane] or 'FOCUS'
end

function M.zoom_bar(s, pane, width)
  local z = s.zoom
  if not z then
    return ''
  end
  local bar = '%#ComposZoomBar#'
  local dim = '%#ComposStatusDim#'
  local text = require('compos.view_text')
  local spaces_n = #(s.groups or {})
  local inbox_n = s.inbox_count or 0
  local chat_state = s.chat and text.clean(s.chat.state):lower() or ''
  local chat_dot = (chat_state == 'working' or chat_state == 'running') and '●'
    or chat_state == 'waiting' and '◷'
    or (chat_state == 'blocked' or chat_state == 'failed') and '!'
    or ''
  local detail_name = s.chat and 'Chat' or 'Detail'
  local pills
  if width >= 72 then
    pills = {
      { 'rail', '1:Spaces(' .. spaces_n .. ')', false },
      { 'inbox', inbox_n > 0 and ('2:Inbox(!' .. inbox_n .. ')') or '2:Inbox', inbox_n > 0 },
      { 'board', z == 'board' and '3:Canvas ★' or '3:Canvas', false },
      {
        'detail',
        '4:' .. detail_name .. (chat_dot ~= '' and ('(' .. chat_dot .. ')') or ''),
        chat_dot == '!',
      },
    }
  elseif width >= 44 then
    pills = {
      { 'rail', '1:Spc', false },
      { 'inbox', inbox_n > 0 and ('2:In!' .. inbox_n) or '2:In', inbox_n > 0 },
      { 'board', '3:Cnv', false },
      { 'detail', '4:' .. (s.chat and 'Cht' or 'Dtl'), chat_dot == '!' },
    }
  else
    pills = {
      { 'rail', '1', false },
      { 'inbox', '2', inbox_n > 0 },
      { 'board', '3', false },
      { 'detail', '4', chat_dot == '!' },
    }
  end
  local title = z == 'pair' and 'SPLIT FOCUS' or ('ZOOM: ' .. zoom_label(z))
  if z == 'detail' and not s.chat then
    title = 'ZOOM: DETAIL'
  end
  local hint = z == 'pair' and ' Z restore ' or ' z restore '
  local parts = { '%#ComposStatusActive# ' .. title .. ' ', bar }
  local used = text.width(' ' .. title .. ' ')
  if width >= 30 then
    parts[#parts + 1] = dim .. ' │ ' .. bar
    used = used + 3
  end
  local hint_w = text.width(hint)
  for _, p in ipairs(pills) do
    local is_active = z == p[1] or (z == 'pair' and (p[1] == 'board' or p[1] == 'detail'))
    local chunk = ' ' .. p[2] .. ' '
    local cw = text.width(chunk)
    if used + cw + 1 + (width >= 56 and hint_w or 0) <= width then
      local hl = is_active and '%#ComposZoomPillActive#'
        or p[3] and '%#ComposZoomAlert#'
        or '%#ComposZoomPill#'
      parts[#parts + 1] = hl .. literal(chunk) .. bar .. ' '
      used = used + cw + 1
    end
  end
  if width >= 56 and used + hint_w <= width then
    parts[#parts + 1] = '%=' .. dim .. hint
  end
  return table.concat(parts)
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
  local draft_mc = s.compose and not answering and s.compose.model_choice
  local draft_model = ''
  if type(draft_mc) == 'table' then
    if type(draft_mc.preset) == 'string' and draft_mc.preset ~= '' then
      draft_model = ' (' .. draft_mc.preset .. ')'
    else
      local mp = {}
      if type(draft_mc.model) == 'string' and draft_mc.model ~= '' then
        mp[#mp + 1] = draft_mc.model
      end
      if type(draft_mc.effort) == 'string' and draft_mc.effort ~= '' and draft_mc.effort ~= 'default' then
        mp[#mp + 1] = draft_mc.effort
      end
      if type(draft_mc.connector) == 'string' and draft_mc.connector ~= '' then
        mp[#mp + 1] = draft_mc.connector
      end
      if #mp > 0 then
        draft_model = ' (' .. table.concat(mp, ' · ') .. ')'
      end
    end
  end
  local imgs = s.compose and type(s.compose.images) == 'table' and #s.compose.images or 0
  local img_badge = imgs > 0 and (' (' .. imgs .. (imgs == 1 and ' image' or ' images') .. ')') or ''
  local steer_hint = s.compose
    and not answering
    and s.compose.id
    and s.chat
    and s.chat.id == s.compose.id
    and (s.chat.state == 'working' or s.chat.state == 'running')
    and (keys .. 'Alt+s ' .. text .. 'steer  ')
    or ''
  local composer_hint = ' Ctrl+s ' .. text .. (answering and 'review  ' or ('send' .. img_badge .. '  '))
  composer_hint = composer_hint .. steer_hint
  if not answering then
    composer_hint = composer_hint
      .. keys
      .. 'M '
      .. text
      .. 'model'
      .. draft_model
      .. '  '
      .. keys
      .. 'Alt+v '
      .. text
      .. 'img  '
  end
  composer_hint = composer_hint .. keys .. 'Esc ' .. text .. 'normal  ' .. keys .. 'q ' .. text .. 'hide'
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
    composer = composer_hint,
  })[pane]
  if
    pane == 'board'
    and require('compos.config').is_jobs_workspace(s)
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
    local md_dash = pane == 'board' and require('compos.overview').is_markdown_mode(s)
    local hints = {
      Overview = md_dash and { '[[ ]]', 'sections', 'Enter', 'fold/open', 'gx', 'links' }
        or { 'gG', 'graph', 'gp', 'pin chat', 'z', 'zoom' },
      Graph = { 'K', 'dossier', 'X', 'red-team', 'gp', 'pin chat' },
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
  if pane == 'detail' and s.tab == 'Files' and s.document and not s.chat then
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
    board = s.all_ops and 'ALL OPS'
      or s.tab == 'Overview' and 'OVERVIEW'
      or s.tab == 'Graph' and 'GRAPH'
      or 'BOARD',
    detail = s.chat and 'CHAT'
      or ({ Research = 'REPORT', Meetings = 'BRIEF', People = 'PERSON' })[s.tab]
      or 'DETAIL',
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
      local header = pane == 'board' and require('compos.workspace_tabs').header(s, width)
        or chat and chatbar.header(s, width)
        or ''
      if
        pane == 'detail'
        and not chat
        and s.file
        and (vim.b[s.buffers.detail].compos_preview or s.document)
      then
        header = require('compos.documents').header(s)
        if s.zoom == 'detail' then
          header = header .. '%#ComposZoomBar# %#ComposZoomPillActive# ZOOM·z '
        end
      end
      if header == '' and (s.zoom == pane or (s.zoom == 'pair' and pane == 'board')) then
        header = M.zoom_bar(s, pane, width)
      end
      local doc = require('compos.md_context').active(s, pane)
      local footer = s.tab == 'Explore' and require('compos.explore').footer(s, pane, width)
        or doc and require('compos.md_display').footer(doc, width, s.config)
        or chat and chatbar.footer(s, width)
        or status(s, pane)
      if pane == 'composer' and s.compose and s.compose.markdown then
        local draft = s.compose.markdown
        header = '%#ComposStatusActive# ASK %#ComposStatus# '
          .. literal(draft.ref)
          .. '%=%#ComposStatusKey# '
          .. literal(draft.target)
          .. ' '
      end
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
  if s.page and not M.valid(s, M.primary_pane(s)) then
    s:detach()
    M.cleanup(s)
  end
  if s.page and api.nvim_tabpage_is_valid(s.page) and M.valid(s, M.primary_pane(s)) then
    api.nvim_set_current_tabpage(s.page)
    return
  end
  s.wins = {}
  s.zoom = nil
  vim.cmd('tab sbuffer ' .. buffer(s, 'board'))
  s.page = api.nvim_get_current_tabpage()
  configure(s, 'board', api.nvim_get_current_win())
end

local function drop(s, pane)
  local w = s.wins[pane]
  if w and package.loaded['compos.media'] then
    require('compos.media').clear(w)
  end
  if M.valid(s, pane) and #api.nvim_tabpage_list_wins(s.page) > 1 then
    api.nvim_win_close(w, true)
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

local valid_zoom = { rail = true, inbox = true, board = true, detail = true, pair = true }

function M.set_zoom(s, target)
  if target == 'off' or target == false or target == '' then
    target = nil
  end
  if target ~= nil and not valid_zoom[target] then
    return false, 'Use rail, inbox, board, detail, pair or off'
  end
  if s.zoom == target then
    return true
  end
  s.zoom = target
  M.resize(s)
  if target == 'pair' then
    if not M.valid(s, pane_of(s, api.nvim_get_current_win()) or '') then
      M.focus(s, 'board')
    end
  elseif target then
    M.focus(s, target)
  end
  return true
end

function M.toggle_zoom(s, target)
  if target == nil or target == '' or target == 'toggle' then
    if s.zoom then
      return M.set_zoom(s, nil)
    end
    local here = pane_of(s, api.nvim_get_current_win())
    if here == 'composer' then
      here = M.valid(s, 'detail') and 'detail' or 'board'
    end
    return M.set_zoom(s, here or 'board')
  end
  if target == 'off' then
    return M.set_zoom(s, nil)
  end
  if not valid_zoom[target] then
    return false, 'Use rail, inbox, board, detail, pair or off'
  end
  if s.zoom == target then
    return M.set_zoom(s, nil)
  end
  return M.set_zoom(s, target)
end

function M.resize(s)
  if not M.active(s) or s.sizing then
    return
  end
  if not any_valid(s) then
    return
  end
  local workspace = s.workspace_layout
  if workspace then
    s.zoom, s.show_detail, s.workspace_layout = workspace.zoom, workspace.show_detail, nil
  end
  s.sizing = true
  local ok, why = pcall(function()
    local total = vim.o.columns
    local focused = api.nvim_get_current_win()
    local focused_pane = pane_of(s, focused)
    local restore
    s.narrow = total < 138
    s.small = total < 96
    local z = s.zoom
    if z and valid_zoom[z] then
      if z == 'pair' then
        if not M.valid(s, 'board') then
          local surv = any_valid(s)
          local side = surv == 'detail' and 'left' or 'right'
          add(s, 'board', surv, side)
          if surv == 'rail' or surv == 'inbox' then
            drop(s, surv)
          end
        end
        local split_side = total >= 40 and 'right' or 'below'
        if M.valid(s, 'detail') and split_side == 'below' then
          -- Only keep existing split orientation cleanly when wide enough.
          drop(s, 'detail')
        end
        add(s, 'detail', 'board', split_side)
        drop(s, 'rail')
        drop(s, 'inbox')
        if s.composing and vim.o.lines >= 8 then
          local win = add(s, 'composer', 'detail', 'below')
          api.nvim_win_set_height(win, math.max(3, math.min(10, math.floor(vim.o.lines * 0.24))))
        else
          drop(s, 'composer')
        end
        if split_side == 'right' then
          api.nvim_win_set_width(s.wins.board, math.max(1, math.floor((total - 1) * 0.58)))
        end
        if focused_pane and not M.valid(s, focused_pane) then
          M.focus(s, 'board')
        end
        M.status(s)
        return
      end
      -- Single-pane maximize: keep composer docked under detail/board when composing.
      local keep_composer = s.composing and (z == 'detail' or z == 'board') and vim.o.lines >= 8
      if not M.valid(s, z) then
        local surv = any_valid(s)
        add(s, z, surv, 'right')
      end
      M.focus(s, keep_composer and focused_pane == 'composer' and 'composer' or z)
      for _, pane in ipairs(panes) do
        if pane ~= z and not (keep_composer and pane == 'composer') then
          drop(s, pane)
        end
      end
      if keep_composer then
        local win = add(s, 'composer', z, 'below')
        api.nvim_win_set_height(win, math.max(3, math.min(10, math.floor(vim.o.lines * 0.24))))
      end
      M.status(s)
      return
    end
    -- Normal adaptive 4-zone cockpit layout. If returning from zoom where board
    -- was hidden, re-open board beside the surviving pane first.
    if not M.valid(s, 'board') then
      local surv = any_valid(s)
      local side = surv == 'detail' and 'left' or 'right'
      add(s, 'board', surv, side)
      if surv == 'rail' or surv == 'inbox' then
        drop(s, surv)
      elseif surv == 'composer' then
        drop(s, 'composer')
      end
    end
    local was_small = s.was_small
    s.was_small = s.small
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
      local rail_w = s.tab == 'Explore' and math.min(60, math.max(32, math.floor(total * 0.26)))
        or math.min(36, math.max(24, math.floor(total * 0.20)))
      api.nvim_win_set_width(s.wins.rail, rail_w)
    end
    if not s.small then
      local left = total - (M.valid(s, 'rail') and api.nvim_win_get_width(s.wins.rail) + 1 or 0)
      api.nvim_win_set_width(
        s.wins.board,
        math.max(1, math.floor(left * (s.tab == 'Explore' and 0.59 or 0.56)))
      )
    end
    if restore and M.focus(s, restore[1]) then
      api.nvim_win_set_cursor(s.wins[restore[1]], restore[2])
    elseif focused_pane and M.valid(s, focused_pane) then
      M.focus(s, focused_pane)
    elseif M.valid(s, 'board') and not pane_of(s, api.nvim_get_current_win()) then
      M.focus(s, 'board')
    end
    M.status(s)
  end)
  s.sizing = false
  if not ok then
    vim.notify('Compos layout: ' .. tostring(why), vim.log.levels.WARN)
  elseif workspace and workspace.pane and not M.focus(s, workspace.pane) then
    M.focus(s, M.primary_pane(s))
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
        if package.loaded['compos.media'] then
          require('compos.media').clear(w)
        end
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
  s.zoom = nil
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
    if package.loaded['compos.media'] then
      for _, p in ipairs(panes) do
        if s.wins[p] then
          require('compos.media').clear(s.wins[p])
        end
      end
    end
    vim.cmd('tabclose')
  else
    for _, p in ipairs({ 'composer', 'detail', 'inbox', 'rail' }) do
      drop(s, p)
    end
    if s.wins.board and package.loaded['compos.media'] then
      require('compos.media').clear(s.wins.board)
    end
    vim.cmd('enew')
  end
  s.wins = {}
  s.page = nil
  s.zoom = nil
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
