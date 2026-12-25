local api = vim.api
local chats = require('compos.chats')
local layout = require('compos.layout')
local M = {}

-- Keep page cursors per dashboard session. Refreshes repeat the same query
-- and only a successful, explicit navigation changes the page.
local function archives(s, direction)
  local current = s.archive_page or {}
  local target
  if direction == 'first' or direction == '' and s.tab ~= 'Agents' then
    target = {}
  elseif direction == 'prev' then
    target = current.previous
  elseif direction == 'next' or direction == '' then
    target = s.archive_next and { after = s.archive_next, previous = current }
  else
    return s:message('Use :ComposArchives next, prev or first.', true)
  end
  if not target then
    return s:message('No more archives in that direction.')
  end
  local tab, selected = s.tab, s.selected and s.selected.id
  s:refresh(true, function()
    if not s:active() or s.tab ~= tab or (s.selected and s.selected.id) ~= selected or s.composing then
      return
    end
    for _, row in ipairs(s.chats) do
      if row.state == 'archived' then
        return s:change_tab('Agents', { kind = 'chat', id = row.id }, true)
      end
    end
    s:message('No archived chats on this page.')
  end, target)
end

local function resume(s)
  local chat, gid = s.chat, s.group.id
  if chat.state ~= 'archived' or not chat.original_id or chat.read_error then
    return s:message('Select an archive with its original chat identity to resume.', true)
  end
  s:write(function(cb)
    chats.resume(gid, chat, cb)
  end, function(result)
    s:refresh(true, function()
      if not s:active() or s.composing or not s.chat or s.chat.id ~= chat.id then
        return
      end
      if result.group == gid and result.id == chat.original_id then
        for _, row in ipairs(s.chats) do
          if row.id == result.id then
            s:change_tab('Agents', { kind = 'chat', id = row.id }, true)
            return s:message(
              result.reused and 'Opened the existing Compos chat.' or 'Chat restored. Press i to reply.'
            )
          end
        end
      end
      s:message('Could not find the original chat. Refresh before continuing.', true)
    end, s.archive_page or {})
  end)
end

local function older(s)
  local chat, gid = s.chat, s.group.id
  if not chat.cursor or chat.read_error then
    return s:message('No earlier messages available.')
  end
  -- Supersede an in-flight tail poll. A later selection invalidates us in
  -- exactly the same way as it invalidates an ordinary transcript read.
  local serial = (s.read_serial or 0) + 1
  s.read_serial, s.reading = serial, true
  chats.older(gid, chat, function(err, page)
    if s.read_serial ~= serial then
      return
    end
    s.reading = nil
    if not s:active() or not s.group or s.group.id ~= gid or not s.chat or s.chat.id ~= chat.id then
      return
    end
    if err then
      return s:message(err, true)
    end
    local ok, reason = require('compos.scrollback').prepend(s.chat, page)
    if not ok then
      return s:message(reason, true)
    end
    local win = layout.valid(s, 'detail') and s.wins.detail
    local view = win and api.nvim_win_call(win, vim.fn.winsaveview)
    local count = win and api.nvim_buf_line_count(s.buffers.detail)
    local follow = s.follow
    s.follow, s.scroll_top = false, false
    s.error, s.notice = nil, 'Earlier messages loaded · :ComposLatest returns to the end'
    s:render()
    if view and win == s.wins.detail and layout.valid(s, 'detail') then
      local delta = api.nvim_buf_line_count(s.buffers.detail) - count
      if follow then
        api.nvim_win_set_cursor(win, { math.max(1, delta), 0 })
      else
        view.lnum, view.topline = view.lnum + delta, view.topline + delta
        api.nvim_win_call(win, function()
          vim.fn.winrestview(view)
        end)
      end
      local after = api.nvim_win_call(win, vim.fn.winsaveview)
      s.detail_scroll_mark = { topline = after.topline, lnum = after.lnum }
    end
  end)
end

function M.run(s, action, argument)
  if not s or not s:active() or not s.group then
    return vim.notify('Open a Compos workspace first.', vim.log.levels.INFO)
  end
  if s.composing then
    return s:message('Hide the draft with Esc then q before opening chat history.', true)
  end
  if s.writing or s.resolving or s.reconnect or not s.online then
    return s:message('Wait for Compos to finish syncing before opening chat history.', true)
  end
  if action == 'archives' then
    return archives(s, argument)
  end
  if not s.chat then
    return s:message('Select a chat first.', true)
  end
  if action == 'resume' then
    return resume(s)
  elseif s.chat.reopened then
    return s:message('This archive is open in Compos. Use :ComposResume to switch to it.')
  elseif action == 'older' then
    return older(s)
  elseif action == 'latest' then
    s.read_serial, s.reading = (s.read_serial or 0) + 1, nil
    s.chat.history, s.follow, s.notice, s.error = nil, true, nil, nil
    s:read_chat()
  end
end

return M
