-- A transient notice, independent of the board's filters and chat selection.
-- Keep IDs per workspace for this Neovim session only. A question can be
-- filed twice with new notes without needing another alert.
local text = require('compos.view_text')
local M = {}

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
  lines[#lines + 1] = 'Answer in Compos with M-x questions'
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
    vim.notify(title .. ' · ' .. lines[1] .. ' · M-x questions', vim.log.levels.INFO)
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
