-- One read-only list for every workspace. Opening a row rechecks its identity
-- against a new snapshot; answering and granting still use the original cards.
local api = vim.api
local text = require('compos.view_text')
local layout = require('compos.layout')
local M = {}
local here = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')
M.expression = table.concat(vim.fn.readfile(here .. '/support/inbox.scm'), '\n')

local labels = {
  permission = { 1, 'Permission', 'Warn' },
  question = { 2, 'Answer', 'Cyan' },
  live = { 3, 'Live chat', 'Cyan' },
  review = { 4, 'Review', 'Warn' },
  blocked = { 5, 'Blocked', 'Error' },
  stopped = { 6, 'Stopped', 'Error' },
}

local function row_for(s, key)
  for _, row in ipairs(s.inbox_rows or {}) do
    if row.key == key then
      return row
    end
  end
end

function M.update(s, rows)
  if type(rows) ~= 'table' then
    s.inbox_stale = true
    return
  end
  local names, sorted, pending = {}, {}, 0
  for _, g in ipairs(s.groups) do
    names[g.id] = g.name
  end
  for i, row in ipairs(rows) do
    local label = labels[row.kind]
    if label and type(row.id) == 'string' then
      row.workspace = names[row.group] or row.workspace or 'Unassigned'
      row.title = type(row.title) == 'string' and row.title or 'Untitled'
      row.detail = type(row.detail) == 'string' and row.detail or ''
      if
        row.kind == 'review'
        and require('compos.jobs').verify({ project = 'applications', status = row.detail })
      then
        label = { 4, 'Verify receipt', 'Warn' }
      end
      row.key = vim.json.encode({ row.group or '', row.kind, row.id })
      row.index, row.label, row.face = i, label[2], label[3]
      row.technical = row.kind == 'blocked' or row.kind == 'stopped'
      if not row.technical then
        pending = pending + 1
      end
      sorted[#sorted + 1] = row
    end
  end
  table.sort(sorted, function(a, b)
    local x, y = labels[a.kind][1], labels[b.kind][1]
    if x ~= y then
      return x < y
    end
    if a.workspace ~= b.workspace then
      return a.workspace < b.workspace
    end
    return a.index < b.index
  end)
  s.inbox_rows, s.inbox_count, s.inbox_stale = sorted, pending, false
  if not row_for(s, s.inbox_pick) then
    local focused = layout.valid(s, 'inbox') and api.nvim_get_current_win() == s.wins.inbox
    if focused and (s.inbox_pick or s.inbox_cleared) then
      s.inbox_pick, s.inbox_cleared = nil, true
    else
      s.inbox_pick, s.inbox_cleared = sorted[1] and sorted[1].key, nil
    end
  else
    s.inbox_cleared = nil
  end
  if s.inbox_open == nil and #sorted > 0 and s.config.inbox ~= false and vim.o.lines >= 22 then
    s.inbox_open = true
    layout.resize(s)
  end
end

-- The optional Mac companion covers inactive workspaces and closed clients.
-- Other hosts still get one quiet popup per new batch, never a draft preview.
function M.notify(s, native)
  if s.config.question_notifications == false or not s:active() or s.inbox_stale then
    return
  end
  local before, now, n = s.inbox_notified or {}, {}, 0
  for _, row in ipairs(s.inbox_rows or {}) do
    if not row.technical then
      now[row.key] = row.revision
      if before[row.key] ~= row.revision then
        n = n + 1
      end
    end
  end
  s.inbox_notified = now
  if native or n == 0 then
    return
  end
  local msg = ('%d new request%s · gb or :ComposInbox'):format(n, n == 1 and '' or 's')
  local ok, notify = pcall(require, 'notify')
  if ok then
    notify.notify(msg, vim.log.levels.INFO, {
      title = 'Compos · All workspaces',
      timeout = 9000,
      hide_from_history = true,
      on_open = function(w)
        api.nvim_win_set_config(w, { focusable = false })
      end,
    })
  else
    vim.notify(msg, vim.log.levels.INFO)
  end
end

function M.render(f, s)
  local n = s.inbox_count or 0
  local rows = s.inbox_rows or {}
  local stale = s.inbox_stale or s.online == false
  f:pair(
    { 'INBOX', 'Accent' },
    stale and { 'Offline', 'Error' }
      or { n .. (n == 1 and ' needs you' or ' need you'), n > 0 and 'Warn' or 'Dim' }
  )
  f:line({
    { s.inbox_cleared and #rows > 0 and 'Request cleared · j to select' or 'All workspaces', 'Muted' },
  })
  f:rule()
  if #rows == 0 then
    f:wrap(stale and 'Refresh to check requests' or (s.busy and 'Loading…' or 'Nothing waiting'), 'Dim')
    return
  end
  local prev
  for _, row in ipairs(rows) do
    local blocked = row.technical
    if blocked and not prev then
      f:line({ { 'TECHNICAL · ' .. (#rows - n), 'Error' } })
    end
    prev = blocked
    local active = s.inbox_pick == row.key
    f:pair({ row.workspace, 'Dim' }, { row.label, row.face }, { id = row.key, kind = 'inbox' }, active)
    f:line({ { '  ' .. row.title, active and 'Title' or nil } }, nil, active)
    if f.width >= 24 and row.detail ~= '' and row.detail ~= row.title then
      local reason = require('compos.jobs').reason(row.detail)
      f:line({ { '  ' .. reason, 'Muted' } }, nil, active)
    end
  end
end

function M.focus(s)
  if not s:active() then
    return
  end
  if s.composing then
    s:hide_compose()
  end
  s.inbox_open = true
  if not layout.valid(s, 'inbox') then
    layout.resize(s)
    s:render()
  end
  if not layout.focus(s, 'inbox') then
    s:message('Increase window height to show the inbox.', true)
  end
end

function M.visit(s)
  local entry = s:current('inbox')
  local row = entry and row_for(s, entry.id)
  if not row or s.writing or s.resolving or s.busy then
    return
  end
  if s.inbox_stale or not s.online then
    return s:message('Refresh the inbox before opening a request.', true)
  end
  local g = vim.iter(s.groups):find(function(v)
    return v.id == row.group
  end)
  if not g then
    if row.group and row.workspace ~= 'Unassigned' then
      s:connect()
      return s:message('Refreshing workspaces. Select this request again when connected.')
    end
    return s:message('This request has no available workspace. Check M-x questions.', true)
  end
  local origin = s.wins.inbox
  local function visit()
    if
      not s:active()
      or not layout.valid(s, 'inbox')
      or s.wins.inbox ~= origin
      or api.nvim_get_current_win() ~= origin
      or s.composing
      or not s.inbox_open
    then
      return
    end
    local exact = row_for(s, row.key)
    if not exact or s.inbox_stale or exact.revision ~= row.revision then
      return s:message('This request changed. Choose it again in the inbox.', true)
    end
    if not s:active() or s.inbox_pick ~= row.key or s.group.id ~= row.group then
      return
    end
    local chat = row.kind == 'live' or row.kind == 'permission'
    local targets = vim.tbl_filter(function(v)
      return v.id == row.id
    end, chat and s.chats or s.tasks)
    local target = targets[1]
    if #targets ~= 1 or target.duplicate_id then
      return s:message('No unique target. Check M-x questions in Compos.', true)
    end
    local tab = chat and 'Agents' or require('compos.jobs').bucket(target, s.jobs)
    if row.technical or row.kind == 'question' then
      tab = 'Blocked'
    end
    s:change_tab(tab, { id = row.id, kind = chat and 'chat' or 'task' })
    if not layout.valid(s, 'detail') then
      s.show_detail = true
      layout.resize(s)
      s:render()
    end
    layout.focus(s, 'detail')
    if row.kind == 'permission' and s.chat and s.chat.permission then
      require('compos.permission_ui').review(s, 'detail')
    elseif row.kind == 'live' and s.chat and s.chat.live_question then
      if s.chat.id ~= row.id or s.chat.live_question.revision ~= row.revision then
        return s:message('This request changed. Choose it again in the inbox.', true)
      end
      require('compos.live_question_ui').review(s, 'detail')
    elseif row.kind == 'live' or row.kind == 'permission' then
      s:message('Live request · answer in desktop Compos with M-x questions or M-x agent-goto-attention.')
    end
  end
  s.inbox_pick = row.key
  if s.group and s.group.id == g.id then
    s:refresh(true, visit)
  else
    s:switch(g, 'All', visit)
  end
end
return M
