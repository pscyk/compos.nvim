-- The controller owns navigation, server calls and input. The view consumes
-- snapshots only, and returns the buffer lines mapped to navigable objects.
local text = require('compos.view_text')
local api = vim.api
local style = require('compos.style')
local questions = require('compos.questions')
local dashboard = require('compos.dashboard')
local cards = require('compos.dashboard_view')
local jobs = require('compos.jobs')
local M = {}

local function present(s)
  return type(s) == 'string' and s:find('%S') ~= nil
end

local function name(s, fallback)
  return present(s) and text.clean(s) or fallback
end

local function matches(selection, kind, id)
  return selection and selection.kind == kind and selection.id == id
end

local function entry(kind, id, label)
  return { kind = kind, id = id, label = label }
end

local states = {
  -- role, color, short marker
  inbox = { 'inbox', 'Blue', '○' },
  todo = { 'to do', 'Dim', '○' },
  pending = { 'pending', 'Dim', '○' },
  review = { 'review', 'Warn', '◐' },
  doing = { 'in progress', 'Cyan', '●' },
  waiting = { 'waiting', 'Violet', '◷' },
  blocked = { 'blocked', 'Error', '!' },
  done = { 'done', 'Mint', '✓' },
  applied = { 'applied', 'Mint', '✓' },
  cancelled = { 'cancelled', 'Muted', '×' },
  idle = { 'idle', 'Muted', '○' },
  working = { 'working', 'Cyan', '●' },
  running = { 'running', 'Cyan', '●' },
  observing = { 'observing', 'Violet', '◉' },
  failed = { 'failed', 'Error', '!' },
  stopped = { 'stopped', 'Muted', '■' },
  archived = { 'archived', 'Muted', '◇' },
}

local function status(row, agent)
  local key = name(row.state, agent and 'idle' or 'todo'):lower()
  if not agent and row.stalled then
    return { 'stopped', 'Error', '!' }
  end
  if not agent and row.project == 'applications' then
    if row.applied == true then
      key = 'applied'
    elseif key == 'todo' then
      key = 'pending'
    end
  end
  return states[key] or { key, 'Dim', '·' }
end

local function section(f, title, count)
  f:pair({ title:upper(), 'Section' }, count and { tostring(count), 'Muted' })
end

local function message(f, title, hint)
  f:line({ { title, 'Dim' } })
  if hint and f.height > 8 then
    f:wrap(hint, 'Muted')
  end
end

local function render_group(f, group, s, alerts, dash_map)
  local active = s.group and group.id == s.group.id and not s.all_ops
  local title = name(group.name, 'Untitled workspace')
  local count = alerts and alerts[group.id]
  local right
  if count and count.needs > 0 and f.width >= 20 then
    right = { '!' .. count.needs, 'Warn' }
  elseif count and count.tech > 0 and f.width >= 20 then
    right = { '×' .. count.tech, 'Error' }
  elseif active and s.dash_staleness and s.dash_staleness.status == 'stale' and f.width >= 22 then
    right = { 'Δ' .. tostring(s.dash_staleness.changes or 1), 'Warn' }
  elseif active and s.dash_staleness and s.dash_staleness.status == 'fresh' and f.width >= 22 then
    right = { '◆', 'Mint' }
  elseif dash_map and dash_map[group.id] and f.width >= 22 then
    right = { '◆', 'Cyan' }
  end
  f:pair(
    { title, active and 'Accent' or 'Dim' },
    right,
    entry('group', group.id, title),
    active,
    { active and '▸ ' or '  ', 'Mint' }
  )
end

local function chat_title(c)
  local title = name(c.title, 'Untitled chat')
  return title:gsub('^%*chat:.-:(%d+)%*$', 'Chat %1')
end

