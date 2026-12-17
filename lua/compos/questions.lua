-- Native question identity, routing and workspace notifications.
local text = require('compos.view_text')
local M = {}

-- chat-state presents a single cached prompt, not its question ID. Match
-- both the recorded chat and the prompt; ambiguous rows must use Tasks.
function M.current(s)
  local c, task = s.chat, s.task
  if c and (c.kind ~= 'question' or c.attention) then
    return
  end
  local found
  for _, q in ipairs(s.questions or {}) do
    if (task and task.id == q.id) or (c and q.chat == c.id and c.message == q.question) then
      if found then
        return nil
      end
      found = q
    end
  end
  return found
end

-- The filing chat may be a blank desktop buffer. Offer the linked task's
-- owner when unique and verify it again on the daemon at commit time.
function M.destination(s, q)
  local owner
  local ids = q.kind == 'blocked' and { q.id } or q.todos
  for _, id in ipairs(ids) do
    local task
    for _, item in ipairs(s.tasks) do
      if item.id == id then
        task = item
        break
      end
    end
    if not task or task.dirty or task.duplicate_id then
      return
    end
    if task.assignee then
      if owner and owner ~= task.assignee then
        return
      end
      owner = task.assignee
    end
  end
  owner = owner or q.chat
  for _, chat in ipairs(s.chats) do
    if chat.id == owner and chat.can_resume and not chat.attention and chat.kind ~= 'permission' then
      return chat
    end
  end
end

function M.key(gid, q)
  return gid .. '/answer/' .. q.id .. '/' .. q.revision
end

local function show(group, tasks, pending)
  local titles = {}
  for _, task in ipairs(tasks) do
    if not task.duplicate_id then
      titles[task.id] = task.title
    end
  end
  local width = math.max(16, math.min(62, math.floor(vim.o.columns * 0.7)))
  local function fit(s)
    return text.fit(text.clean(s), width)
  end
  local n = #pending
  local lines = { n == 1 and '1 question needs your answer' or n .. ' questions need your answer' }
  if n == 1 then
    lines[#lines + 1] = fit(pending[1].question)
  else
    local counts, labels = {}, {}
    for _, q in ipairs(pending) do
      local label = titles[q.task] or 'Other questions'
      if not counts[label] then
        labels[#labels + 1] = label
      end
      counts[label] = (counts[label] or 0) + 1
    end
    for i, label in ipairs(labels) do
      if i > 3 then
        lines[#lines + 1] = '… and more'
        break
      end
      if label ~= 'Other questions' or #labels > 1 then
        lines[#lines + 1] = fit(('  %d  %s'):format(counts[label], label))
      end
    end
  end
  lines[#lines + 1] = 'Press i on a question to answer'
  local title = 'Compos · ' .. text.fit(text.clean(group.name), 28)
  local ok, notify = pcall(require, 'notify')
  if ok then
    notify.notify(table.concat(lines, '\n'), vim.log.levels.INFO, {
      title = title,
      timeout = 8000,
      hide_from_history = true,
      on_open = function(win)
        vim.api.nvim_win_set_config(win, { focusable = false })
      end,
    })
  else
    vim.notify(title .. ' · ' .. lines[1] .. ' · i to answer', vim.log.levels.INFO)
  end
end

function M.update(s, questions)
  if not s:active() or s.config.question_notifications == false or type(questions) ~= 'table' then
    return
  end
  s.seen_questions = s.seen_questions or {}
  local previous = s.seen_questions[s.group.id] or {}
  local current, pending = {}, {}
  for _, q in ipairs(questions) do
    if type(q.id) == 'string' and type(q.question) == 'string' and not current[q.id] then
      current[q.id] = vim.fn.sha256(q.question)
      if previous[q.id] ~= current[q.id] then
        pending[#pending + 1] = q
      end
    end
  end
  s.seen_questions[s.group.id] = current
  if #pending > 0 then
    show(s.group, s.tasks, pending)
  end
end

return M
