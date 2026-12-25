-- Ctrl+C opens a request-bound popup, so the second key isn't subject to
-- timeoutlen. A popup never hands a decision over to a newer request.
local api = vim.api
local layout = require('compos.layout')
local text = require('compos.view_text')
local M = {}

local function close(s, card)
  if card ~= s.permission_card then
    return
  end
  s.permission_card = nil
  if api.nvim_win_is_valid(card.win) and api.nvim_win_get_buf(card.win) == card.buf then
    api.nvim_win_close(card.win, true)
  end
end

local function current(s, card)
  local c = s.chat
  return s:active()
    and s.online
    and not s.resolving
    and s.generation == card.generation
    and s.group
    and s.group.id == card.gid
    and c
    and c.id == card.id
    and c.permission
    and c.permission.revision == card.request.revision
end

function M.sync(s)
  local card = s.permission_card
  if card and not current(s, card) then
    close(s, card)
  end
end

function M.review(s, pane)
  if not s:active() or not layout.valid(s, pane) or api.nvim_get_current_win() ~= s.wins[pane] then
    return
  end
  local c = s.chat
  local row = (pane == 'board' or pane == 'rail') and s:current(pane)
  if
    not c
    or ((pane == 'board' or pane == 'rail') and (not row or row.kind ~= 'chat' or row.id ~= c.id))
    or (pane == 'composer' and (not s.compose or s.compose.id ~= c.id))
  then
    return s:message('Select the requesting chat in Agents first.')
  end
  if s.busy or s.writing or not s.online or s.resolving then
    return s:message('Wait for Compos to reconnect or finish the current action.')
  end
  local p = c.permission
  if not p then
    if c.kind == 'permission' then
      return s:message('No verified request yet. Refresh or review it in desktop Compos.')
    end
    if c.live_question or require('compos.questions').current(s) then
      return s:message('This is a question. Press i to answer it.')
    end
    return s:message('No pending permission in this chat. Expired requests stay denied.')
  end

  local frame = text.frame(math.max(12, math.min(76, vim.o.columns - 6)), vim.o.lines)
  frame:wrap(text.clean(s.group.name) .. '  /  ' .. text.clean(c.title))
  frame:line()
  frame:wrap(text.clean(p.title))
  frame:line()
  if p.allow then
    frame:line({ 'Ctrl+Y   Allow once' })
  end
  if p.deny then
    frame:line({ 'Ctrl+N   Deny once' })
  end
  if not p.allow and not p.deny then
    frame:wrap('This request has no one-time options. Review it in desktop Compos.', 'Warn')
  end
  frame:line({ 'Esc      Cancel review' })
  local win, buf = layout.popup(frame.lines, ' Compos · Permission ')
  local card = { win = win, buf = buf, gid = s.group.id, id = c.id, generation = s.generation, request = p }
  s.permission_card = card
  local function decide(kind)
    if s.permission_card ~= card or api.nvim_get_current_win() ~= win then
      return
    end
    local live = current(s, card)
    close(s, card)
    if not live then
      return
    end
    s:write(function(cb)
      require('compos.permissions').respond(card.gid, card.id, p, kind, cb)
    end, function()
      s.notice = kind == 'allow_once' and 'Allow-once response sent' or 'Denial sent'
      s:refresh(true)
    end)
  end
  for key, kind in pairs({ ['<C-y>'] = 'allow_once', ['<C-n>'] = 'reject_once' }) do
    vim.keymap.set('n', key, function()
      if (kind == 'allow_once' and p.allow) or (kind == 'reject_once' and p.deny) then
        decide(kind)
      end
    end, { buffer = buf, silent = true, nowait = true })
  end
  vim.keymap.set('n', '<C-c>', function()
    close(s, card)
  end, { buffer = buf, silent = true, nowait = true })
  api.nvim_create_autocmd({ 'BufWipeout', 'WinLeave' }, {
    buffer = buf,
    once = true,
    callback = function()
      vim.schedule(function()
        close(s, card)
      end)
    end,
  })
end

return M
