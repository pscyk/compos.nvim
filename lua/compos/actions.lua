local api = vim.api
local layout = require('compos.layout')
local tasks = require('compos.tasks')
local chats = require('compos.chats')
local questions = require('compos.questions')
local view_text = require('compos.view_text')
local prompts = require('compos.prompts')
local files = require('compos.files')
local tree = require('compos.file_tree')
local dashboard = require('compos.dashboard')
local meetings = require('compos.meetings')
local inbox = require('compos.inbox')
local jobs = require('compos.jobs')
local M = {}

-- Prompt callbacks may run after the user has changed tabs or groups.
local function scoped(s, fn)
  local epoch, seq = s.generation, s.connecting
  return function(...)
    if s:active() and epoch == s.generation and seq == s.connecting and not s.resolving then
      fn(...)
    end
  end
end

local function ask(s, text, fn, extra)
  local opts = vim.tbl_extend('force', { prompt = text .. ' ' }, extra or {})
  vim.ui.input(
    opts,
    scoped(s, function(v)
      if v and (v ~= '' or opts.allow_empty) then
        fn(vim.trim(v))
      end
    end)
  )
end

local function confirm(s, prompt, fn)
  vim.ui.select(
    { 'Cancel', 'Confirm' },
    { prompt = prompt },
    scoped(s, function(v)
      if v == 'Confirm' then
        fn()
      end
    end)
  )
end

local function need_group(s)
  if s.resolving then
    s:message('Still loading workspaces.', true)
    return false
  end
  if not s.group then
    s:message('Choose a workspace or press o to add a folder.', true)
    return false
  end
  return true
end

local function ensure_task(s)
  if not s.task then
    s:message('Select a task first.', true)
    return
  end
  if s.task.dirty or s.task.duplicate_id then
    s:message('Task file has unsaved edits or an ambiguous ID. Check it in Compos.', true)
    return
  end
  return s.task
end

