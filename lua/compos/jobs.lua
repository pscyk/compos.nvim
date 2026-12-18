-- The native task state is authoritative. A finished fit check does not
-- imply a submission and an unresolved submission must never be retried.
local M = {}

function M.verify(t)
  local status = (t.status or ''):lower()
  return t.project == 'applications'
    and not t.applied
    and (
        status:find('^verify submission')
        or status:find('^submission attempted')
        or status:find('do not submit again', 1, true)
      )
      ~= nil
end

function M.bucket(t, jobs)
  local app = t.project == 'applications'
  if app and t.applied then
    return 'Applied'
  elseif t.state == 'cancelled' then
    return 'Closed'
  elseif t.state == 'review' then
    return 'Review'
  elseif t.stalled or (t.state == 'blocked' and not vim.tbl_contains(t.tags or {}, 'question')) then
    return 'Blocked'
  elseif t.state == 'done' then
    return 'Closed'
  end
  return app and 'Pending' or jobs and 'Tasks' or 'Open'
end

local function compact(s)
  return vim.trim((s:gsub('%s+', ' ')))
end

function M.reason(status)
  local s = compact(status or '')
  local reason, next_step = s:match('^(.-)%s+Next:%s*(.+)$')
  if not reason then
    reason, next_step = s:match('^(.-)%s+Left:%s*(.+)$')
  end
  reason = (reason or s):gsub('^Done:%s*', ''):gsub('^Blocked:%s*', ''):gsub('^Review:%s*', '')
  reason = reason:gsub('^Verify submission:%s*', ''):gsub('^Blocked on your answer:%s*', '')
  return reason, next_step
end

function M.summary(t)
  local reason, next_step = M.reason(t.status)
  if reason == '' then
    reason = t.state == 'blocked' and 'No reason recorded' or 'No submission evidence recorded'
  end
  if t.stalled then
    return 'Agent stopped',
      'The assigned agent stopped before the task was closed.',
      'Open its original chat with m and check the last action before continuing.'
  elseif M.verify(t) then
    return 'Verify receipt', reason, next_step or 'Check the original tab or receipt. Do not submit again.'
  elseif t.state == 'blocked' then
    local answer = vim.startswith(t.status or '', 'Blocked on your answer: ')
      or vim.tbl_contains(t.tags or {}, 'question')
    return answer and 'Answer' or 'Blocked',
      reason,
      next_step or (answer and 'Press i to answer.' or 'Check the linked chat for the failed step.')
  elseif t.state == 'review' then
    return t.project == 'applications' and 'Review draft' or 'Review',
      reason,
      next_step or 'Check the result and decide whether to continue.'
  elseif t.project == 'applications' and t.state == 'done' and not t.applied then
    return 'Check outcome', reason, 'Verify a receipt before marking applied. Reopen with u if work remains.'
  end
end
-- Prefer the explicit owner. A lone unassigned draft can also be continued
-- from its task, but never guess between multiple linked conversations.
function M.owner(t, chats)
  local assigned = t.assignee and t.assignee ~= '' and t.assignee or nil
  if assigned and (type(assigned) ~= 'string' or not vim.startswith(assigned, 'chat:')) then
    return nil, 'Task already assigned. Check its original owner in Compos.'
  end
  local owner
  for _, c in ipairs(chats or {}) do
    if c.state ~= 'archived' and (assigned and c.id == assigned or not assigned and c.task_id == t.id) then
      if owner then
        return nil, 'Several chats are linked. Open the original one in Linked chats.'
      end
      if
        type(c.id) ~= 'string'
        or not vim.startswith(c.id, 'chat:')
        or (t.group and c.group and t.group ~= c.group)
      then
        return nil, 'The linked chat has no valid identity in this workspace. Refresh first.'
      end
      owner = c
    end
  end
  if assigned and not owner then
    return nil, 'The assigned chat is unavailable. Check its owner before continuing.'
  end
  if owner then
    for _, other in ipairs(chats) do
      if other ~= owner and other.id == owner.id then
        return nil, 'Duplicate chat ID. Check Compos first.'
      end
    end
  end
  return owner
end

return M