-- Render each chat at most once. Restored sessions can have missing parents,
-- or old relationships which no longer form a tree.
local function render_chats(f, chats, s)
  local index, children, drawn = {}, {}, {}
  for _, c in ipairs(chats) do
    index[c.id] = true
    if present(c.parent) then
      local bucket = children[c.parent] or {}
      bucket[#bucket + 1] = c
      children[c.parent] = bucket
    end
  end
  local function visit(c, depth)
    if drawn[c.id] then
      return
    end
    drawn[c.id] = true
    local st = status(c, true)
    local title = chat_title(c)
    local active = matches(s.selected, 'chat', c.id)
    local indent = string.rep('  ', math.min(depth, 3))
    local right = f.width - #indent >= 29 and { st[1], st[2] }
    f:pair(
      { title, active and 'Title' or nil },
      right,
      entry('chat', c.id, title),
      active,
      { indent .. st[3] .. ' ', st[2] }
    )
    for _, sub in ipairs(children[c.id] or {}) do
      visit(sub, depth + 1)
    end
  end
  for _, c in ipairs(chats) do
    if not index[c.parent] then
      visit(c, 0)
    end
  end
  for _, c in ipairs(chats) do
    visit(c, 0)
  end
end

local function rail(f, s)
  local groups, chats = s.groups or {}, s.chats or {}
  local alerts = {}
  for _, row in ipairs(s.inbox_rows or {}) do
    local gid = row.group or ''
    local bucket = alerts[gid] or { needs = 0, tech = 0 }
    if row.technical then
      bucket.tech = bucket.tech + 1
    else
      bucket.needs = bucket.needs + 1
    end
    alerts[gid] = bucket
  end
  local link = s.online == false and { '○ Offline', 'Error' }
    or s.busy and { '◌ Syncing', 'Warn' }
    or { '● Online', 'Mint' }
  f:pair({ 'COMPOS', 'Accent' }, link)
  f:rule()
  section(f, 'Workspaces', #groups)
  if #groups > 1 then
    local on = s.all_ops == true
    local total_needs = s.inbox_count or 0
    f:pair(
      { '◉ ALL OPS', on and 'Accent' or 'Bridge' },
      total_needs > 0 and f.width >= 20 and { '!' .. total_needs, 'Warn' } or nil,
      entry('all_ops', 'all', 'ALL OPS'),
      on,
      { on and '▸ ' or '  ', 'Mint' }
    )
  end
  local dash_map = package.loaded['compos.cache'] and require('compos.cache').peek_dashboards() or nil
  for _, group in ipairs(groups) do
    render_group(f, group, s, alerts, dash_map)
  end
  if #groups == 0 then
    message(f, 'No workspaces')
  end
  -- Keep the left column clean (Workspaces + Global Inbox) in live cockpit
  -- sessions while preserving Agents in raw snapshot tests without s.config.
  if not s.config then
    f:line()
    section(f, 'Agents', #chats)
    render_chats(f, chats, s)
    if #chats == 0 then
      message(f, 'No open chats')
    end
  end
end

-- Center the visible range around the active tab. Leave a chevron wherever
-- [t or ]t would reveal a hidden tab; truncate only on exceptionally small panes.
local function tabs(f, s, hits)
  local labels, widths, selected = {}, {}, 1
  local names = s.tabs or {}
  if #names == 0 then
    return
  end
  for i, tab in ipairs(names) do
    if tab == s.tab then
      selected = i
    end
    local count = s.counts and s.counts[tab] or 0
    local show = (tab == 'Blocked' or tab == 'Review') and count > 0
    local show_cur = tab == s.tab and tab ~= 'Overview' and tab ~= 'Graph'
    labels[i] = ' ' .. tab .. (show_cur and ' ' .. #s.rows or show and ' ' .. count or '') .. ' '
    widths[i] = text.width(labels[i])
  end
  local first, last, used = selected, selected, widths[selected]
  local function extent(a, b)
    return (a > 1 and text.width('‹ ') or 0) + (b < #names and text.width(' ›') or 0)
  end
  while true do
    local left = first > 1 and used + widths[first - 1] + extent(first - 1, last) <= f.width
    local right = last < #names and used + widths[last + 1] + extent(first, last + 1) <= f.width
    if right and (not left or last - selected <= selected - first) then
      last = last + 1
      used = used + widths[last]
    elseif left then
      first = first - 1
      used = used + widths[first]
    else
      break
    end
  end
  local runs, col = {}, #f.pad
  local function put(label, face, id)
    runs[#runs + 1] = { label, face }
    hits[#hits + 1] = { id = id, line = #f.lines + 1, first = col, last = col + #label }
    col = col + #label
  end
  if used + extent(first, last) > f.width then
    put(text.fit(names[selected], f.width), 'Tab', names[selected])
  else
    if first > 1 then
      put('‹ ', 'Muted', names[first - 1])
    end
    for i = first, last do
      local pending = s.counts and (s.counts[names[i]] or 0) > 0
      local hint = pending and (names[i] == 'Blocked' and 'Error' or names[i] == 'Review' and 'Warn')
      put(labels[i], selected == i and 'Tab' or hint or 'Dim', names[i])
    end
    if last < #names then
      put(' ›', 'Muted', names[last + 1])
    end
  end
  f:line(runs)
end

local function board(f, s, hits)
  local title = s.all_ops and '◉ ALL OPS' or (s.group and name(s.group.name, 'Workspace') or 'Workspaces')
  local counter
  if s.online == false then
    counter = { 'Offline', 'Error' }
  elseif s.busy then
    counter = { 'Syncing', 'Muted' }
  elseif s.counts and s.counts.Review then
    local counts = s.counts
    local summary = s.jobs
        and string.format('%d pending · %d applied', counts.Pending or 0, counts.Applied or 0)
      or string.format('%d open · %d review', counts.Open or 0, counts.Review)
    if text.width(title .. '   ' .. summary) <= f.width then
      counter = { summary, 'Dim' }
    elseif counts.Review > 0 and text.width(title) + 12 < f.width then
      counter = { counts.Review .. ' review', 'Warn' }
    end
  end
  f:pair({ title, 'Title' }, counter)
  f:rule()
  tabs(f, s, hits)
  if s.counts and (s.counts.Inbox or 0) > 0 then
    local needs, blocked = s.counts.NeedsYou, s.counts.Blocked
    local label = needs .. (needs == 1 and ' needs you' or ' need you')
    f:pair(
      { 'gb  Inbox · ' .. label, needs > 0 and 'Warn' or 'Dim' },
      { 'gB  ' .. blocked .. ' blocked here', blocked > 0 and 'Error' or 'Muted' }
    )
  end
  if s.tab == 'Review' then
    f:wrap(
      s.jobs and 'Check a draft or verify a receipt. Use d only after submission.'
        or 'Check the result and decide what to do next.',
      'Muted'
    )
  elseif s.tab == 'Blocked' then
    f:wrap('All blocked tasks in this workspace', 'Muted')
  elseif s.tab == 'Tasks' and s.jobs then
    f:wrap('Other tasks and questions · Jobs have their own views', 'Muted')
  end
  if present(s.filter) then
    f:line({ { '/ ', 'Mint' }, { s.filter, 'Cyan' } })
  end
  if present(s.error) then
    f:wrap(s.error, 'Error')
  elseif present(s.notice) then
    f:line({ { s.notice, 'Dim' } })
  end
  if f.height > 11 then
    f:line()
  end

  if s.tab == 'Overview' then
    return require('compos.overview').board(f, s)
  end
  if s.tab == 'Graph' then
    return require('compos.intel_view').board(f, s)
  end
  if dashboard.is_view(s.tab) then
    return cards.board(f, s)
  end
  if #s.rows == 0 then
    if present(s.filter) then
      message(f, 'No matches', 'Change the filter with /')
    elseif s.busy then
      message(f, 'Loading…')
    elseif s.online == false then
      message(f, 'Disconnected', 'Start Compos and refresh')
    elseif s.tab == 'Pending' then
      message(f, 'No pending jobs', 'Press a to add a posting')
    elseif s.tab == 'Open' then
      message(f, 'No open tasks', 'Press c to create a task')
    elseif s.tab == 'Blocked' then
      message(f, 'No blocked tasks here', 'gb opens the inbox for all workspaces')
    elseif s.tab == 'Review' then
      message(f, 'Nothing to review')
    elseif s.tab == 'Applied' then
      message(f, 'No recorded submissions')
    elseif s.tab == 'Agents' then
      message(f, 'No open chats')
    elseif s.tab == 'Files' then
      message(f, 'No files in this directory')
    else
      message(f, 'No items here')
    end
  elseif s.tab == 'Agents' then
    render_chats(f, s.rows, s)
    if s.archive_next or s.archive_page and s.archive_page.previous then
      f:wrap(':ComposArchives next / prev / first', 'Muted')
    end
  elseif s.tab == 'Projects' then
    for _, group in ipairs(s.rows) do
      render_group(f, group, s)
    end
  elseif s.tab == 'Files' then
    local tree = require('compos.file_tree')
    for _, row in ipairs(s.rows) do
      local active = matches(s.selected, 'file', row.id)
      local label = name(row.name, name(row.path, 'Untitled'))
      local icon = (row.icon or (row.dir and '▸' or '·')) .. ' '
      local guides = text.fit(tree.guides(row), math.max(0, f.width - text.width(icon) - 8))
      local available = f.width - text.width(guides) - text.width(icon)
      local badge = row.badge and available >= 8 and row.badge or ''
      local shown = text.fit(label, available - (badge == '' and 0 or text.width(badge) + 1))
      local tint = row.tint or (row.dir and 'Blue' or nil)
      f:line({
        { guides, 'Muted' },
        { icon, row.dir and 'Blue' or 'Dim', hl_group = row.icon_hl },
        { shown, active and 'Title' or tint },
        badge ~= '' and string.rep(' ', available - text.width(shown) - text.width(badge)) or '',
        { badge, row.tint },
      }, entry('file', row.id, label), active)
    end
  else
    for _, row in ipairs(s.rows) do
      local active = matches(s.selected, 'task', row.id)
      local st = status(row)
      local label = name(row.title, 'Untitled task')
      local badge, why, next_step = jobs.summary(row)
      local explain = badge and (s.tab == 'Blocked' or s.tab == 'Review')
      if explain then
        local stuck = row.state == 'blocked' or row.stalled
        st = { badge, stuck and 'Error' or 'Warn', stuck and '!' or '◐' }
      end
      local indent = present(row.parent) and '  ' or ''
      f:pair(
        { label, active and 'Title' or nil },
        f.width >= 24 and { st[1], st[2] },
        entry('task', row.id, label),
        active,
        { indent .. st[3] .. '  ', st[2] }
      )
      if explain then
        f:line({ '   ', { next_step or why, 'Dim' } }, nil, active)
      end
    end
  end
  if s.tab == 'Files' and (s.hidden_count or 0) > 0 and not present(s.filter) then
    local count = s.hidden_count
    f:line({ { ('  (%d hidden item%s)  H to show'):format(count, count == 1 and '' or 's'), 'Muted' } })
  end
end

local function detail_header(f, label, title, badge)
  f:pair({ label:upper(), 'Accent' }, badge)
  f:rule()
  f:wrap(title, 'Title')
end

local function field(f, label, value, face)
  if not present(value) then
    return
  end
  f:line()
  section(f, label)
  for _, line in ipairs(vim.split(value, '\n', { plain = true })) do
    local ink = line:match('^https?://') and 'Link' or line:match('^%- %[[xX]%]') and 'Mint' or face
    f:wrap(line, ink)
  end
end

-- Put the prompt below the transcript so it stays visible while following
-- a long conversation, including a chat with no previous messages.
local function question_card(f, s, q, show_prompt)
  local destination = questions.destination(s, q)
  f:line()
  f:rule()
  f:pair({ 'NEEDS YOUR ANSWER', 'Warn' }, { 'i  answer', 'Mint' })
  if show_prompt then
    f:wrap(q.question, 'Title')
  end
  for i, option in ipairs(q.options or {}) do
    f:wrap(('%d. %s'):format(i, option[1]), 'Cyan')
    if present(option[2]) then
      f:wrap(option[2], 'Dim', '   ')
    end
  end
  f:line()
  if destination then
    f:wrap('Linked agent · ' .. chat_title(destination), 'Dim')
    f:wrap('Ctrl+s to review. Save only or resume this agent.', 'Mint')
  else
    f:wrap('Ctrl+s to review and save without resuming an agent.', 'Mint')
  end
end

local function task(f, t, s)
  local st = status(t)
  detail_header(f, name(t.project, 'Task'), name(t.title, 'Untitled task'), { st[3] .. ' ' .. st[1], st[2] })
  if present(t.id) then
    f:line({ { t.id, 'Muted' } })
  end
  local q = questions.current(s)
  if q then
    question_card(f, s, q, q.kind == 'blocked')
  end
  local label, reason, next_step = jobs.summary(t)
  if t.project == 'applications' and t.state == 'done' and t.applied ~= true then
    f:wrap('Task complete · submission unconfirmed', 'Warn')
  end
  if label and not q then
    field(f, label, reason, 'Warn')
    field(f, 'Next step', next_step, 'Mint')
    if present(t.updated) then
      f:line({ { 'Updated ' .. t.updated, 'Muted' } })
    end
  elseif not q then
    field(f, 'Status', t.status)
  end
  field(f, 'Goal', t.goal)
  field(f, 'Notes', t.notes)
  if present(t.source) and not (present(t.notes) and t.notes:find(t.source, 1, true)) then
    field(f, 'Source', t.source, 'Link')
  end
  local linked = {}
  for _, c in ipairs(s.chats or {}) do
    if c.task_id == t.id or c.id == t.assignee then
      linked[#linked + 1] = c
    end
  end
  if #linked > 0 then
    f:line()
    section(f, 'Linked chats', #linked)
    render_chats(f, linked, s)
  elseif present(t.assignee) then
    field(f, 'Assigned to', t.assignee, 'Dim')
  end
end

local function conversation(f, c, s)
  local q = questions.current(s)
  local level = require('compos.chatbar').level(s)
  if not q and not c.permission and not c.live_question and present(c.message) then
    f:wrap(c.message, status(c, true)[2])
  end
  if c.cursor and not c.reopened then
    f:wrap(':ComposOlder  Load earlier messages', 'Muted')
  end
  if c.history and not c.reopened then
    f:wrap(':ComposLatest  Return to the end', 'Muted')
  end
  f:line()
  if c.read_error then
    f:wrap(c.read_error, 'Error')
  elseif present(c.text) or (level == 'summary' and c.summary) then
    require('compos.transcript').render(f, c, s.opened_tools, level)
  elseif not q and not c.permission and not c.live_question then
    message(f, 'No messages yet')
  end
  if c.permission then
    local p = c.permission
    f:line()
    f:rule()
    f:line({ { 'PERMISSION REQUEST', 'Warn' } })
    f:wrap(text.clean(p.title), 'Title')
    f:wrap('Ctrl+C  Review permission', 'Mint')
    f:wrap((p.allow and 'Ctrl+Y  Allow once    ' or '') .. (p.deny and 'Ctrl+N  Deny once' or ''), 'Dim')
  elseif c.live_question then
    local live = c.live_question
    f:line()
    f:rule()
    f:pair({ 'LIVE QUESTION', 'Warn' }, { 'i  answer', 'Mint' })
    f:wrap(vim.fn.strtrans(text.clean(live.question)), 'Title')
    for _, label in ipairs(live.answers) do
      f:wrap('• ' .. vim.fn.strtrans(text.clean(label)), 'Cyan')
    end
    f:wrap('i  Choose or type an answer to resume this agent.', 'Mint')
  elseif q then
    question_card(f, s, q, true)
  elseif c.state == 'archived' and c.original_id then
    f:line()
    f:wrap(
      c.reopened and ':ComposResume  Open the existing chat' or ':ComposResume  Restore without sending',
      'Mint'
    )
  end
end

local function file(f, item, group)
  local dir = item.dir == true
  detail_header(f, dir and 'Directory' or 'Preview', name(item.name, 'File'))
  if present(item.path) then
    f:wrap(vim.fn.fnamemodify(item.path, ':~'), 'Dim')
  end
  f:line()
  if dir then
    message(f, item.open and 'Enter to collapse' or 'Enter to expand')
    return
  end
  if require('compos.research').raster(item.path) then
    return cards.figure(f, item.path, 'gx  Open full size', group)
  end
  if not present(item.text) then
    message(f, name(item.message, 'No preview available'))
    return
  end
  if require('compos.preview_text').markdown(item) then
    return require('compos.dash_markdown').render(f, {
      group = group,
      dash_info = { md_path = item.path },
      dash_hide_images = true,
    }, item.text)
  end
  local lines = vim.split(item.text, '\n', { plain = true })
  local digits = #tostring(#lines)
  for i, line in ipairs(lines) do
    local num = f.width > 16 and string.format('%' .. digits .. 'd  ', i) or ''
    f:line({ { num, 'Muted' }, { line:gsub('\t', '  '), line:match('^#+ ') and 'Blue' or nil } })
  end
  if item.truncated == true then
    f:line({ { 'Preview truncated', 'Muted' } })
  end
end

local function empty_chat(f, s)
  if s.tab == 'Explore' then
    f:line({ { 'EXPLORE CHAT', 'Accent' } })
    f:rule()
    f:wrap('Ask about this entry or change the collection.', 'Title')
    f:line()
    f:wrap('Press i to draft a request for this selection. Use gD to plan the full collection.', 'Dim')
    return
  end
  local heading = s.chat_pinned and 'CHAT · PINNED' or 'WORKSPACE CHAT'
  detail_header(f, heading, 'Workspace Chat Ready', { '○ idle', 'Muted' })
  f:line()
  message(
    f,
    'No active chat in this workspace yet.',
    'Press C to start a new chat or i to ask about the selected item.'
  )
  f:line()
  if s.chat_pinned then
    f:wrap('gp  Unpin chat from right pane', 'Dim')
  else
    f:wrap('gp  Pin chat across all tabs', 'Dim')
  end
  if s.tab == 'Overview' then
    f:wrap('gG  Open Ontology Graph & Matrix', 'Dim')
  end
end

local function detail(f, s)
  if s.chat then
    conversation(f, s.chat, s)
  elseif s.tab == 'Overview' or s.tab == 'Graph' or s.tab == 'Explore' or s.chat_pinned then
    empty_chat(f, s)
  elseif dashboard.is_view(s.tab) then
    cards.detail(f, s)
  elseif s.task then
    task(f, s.task, s)
  elseif s.file and s.document then
    require('compos.documents').paint(f, s.document)
  elseif s.file then
    file(f, s.file, s.group)
  elseif s.group then
    local group = s.group
    if s.selected and s.selected.kind == 'group' then
      for _, g in ipairs(s.groups or {}) do
        if g.id == s.selected.id then
          group = g
          break
        end
      end
    end
    detail_header(f, 'Workspace', name(group.name, 'Untitled'))
    if present(group.dir) then
      f:wrap(vim.fn.fnamemodify(group.dir, ':~'), 'Dim')
    end
    f:line()
    message(f, 'Select a task, chat or file', 'Use [t and ]t to switch views')
  else
    message(f, 'Select a workspace')
  end
end

function M.render(buf, pane, state, width, height)
  if not api.nvim_buf_is_loaded(buf) then
    return {}, {}
  end
  style.setup()
  local f = text.frame(math.max(1, width), math.max(1, height))
  local hits = {}
  if state.tab == 'Explore' and (pane == 'rail' or pane == 'board') then
    local explorer = require('compos.explore_view')
    if require('compos.explore').listing(state, pane) then
      explorer.list(f, state)
    else
      explorer.detail(f, state)
    end
  elseif pane == 'inbox' then
    require('compos.inbox').render(f, state)
  elseif pane == 'rail' then
    rail(f, state)
  elseif pane == 'board' then
    board(f, state, hits)
  elseif pane == 'detail' then
    detail(f, state)
  else
    error('Unknown Compos pane ' .. tostring(pane))
  end
  f:paint(buf)
  return f.entries, hits, f.figure, f.figures, f.md_rows
end

return M