local function move(s, pane, delta, edge)
  local entries = s.items[pane] or {}
  if #entries == 0 then
    return
  end
  local here = s:current(pane)
  local i = 1
  for k, e in ipairs(entries) do
    if e == here then
      i = k
    end
  end
  if pane == 'inbox' and not here and delta > 0 then
    i = 0
  end
  i = edge and (delta < 0 and 1 or #entries) or math.max(1, math.min(#entries, i + delta * vim.v.count1))
  api.nvim_win_set_cursor(s.wins[pane], { entries[i].line, 0 })
  M.on_cursor(s, pane)
end

function M.on_cursor(s, pane)
  if s.rendering or s.sizing or not s:active() or s.wins[pane] ~= api.nvim_get_current_win() then
    return
  end
  if pane == 'detail' then
    local last = api.nvim_buf_line_count(s.buffers.detail)
    if s.chat then
      s.follow = api.nvim_win_get_cursor(s.wins.detail)[1] >= last - 1
    end
    return
  end
  local e = s:current(pane)
  if not e then
    return
  end
  if pane == 'inbox' then
    if e.id ~= s.inbox_pick then
      s.inbox_pick, s.inbox_cleared = e.id, nil
      s:draw('inbox')
    end
    return
  end
  if pane == 'rail' then
    s.rail_pick = e
    return
  end
  if pane == 'board' and (not s.selected or s.selected.kind ~= e.kind or s.selected.id ~= e.id) then
    if s.composing then
      s:hide_compose()
    end
    s:select(e)
    s:render()
  end
end

local function open_chat(s, id)
  s:change_tab('Agents', { kind = 'chat', id = id })
  if not layout.valid(s, 'detail') then
    s.show_detail = true
    layout.resize(s)
    s:render()
  end
end

local function focus_detail(s)
  if not layout.valid(s, 'detail') then
    s.show_detail = true
    layout.resize(s)
    s:render()
  end
  return layout.focus(s, 'detail')
end

local function edit(s)
  if not s.file then
    return s:message('Choose a file in Files.', true)
  end
  if s.file.dir then
    return tree.toggle(s)
  end
  if require('compos.documents').kind(s.file) == 'pdf' then
    return focus_detail(s)
  end
  files.edit(
    s.group,
    s.file,
    scoped(s, function(err, path)
      if err then
        return s:message(err, true)
      end
      files.tabedit(path)
    end)
  )
end

-- Expansion state belongs to this selection, never to a saved workspace.
-- Key by native call ID so a delayed read cannot expand a different row.
local function toggle_tool(s)
  local e = s:current('detail')
  local cursor = api.nvim_win_get_cursor(s.wins.detail)[1]
  if not s.chat or not e or e.kind == 'message' or cursor > (e.last or e.line) then
    return false
  end
  s.follow = false
  s.opened_tools = s.opened_tools or { results = {}, calls = {}, notice = {} }
  local opened = s.opened_tools
  if e.kind == 'calls' or e.kind == 'notice' then
    opened[e.kind][e.id] = not opened[e.kind][e.id]
    api.nvim_win_set_cursor(s.wins.detail, { e.line, 0 })
  elseif opened.results[e.id] then
    opened.results[e.id] = nil
    api.nvim_win_set_cursor(s.wins.detail, { e.line, 0 })
  else
    local result = { text = 'Loading result…' }
    opened.results[e.id] = result
    chats.tool_result(s.group.id, s.chat.id, e.id, function(err, row)
      if s.opened_tools ~= opened or opened.results[e.id] ~= result then
        return
      end
      result.error = err
      if err then
        result.text = err
      else
        return require('compos.tool_output').decode(row.text, function(text)
          if s.opened_tools == opened and opened.results[e.id] == result then
            result.text = text .. (row.truncated and '\nResult truncated' or '')
            s:draw('detail')
          end
        end)
      end
      s:draw('detail')
    end)
  end
  s:draw('detail')
  return true
end

local function enter(s, pane)
  local e = s:current(pane)
  if pane == 'detail' then
    if toggle_tool(s) then
      return
    end
    if e and e.line == api.nvim_win_get_cursor(s.wins[pane])[1] and e.kind == 'chat' then
      return open_chat(s, e.id)
    end
    return layout.focus(s, 'board')
  end
  if not e then
    return
  end
  if e.kind == 'group' then
    for _, g in ipairs(s.groups) do
      if g.id == e.id then
        return s:switch(g)
      end
    end
  end
  if e.kind == 'chat' and pane == 'rail' then
    return open_chat(s, e.id)
  end
  if e.kind == 'file' then
    return edit(s)
  end
  focus_detail(s)
end

local function show_task(s, t)
  s.filter = ''
  local tab = jobs.bucket(t, s.jobs)
  s:refresh(true, function()
    s:change_tab(tab, { kind = 'task', id = t.id })
    s.notice = 'Updated: ' .. t.title
  end)
end

local function create(s, source, parent)
  if not need_group(s) then
    return
  end
  local gid = s.group.id
  local function title(url)
    ask(s, url and 'Company and role:' or (parent and 'Child task:' or 'Task title:'), function(v)
      local data = {
        title = v,
        parent = parent and parent.id,
        project = url and 'applications' or 'tasks',
        source = url,
      }
      if url then
        data.goal = 'Check fit and eligibility. Leave applications unsubmitted unless explicitly asked.'
      end
      s:write(function(cb)
        tasks.create_task(gid, data, cb)
      end, function(t)
        show_task(s, t)
      end)
    end)
  end
  if source then
    ask(s, 'Public HTTPS posting URL:', title)
  else
    title()
  end
end

local function update(s, t, changes)
  local gid = s.group.id
  changes.expected_state = t.state
  s:write(function(cb)
    tasks.update(gid, t.id, changes, cb)
  end, function(r)
    show_task(s, r)
  end)
end

local function complete(s)
  local t = ensure_task(s)
  if not t then
    return
  end
  if t.project == 'applications' and not t.applied and t.state ~= 'cancelled' then
    ask(s, 'Already submitted? Enter receipt or personal confirmation (Esc cancels):', function(note)
      s:write(function(cb)
        tasks.mark_applied(s.group.id, t.id, note, t.state, cb)
      end, function(r)
        show_task(s, r)
      end)
    end)
  else
    local reopen = t.applied or t.state == 'done' or t.state == 'cancelled'
    confirm(s, (reopen and 'Reopen ' or 'Complete ') .. t.title .. '?', function()
      update(s, t, { state = reopen and 'todo' or 'done' })
    end)
  end
end

local function status(s)
  local t = ensure_task(s)
  if not t then
    return
  end
  local options = { 'todo', 'review', 'waiting', 'blocked', 'doing', 'inbox', 'cancelled' }
  if t.project ~= 'applications' then
    table.insert(options, 'done')
  end
  vim.ui.select(
    options,
    { prompt = 'Set status for ' .. t.title },
    scoped(s, function(v)
      if v then
        update(s, t, { state = v })
      end
    end)
  )
end

function M.pick(s)
  vim.ui.select(
    s.groups,
    {
      prompt = 'Workspace',
      format_item = function(g)
        return g.name .. '   ' .. g.dir
      end,
    },
    scoped(s, function(g)
      if g then
        s:switch(g)
      end
    end)
  )
end

function M.folder(s, dir)
  if not dir or dir == '' then
    return ask(s, 'Workspace folder:', function(value)
      M.folder(s, value)
    end, { completion = 'dir', default = vim.fn.getcwd() .. '/' })
  end
  local path = vim.uv.fs_realpath(vim.fs.normalize(dir, { expand_env = false }))
  if not path or vim.fn.isdirectory(path) == 0 then
    return s:message('Choose an existing directory.', true)
  end
  for _, g in ipairs(s.groups) do
    if g.dir == path then
      return s:switch(g)
    end
  end
  local default = vim.fs.basename(path)
  ask(s, 'Name this workspace:', function(name)
    s:write(function(cb)
      tasks.create(name, path, cb)
    end, function(g)
      s.groups[#s.groups + 1] = g
      s:switch(g)
    end)
  end, { default = default })
end

local function compose(s, kind, topic)
  if not need_group(s) then
    return
  end
  local t, chat, file = s.task, s.chat, s.file
  local initial, title, id, task_id = ''
  if kind == 'ask' and (s.busy or not s.selected or (s.tab == 'Agents' and not chat)) then
    return s:message('Select a loaded task or chat before replying.', true)
  end
  local question = kind == 'ask' and questions.current(s) or nil
  local key = s.group.id .. '/' .. kind
  if not s.online then
    return s:message('Reconnect before starting a draft.', true)
  end
  if question then
    title = question.question
  elseif kind == 'research' then
    title = 'Research · ' .. view_text.fit(topic, 65)
    key = key .. '/' .. vim.fn.sha256(topic)
    initial = require('compos.research').draft(topic)
  elseif kind == 'fill' then
    t = ensure_task(s)
    if not t then
      return
    end
    local err
    initial, err = prompts.fill(t)
    if not initial then
      return s:message(err, true)
    end
    title = 'Prepare · ' .. t.title
    task_id = t.id
  elseif kind == 'search' then
    initial, title = prompts.search(), 'Job search'
  elseif kind == 'ask' then
    if chat then
      if chat.permission then
        return s:message('Press Ctrl+C to review this permission request.')
      end
      if chat.kind == 'permission' or chat.attention then
        return s:message('This live request needs a response in desktop Compos.', true)
      end
      if chat.state == 'blocked' then
        return s:message('Open the exact question in Tasks, or check M-x questions in Compos.', true)
      end
      if chat.state == 'archived' then
        return s:message('Archive is read-only. C creates a new chat.', true)
      end
      id = chat.id
      title = chat.title
      -- A direct follow-up after an agent restart still needs the job's
      -- current instructions and recorded answers. Never guess between jobs.
      for _, row in ipairs(s.tasks) do
        if row.project == 'applications' and (row.assignee == id or row.id == chat.task_id) then
          if task_id then
            return s:message('This chat has several jobs. Reply from the intended task.', true)
          end
          t, task_id = row, row.id
        end
      end
    elseif t then
      if
        vim.tbl_contains(t.tags or {}, 'question')
        or (t.state == 'blocked' and vim.startswith(t.status or '', 'Blocked on your answer: '))
      then
        return s:message('No open question here. Refresh with r to check its status.', true)
      end
      task_id = t.id
      title = t.title
    elseif s.card then
      key = key .. '/' .. s.card.id
      title = s.card.kind == 'event' and 'Meeting brief' or 'Discuss · ' .. view_text.fit(s.card.title, 60)
      initial = dashboard.prompt(s.card)
    elseif file then
      title = file.name
      initial = 'About ' .. file.path .. '\n'
    end
  end
  if task_id and (not tasks.valid_id(task_id) or t.dirty or t.duplicate_id) then
    return s:message('Resolve the task in Compos first.', true)
  end
  if task_id then
    -- Never fork an application to a second worker just to reply on its row.
    local owner, err = jobs.owner(t, s.chats)
    if err then
      return s:message(err, true)
    end
    if id and (not owner or id ~= owner.id) then
      return s:message('Task owner changed. Check its original chat before replying.', true)
    end
    if owner then
      if owner.state == 'blocked' or owner.attention or owner.permission then
        open_chat(s, owner.id)
        return s:message('Resolve the existing request in this chat first.')
      end
      id = owner.id
      if not chat and (owner.state == 'stopped' or owner.needs_start) then
        -- Viewing or assigning never restarts a worker. The user can send
        -- the draft from the original conversation when ready.
        open_chat(s, id)
        chat = s.chat
        if not chat or chat.id ~= id then
          return s:message('Original chat unavailable. Refresh before replying.', true)
        end
      end
    end
    -- A draft for a previous assignee must not follow a reassignment.
    key = key .. '/task/' .. vim.json.encode({ task_id, t.assignee or '', id or '' })
    if t.project == 'applications' then
      key = key .. '/' .. vim.fn.sha256((t.title or '') .. '\n' .. (t.source or ''))
    end
  else
    key = question and questions.key(s.group.id, question)
      or key .. '/' .. (id or (kind == 'ask' and file and file.path) or '')
  end
  s:save_draft()
  s.compose = {
    key = key,
    gid = s.group.id,
    id = id,
    task_id = task_id,
    expected_assignee = task_id and (t.assignee or ''),
    application_at_open = task_id and t.project == 'applications' and prompts.identity(t) or nil,
    from_chat = task_id and chat and id == chat.id,
    kind = kind,
    question = question,
    title = title,
    generated = s.card and kind == 'ask' and initial or nil,
    expected_state = task_id and t.state,
    anchor = kind ~= 'new' and kind ~= 'search' and kind ~= 'research' and s.selected and vim.deepcopy(
      s.selected
    ) or nil,
  }
  s.composing = true
  layout.resize(s)
  if not layout.valid(s, 'composer') then
    s.composing = false
    return s:message('Increase window height to compose.', true)
  end
  local b = s.buffers.composer
  vim.bo[b].undolevels = -1
  api.nvim_buf_set_lines(b, 0, -1, false, vim.split(s.drafts[key] or initial, '\n', { plain = true }))
  s.compose.loaded_tick = api.nvim_buf_get_changedtick(b)
  vim.bo[b].undolevels = vim.o.undolevels
  layout.focus(s, 'composer')
  local count = api.nvim_buf_line_count(b)
  api.nvim_win_set_cursor(s.wins.composer, { count, #api.nvim_buf_get_lines(b, count - 1, count, false)[1] })
  s:message((question and 'Answer · ' or id and 'Reply · ' or 'New chat · ') .. (title or s.group.name))
  if initial == '' and not s.drafts[key] then
    vim.cmd('startinsert!')
  end
end

local function review_answer(s, d, tick, submit)
  local q = d.question
  local function valid()
    if
      s.compose ~= d
      or not layout.valid(s, 'composer')
      or tick ~= api.nvim_buf_get_changedtick(s.buffers.composer)
    then
      return false
    end
    local current = questions.current(s)
    if not current or current.id ~= q.id or current.revision ~= q.revision then
      s:message(
        'This question changed or closed. Your draft was kept. Reopen the question to review it.',
        true
      )
      return false
    end
    return true
  end
  if s.reviewing_answer or not valid() then
    return
  end
  local destination = questions.destination(s, q)
  local choices = { 'Save answer only' }
  if destination then
    table.insert(choices, 'Save and resume · ' .. view_text.clean(destination.title))
  end
  table.insert(choices, 'Cancel')
  s.reviewing_answer = d
  vim.ui.select(choices, {
    prompt = view_text.fit(view_text.clean(q.question), 76),
  }, function(choice)
    if s.reviewing_answer ~= d then
      return
    end
    s.reviewing_answer = nil
    if not choice or choice == 'Cancel' or not s:active() or s.writing or not valid() then
      return
    end
    local answer = vim.deepcopy(q)
    if destination and choice == choices[2] then
      answer.resume = destination.id
    elseif choice ~= choices[1] then
      return
    end
    submit(answer)
  end)
end

local function send(s)
  local d = s.compose
  if not d or not s.group or s.group.id ~= d.gid or s.writing then
    return
  end
  local text = table.concat(api.nvim_buf_get_lines(s.buffers.composer, 0, -1, false), '\n')
  if vim.trim(text) == '' then
    return s:message('Write a message first.', true)
  end
  if d.anchor and (not s.selected or d.anchor.kind ~= s.selected.kind or d.anchor.id ~= s.selected.id) then
    return s:message('Selection changed. Reopen this draft on its original row.', true)
  end
  local outgoing, application = text, nil
  if d.task_id then
    local t = s.task
    if d.from_chat and s.chat and s.chat.id == d.id then
      t = vim.iter(s.tasks):find(function(row)
        return row.id == d.task_id
      end)
    end
    if
      not t
      or t.dirty
      or t.duplicate_id
      or t.id ~= d.task_id
      or t.state ~= d.expected_state
      or not tasks.valid_id(d.task_id)
    then
      return s:message('Task changed. Check it and reopen the draft.', true)
    end
    local owner, err = jobs.owner(t, s.chats)
    if err or (owner and owner.id) ~= d.id or (t.assignee or '') ~= d.expected_assignee then
      return s:message(err or 'Task owner changed. Check the linked chat and reopen the draft.', true)
    end
    if
      owner
      and (
        owner.state == 'blocked'
        or owner.attention
        or owner.permission
        or not d.from_chat and (owner.state == 'stopped' or owner.needs_start)
      )
    then
      return s:message('Check the original chat before continuing. Your draft is still here.', true)
    end
    local command = vim.trim(text):lower()
    if
      d.kind == 'ask'
      and s.group.name == 'Job Applications'
      and t.project == 'applications'
      and vim.tbl_contains({ 'apply', 'apply now', 'submit', 'submit now', '/apply' }, command)
    then
      if d.application_at_open ~= prompts.identity(t) then
        return s:message('The job or posting changed. Check it before sending a new Apply request.', true)
      end
      local brief, problem = prompts.apply(t)
      if not brief then
        return s:message(problem, true)
      end
      application = prompts.identity(t)
      outgoing = brief
    else
      outgoing = text .. '\n\n' .. prompts.context(t)
    end
  end
  local tick = api.nvim_buf_get_changedtick(s.buffers.composer)
  vim.cmd('stopinsert')
  local function submit(answer)
    s:write(function(cb)
      local function ack(err, result)
        if not err and s.drafts[d.key] == text then
          s.drafts[d.key] = nil
        end
        cb(err, result)
      end
      if answer then
        return require('compos.answers').send(d.gid, answer, text, ack)
      end
      chats.send(d.gid, d.id, outgoing, {
        title = d.title,
        task_id = d.task_id,
        expected_state = d.expected_state,
        expected_assignee = d.expected_assignee,
        from_chat = d.from_chat,
        application = application,
        draft_only = d.kind == 'fill',
      }, ack)
    end, function(result)
      -- A draft may have been hidden and reopened while Compos was replying.
      -- Clear the accepted version only. Never discard an intervening edit.
      local current = s.compose
      local same_version = current
        and current.key == d.key
        and (
          (current == d and tick == api.nvim_buf_get_changedtick(s.buffers.composer))
          or (
            current ~= d
            and current.loaded_tick == api.nvim_buf_get_changedtick(s.buffers.composer)
            and table.concat(api.nvim_buf_get_lines(s.buffers.composer, 0, -1, false), '\n') == text
          )
        )
      if same_version then
        s:hide_compose()
        s.drafts[d.key] = nil
      else
        s:save_draft()
        if s.drafts[d.key] == text then
          s.drafts[d.key] = nil
        end
      end
      if answer then
        s.notice = result.message
        s:refresh(true)
        return
      end
      s:refresh(true, function()
        if not s.composing then
          open_chat(s, result.id)
        end
        s.notice = 'Message ' .. (result.delivery or 'accepted') .. ' · ' .. (result.title or result.id)
      end)
    end)
  end
  if d.question then
    return review_answer(s, d, tick, submit)
  end
  submit()
end

-- Apply is a deliberate action on a selected job, never part of a refresh,
-- agent assignment, saved draft or batch operation.
function M.apply(s)
  if
    not s:active()
    or api.nvim_get_current_win() ~= s.wins.board
    or not s.group
    or s.group.name ~= 'Job Applications'
    or not vim.tbl_contains({ 'Pending', 'Review', 'Blocked' }, s.tab)
  then
    return s:message('Choose a job on the Job Applications board before applying.', true)
  end
  if s.busy or s.composing or s.writing or s.resolving or s.refreshing or not s.online then
    return s:message('Wait for the board to settle and close any unsent draft before applying.', true)
  end
  local t = ensure_task(s)
  if not t then
    return
  end
  local selected = s:current('board')
  if not selected or selected.kind ~= 'task' or selected.id ~= t.id or not tasks.valid_id(t.id) then
    return s:message('Select the job again. The board changed.', true)
  end
  local text, err = prompts.apply(t)
  if not text then
    return s:message(err, true)
  end
  local owner, problem = jobs.owner(t, s.chats)
  if problem then
    return s:message(problem, true)
  end
  if
    questions.current(s) or (owner and (owner.attention or owner.permission or owner.state == 'blocked'))
  then
    return s:message('Resolve the existing request in the inbox first.', true)
  end
  if owner and vim.tbl_contains({ 'working', 'running', 'starting' }, owner.state) then
    return s:message('The original agent is already working. Check the chat.', true)
  end
  local gid = s.group.id
  local digest = prompts.identity(t)
  local opts = {
    task_id = t.id,
    expected_state = t.state,
    expected_assignee = t.assignee or '',
    from_chat = owner ~= nil,
    application = digest,
    title = t.title,
  }
  s:write(function(cb)
    chats.send(gid, owner and owner.id or nil, text, opts, cb)
  end, function(row)
    s:refresh(true, function()
      if s:active() and not s.composing and s.task and s.task.id == t.id then
        open_chat(s, row.id)
      end
      s.notice = 'Application request sent · check the inbox for any blocker'
    end)
  end)
end

local function assign(s)
  local t = ensure_task(s)
  if not t then
    return
  end
  local g = s.group.id
  if t.applied or t.state == 'cancelled' then
    return s:message('Closed task. Reopen it first.', true)
  end
  local owner, err = jobs.owner(t, s.chats)
  if err then
    return s:message(err, true)
  end
  if owner then
    return open_chat(s, owner.id)
  end
  if jobs.verify(t) then
    return s:message('Check the receipt first. Do not repeat this submission.', true)
  end
  local id, state = t.id, t.state
  confirm(s, 'Start or open the agent for ' .. t.title .. '?', function()
    local current = ensure_task(s)
    if
      not current
      or current.id ~= id
      or current.state ~= state
      or jobs.verify(current)
      or current.applied
    then
      return s:message('Task changed. Refresh before assigning it.', true)
    end
    local linked, problem = jobs.owner(current, s.chats)
    if linked or problem then
      return s:message(problem or 'Task owner changed. Refresh and open its chat.', true)
    end
    s:write(function(cb)
      chats.assign(g, id, state, cb)
    end, function(row)
      s:refresh(true, function()
        open_chat(s, row.id)
        s.notice = 'Agent ' .. (row.delivery or 'opened')
      end)
    end)
  end)
end

local function stop(s)
  local c = s.chat
  if not c then
    return s:message('Choose an agent first.', true)
  end
  confirm(s, 'Interrupt this turn in ' .. c.title .. '?', function()
    s:write(function(cb)
      chats.stop(s.group.id, c.id, cb)
    end, function()
      s:message('Interrupt requested')
      s:refresh(true)
    end)
  end)
end

local function back(s, pane)
  if pane == 'composer' then
    return s:hide_compose()
  end
  if pane == 'inbox' then
    s.inbox_open = false
    layout.focus(s, 'board')
    layout.resize(s)
    return s:render()
  end
  if pane == 'detail' or pane == 'rail' then
    layout.focus(s, 'board')
    if s.small then
      s.show_detail = false
      layout.resize(s)
      s:render()
    end
    return
  end
  if s.composing then
    return s:hide_compose()
  end
  if s.writing then
    return s:message('Waiting for Compos. Close after the operation finishes.', true)
  end
  s:detach()
  layout.close(s)
end

local function cycle(s, pane, delta)
  if pane == 'board' and delta == 1 and s.tab == 'Files' and s.small and not s.composing then
    return focus_detail(s)
  end
  local windows = {}
  for _, p in ipairs({ 'rail', 'board', 'detail', 'composer', 'inbox' }) do
    if layout.valid(s, p) then
      table.insert(windows, p)
    end
  end
  for i, p in ipairs(windows) do
    if p == pane then
      layout.focus(s, windows[(i - 1 + delta) % #windows + 1])
      return
    end
  end
end

local function switch(s, delta)
  for i, t in ipairs(s.tabs) do
    if t == s.tab then
      return s:change_tab(s.tabs[(i - 1 + delta) % #s.tabs + 1])
    end
  end
end

function M.maps(s, b, pane)
  local function map(key, fn, label, mode)
    vim.keymap.set(
      mode or 'n',
      key,
      fn,
      { buffer = b, silent = true, nowait = true, desc = 'Compos ' .. label }
    )
  end

  map('q', function()
    back(s, pane)
  end, 'back')
  map('<Tab>', function()
    cycle(s, pane, 1)
  end, 'next pane')
  map('<S-Tab>', function()
    cycle(s, pane, -1)
  end, 'previous pane')
  map('?', function()
    layout.popup(require('compos.help'))
  end, 'help')
  if pane == 'inbox' then
    map('<CR>', function()
      inbox.visit(s)
    end, 'open request')
    map('r', function()
      s:connect()
    end, 'refresh inbox')
    map('<BS>', function()
      layout.focus(s, 'board')
    end, 'focus board')
    for key, step in pairs({ j = 1, k = -1, ['<Down>'] = 1, ['<Up>'] = -1, G = 1, gg = -1 }) do
      map(key, function()
        move(s, pane, step, key == 'G' or key == 'gg')
      end, 'navigate inbox')
    end
    map('<LeftMouse>', function()
      local mouse = vim.fn.getmousepos()
      if mouse.winid ~= s.wins.inbox or mouse.line < 1 then
        return
      end
      layout.focus(s, 'inbox')
      api.nvim_win_set_cursor(s.wins.inbox, { mouse.line, 0 })
      M.on_cursor(s, 'inbox')
    end, 'select request')
    return
  end
  map('<C-c>', function()
    require('compos.permission_ui').review(s, pane)
  end, 'review permission')
  if pane == 'composer' then
    map('<C-s>', function()
      send(s)
    end, 'send', { 'n', 'i' })
    map('<CR>', function()
      send(s)
    end, 'send')
    return
  end
  map('<CR>', function()
    enter(s, pane)
  end, 'open')
  map('<BS>', function()
    layout.focus(s, 'board')
  end, 'focus board')
  map('r', function()
    if pane ~= 'rail' and s.tab == 'Files' then
      return require('compos.file_actions').modify(s, 'rename')
    end
    if s.meetings and (s.tab == 'Meetings' or s.tab == 'People') then
      meetings.stop(s.meetings)
      meetings.load(s)
      if s.tab == 'Meetings' then
        meetings.refresh(s)
      end
    end
    s:connect()
  end, 'refresh or rename file')
  map('o', function()
    M.folder(s)
  end, 'open folder')
  map('gb', function()
    inbox.focus(s)
  end, 'global inbox')
  map('gB', function()
    if s.group then
      s:change_tab('Blocked')
    end
  end, 'blocked in this workspace')
  map('gw', function()
    M.pick(s)
  end, 'switch workspace')
  map('[t', function()
    switch(s, -1)
  end, 'previous view')
  map(']t', function()
    switch(s, 1)
  end, 'next view')
  if pane == 'board' then
    for _, key in ipairs({ 'h', 'l', 'H' }) do
      map(key, function()
        if s.tab ~= 'Files' then
          local count = vim.v.count > 0 and tostring(vim.v.count) or ''
          return vim.cmd.normal({ args = { count .. key }, bang = true })
        end
        if key == 'H' then
          s.show_hidden = not s.show_hidden
          tree.reload(s)
          return s:render()
        end
        if key == 'l' and s.file and not s.file.dir then
          return edit(s)
        end
        tree.horizontal(s, key == 'l')
      end, ({ h = 'collapse or parent', l = 'expand or open', H = 'toggle hidden files' })[key])
    end
  end
  if pane == 'detail' then
    for _, step in ipairs({ { ']v', 'next' }, { '[v', 'prev' } }) do
      map(step[1], function()
        if s.chat then
          require('compos.chatbar').choose(s, step[2])
        end
      end, step[2] .. ' chat view')
    end
    map('za', function()
      toggle_tool(s)
    end, 'toggle tool result')
  else
    -- The detail pane keeps native numeric counts, e.g. 3l.
    for i = 1, 9 do
      map(tostring(i), function()
        if s.tabs[i] then
          s:change_tab(s.tabs[i])
        end
      end, 'tab ' .. i)
    end
    for key, step in pairs({ j = 1, k = -1, ['<Down>'] = 1, ['<Up>'] = -1, G = 1, gg = -1 }) do
      map(key, function()
        move(s, pane, step, key == 'G' or key == 'gg')
      end, 'navigate')
    end
  end
  map('<LeftMouse>', function()
    local m = vim.fn.getmousepos()
    if s.chat and m.winid == s.wins.detail and m.line == 0 and m.winrow == 1 then
      -- Let Neovim dispatch the winbar's native click regions. Remapping
      -- this event would recurse into our dashboard row handler.
      api.nvim_feedkeys(vim.keycode('<LeftMouse>'), 'ni', false)
      return
    end
    if m.winid ~= s.wins[pane] or m.line < 1 then
      return
    end
    if pane == 'board' then
      for _, hit in ipairs(s.targets or {}) do
        if hit.line == m.line and m.column - 1 >= hit.first and m.column - 1 < hit.last then
          return s:change_tab(hit.id)
        end
      end
    end
    layout.focus(s, pane)
    api.nvim_win_set_cursor(m.winid, { m.line, 0 })
    M.on_cursor(s, pane)
    if pane == 'rail' then
      enter(s, pane)
    end
  end, 'select')
  if pane == 'rail' then
    return
  end
  if pane == 'board' then
    map('E', function()
      if s.tab == 'Files' then
        return require('compos.file_actions').explore(s)
      end
      vim.cmd.normal({ args = { vim.v.count1 .. 'E' }, bang = true })
    end, 'open Snacks Explorer from Files')
  end
  map('/', function()
    ask(s, 'Filter:', function(v)
      s.filter = v
      s:render()
    end, { default = s.filter, allow_empty = true })
  end, 'filter')
  map('<Esc>', function()
    if s.tab == 'People' and s.filter == '' then
      meetings.stop(s.meetings)
    end
    s.filter = ''
    s.notice = nil
    s.error = nil
    s:render()
  end, 'clear filter')
  map('a', function()
    create(s, true)
  end, 'add link')
  map('c', function()
    create(s, false)
  end, 'add task')
  map('+', function()
    local t = ensure_task(s)
    if t then
      create(s, false, t)
    end
  end, 'add child')
  map('N', function()
    local t = ensure_task(s)
    if t then
      ask(s, 'Append note:', function(v)
        update(s, t, { note = v })
      end)
    end
  end, 'note')
  map('R', function()
    if s.tab == 'Files' then
      return s:connect()
    end
    local t = ensure_task(s)
    if t then
      ask(s, 'Rename:', function(v)
        update(s, t, { title = v })
      end, { default = t.title })
    end
  end, 'rename task or refresh files')
  map('d', function()
    if s.tab == 'Files' then
      return require('compos.file_actions').modify(s, 'delete')
    end
    complete(s)
  end, 'complete task, reopen task or delete file')
  map('u', function()
    status(s)
  end, 'change state')
  map('m', function()
    assign(s)
  end, 'assign agent')
  map('x', function()
    stop(s)
  end, 'interrupt agent')
  map('i', function()
    compose(s, 'ask')
  end, 'ask or reply')
  map('C', function()
    compose(s, 'new')
  end, 'new chat')
  map('s', function()
    if s.tab == 'People' then
      return meetings.review(s)
    end
    if s.tab == 'Research' or s.tab == 'Meetings' then
      return
    end
    compose(s, 'search')
  end, 'job search or review a profile source')
  map('f', function()
    if s.group and s.group.name == 'Job Applications' then
      if pane == 'board' then
        return M.apply(s)
      end
      return s:message('Use f on the job board to apply, or F for a draft only.')
    end
    compose(s, 'fill')
  end, 'apply and submit the selected job')
  map('F', function()
    compose(s, 'fill')
  end, 'prepare without submitting')
  map('e', function()
    if s.tab == 'Research' then
      return dashboard.edit(s)
    end
    edit(s)
  end, 'edit file')
  map('y', function()
    local v = s.file and s.file.path or s.task and s.task.source
    if v and v ~= '' then
      vim.fn.setreg('"', v)
      s:message('Copied to the unnamed register.')
    end
  end, 'yank path or source')
end
-- Install contextual shortcuts only in the views that use them. In particular
-- gx keeps its native URL behavior in chat and task details.
function M.view_maps(s, b, pane)
  if pane ~= 'board' and pane ~= 'detail' then
    return
  end
  local prev = vim.b[b].compos_context or ''
  local tab = (dashboard.is_view(s.tab) or s.tab == 'Files') and s.tab or ''
  local document = tab == 'Files' and require('compos.documents').kind(s.file)
  local context = document and 'Files/document' or tab
  if prev == context then
    return
  end
  for _, k in ipairs(vim.b[b].compos_context_keys or {}) do
    pcall(vim.keymap.del, 'n', k, { buffer = b })
  end
  local keys = {}
  local function bind(k, f, desc)
    vim.keymap.set('n', k, f, { buffer = b, silent = true, nowait = true, desc = 'Compos ' .. desc })
    keys[#keys + 1] = k
  end
  if tab ~= '' then
    bind('gx', function()
      dashboard.links(s)
    end, 'open source')
  end
  if document then
    for key, delta in pairs({ ['[p'] = -1, [']p'] = 1, P = 0 }) do
      bind(key, function()
        require('compos.documents').navigate(s, delta * vim.v.count1)
      end, delta == 0 and 'toggle page and text' or 'turn page')
    end
  end
  if tab == 'Research' then
    bind('D', function()
      ask(s, 'Research question', function(topic)
        if s.tab == 'Research' then
          compose(s, 'research', topic)
        end
      end)
    end, 'new deep research draft')
  elseif tab == 'Meetings' or tab == 'People' then
    bind('p', function()
      meetings.lookup(s)
    end, 'search public profiles')
    bind('A', function()
      meetings.lookup(s, true)
    end, 'attach an exact public link')
  end
  vim.b[b].compos_context = context
  vim.b[b].compos_context_keys = keys
end
return M
