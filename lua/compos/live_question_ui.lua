local layout = require('compos.layout')
local text = require('compos.view_text')
local M = {}

function M.selected(s, pane)
  if not s:active() or not layout.valid(s, pane) or vim.api.nvim_get_current_win() ~= s.wins[pane] then
    return
  end
  local c = s.chat
  if
    not c
    or not s.group
    or s.group.id ~= c.group
    or not c.attention
    or c.kind ~= 'question'
    or c.permission
    or not c.live_question
  then
    return
  end
  if s.tab == 'Agents' and (not s.selected or s.selected.kind ~= 'chat' or s.selected.id ~= c.id) then
    return
  end
  if pane ~= 'detail' then
    local row = s:current(pane)
    if not row or row.kind ~= 'chat' or row.id ~= c.id then
      return
    end
  end
  return c
end

function M.review(s, pane)
  local chat = M.selected(s, pane)
  if not chat then
    return s:message('Select the requesting chat in Agents first.')
  end
  if not s.online or s.resolving or s.busy or s.writing then
    return s:message('Wait for Compos to reconnect or finish the current action.')
  end
  local gid, id, generation, tab = chat.group, chat.id, s.generation, s.tab
  local q = vim.deepcopy(chat.live_question)
  local function current()
    local c = M.selected(s, pane)
    if
      c
      and s.generation == generation
      and s.tab == tab
      and s.online
      and not s.resolving
      and not s.busy
      and not s.writing
      and c.id == id
      and c.group == gid
      and vim.deep_equal(c.live_question, q)
    then
      return true
    end
    s.live_review = nil
    if s:active() and s.generation == generation then
      s:message('The live question changed. Reopen it to review the current request.', true)
    end
    return false
  end
  local function send(answer)
    if s.live_review ~= q then
      return
    end
    s.live_review = nil
    if not answer or not current() then
      return
    end
    s:write(function(cb)
      require('compos.live_questions').respond(gid, id, q, answer, cb)
    end, function()
      s.notice = 'Answer sent to the waiting agent'
      s:refresh(true)
    end)
  end

  -- Keep actions distinct from arbitrary labels such as "Cancel". Even a
  -- picker that preselects the first row cannot default to a real answer.
  local cancel, other = { label = 'Cancel' }, { label = 'Type an answer…' }
  local choices = { cancel }
  for i, label in ipairs(q.answers) do
    choices[#choices + 1] = { index = i, label = vim.fn.strtrans(vim.json.encode(label)) }
  end
  choices[#choices + 1] = other
  local prompt = vim.fn.strtrans(text.clean(q.question))
  s.live_review = q
  local picked = false
  vim.ui.select(choices, {
    prompt = 'Send answer · ' .. prompt,
    format_item = function(item)
      return item.label
    end,
  }, function(choice)
    if picked or s.live_review ~= q then
      return
    end
    picked = true
    if choice == other then
      if not current() then
        return
      end
      vim.ui.input({ prompt = prompt .. ' ' }, function(value)
        send(value and vim.trim(value) ~= '' and { text = value } or nil)
      end)
    elseif choice and choice.index and choices[choice.index + 1] == choice then
      send({ index = choice.index })
    else
      send(nil)
    end
  end)
end

return M
