local api = vim.api
local layout = require('compos.layout')
local state = require('compos.state')
local view = require('compos.view')
local preview_text = require('compos.preview_text')
local documents = require('compos.documents')
local groups = require('compos.tasks')
local chats = require('compos.chats')
local files = require('compos.files')
local tree = require('compos.file_tree')
local dashboard = require('compos.dashboard')
local C = {}
C.__index = C

local function get(rows, id)
  for _, row in ipairs(rows) do
    if row.id == id then
      return row
    end
  end
end

local function index(entries, selected)
  for i, e in ipairs(entries or {}) do
    if selected and selected.id == e.id and selected.kind == e.kind then
      return i
    end
  end
end

function C.new(config)
  local s = setmetatable({
    buffers = {},
    wins = {},
    items = {},
    drafts = {},
    tabs = {},
    rows = {},
    groups = {},
    tasks = {},
    chats = {},
    files = {},
    expanded = {},
    config = config,
    online = false,
    filter = '',
    generation = 0,
    memory = state.load(),
  }, C)
  s.mappings = function(buf, pane)
    require('compos.actions').maps(s, buf, pane)
  end
  return s
end

function C:active()
  return layout.active(self) and layout.valid(self, 'board')
end

function C:current(pane)
  if not layout.valid(self, pane) then
    return
  end
  local n = api.nvim_win_get_cursor(self.wins[pane])[1]
  local found
  for _, e in ipairs(self.items[pane] or {}) do
    if e.line > n then
      break
    end
    found = e
  end
  return found
end

function C:select(item)
  local prev = self.selected
  local changed = (prev and prev.id) ~= (item and item.id) or (prev and prev.kind) ~= (item and item.kind)
  self.selected = item and { kind = item.kind, id = item.id } or nil
  self.task, self.file, self.card = nil, nil, nil
  if changed then
    self.chat = nil
    self.opened_tools = nil
    self.scroll_top = true
    self.follow = true
    self.read_serial = (self.read_serial or 0) + 1
    self.reading = nil
  end
  if item then
    if item.kind == 'task' then
      self.task = get(self.tasks, item.id)
    elseif item.kind == 'card' then
      self.card = get(self.rows, item.id)
    elseif item.kind == 'file' then
      self.file = get(self.files, item.id)
      if
        self.file
        and self.file.text == nil
        and not documents.kind(self.file)
        and not require('compos.research').raster(self.file.path)
      then
        self.file.text = files.preview(self.group, self.file)
      end
    elseif item.kind == 'chat' then
      local row = get(self.chats, item.id)
      if row then
        -- Keep single-chat metadata across list refreshes without carrying
        -- the old question or permission after it has been resolved.
        local old = self.chat or {}
        local retained = {}
        for _, key in ipairs({
          'text',
          'parts',
          'truncated',
          'read_error',
          'bytes',
          'summary',
          'turns',
          'cwd',
          'default_model',
        }) do
          retained[key] = old[key]
        end
        if row.state == 'archived' then
          retained.model, retained.effort, retained.connector = old.model, old.effort, old.connector
        end
        self.chat = vim.tbl_extend('force', retained, row)
        if changed then
          self:read_chat()
        end
      end
    end
  end
  documents.select(self)
  state.remember(self)
end

-- Do not shift the user's transcript scroll position on background polls.
function C:draw(pane)
  if pane == 'detail' and self.permission_card then
    require('compos.permission_ui').sync(self)
  end
  if not self:active() or not layout.valid(self, pane) then
    return
  end
  local preview
  if pane == 'detail' then
    documents.prepare(self)
    preview = preview_text.language(self)
    layout.detail_buffer(self, preview)
  end
  local w, b = self.wins[pane], self.buffers[pane]
  require('compos.actions').view_maps(self, b, pane)
  local anchor, offset
  if pane == 'detail' and self.chat and not self.follow then
    anchor = self:current(pane)
    offset = anchor and api.nvim_win_get_cursor(w)[1] - anchor.line
  end
  if pane == 'detail' and not self.rendering then
    layout.status(self, pane)
  end
  local entries, targets, figure
  if preview then
    preview_text.render(self, preview)
  else
    entries, targets, figure =
      view.render(b, pane, self, api.nvim_win_get_width(w), api.nvim_win_get_height(w))
  end
  if pane == 'detail' then
    if figure and files.resolve(self.group, figure.path) == figure.path then
      require('compos.media').show(w, b, figure.path, figure.top, figure.height, figure.png)
    elseif package.loaded['compos.media'] then
      require('compos.media').clear(w)
    end
  end
  entries = entries or {}
  self.items[pane] = entries
  if pane == 'board' then
    self.targets = targets or {}
  end
  local line
  if pane == 'detail' then
    if self.chat and self.follow then
      line = api.nvim_buf_line_count(b)
    elseif self.scroll_top then
      line = 1
    elseif anchor then
      local found = entries[index(entries, anchor)]
      if found then
        line = math.min(found.line + offset, found.last or found.line)
      end
    end
    self.scroll_top = false
  elseif pane == 'inbox' then
    local pick = entries[index(entries, { kind = 'inbox', id = self.inbox_pick })]
    line = pick and pick.line or 1
  else
    local pick = self.selected
    if pane == 'rail' and (not pick or pick.kind ~= 'chat') and self.group then
      pick = { id = self.group.id, kind = 'group' }
    end
    local i = index(entries, pick)
    if pane == 'rail' and api.nvim_get_current_win() == w then
      i = index(entries, self.rail_pick) or i
    end
    if i then
      line = entries[i].line
    end
  end
  if line and line ~= api.nvim_win_get_cursor(w)[1] then
    api.nvim_win_set_cursor(w, { line, 0 })
  end
end

function C:render()
  if not self:active() then
    return
  end
  state.compute(self)
  if not self.group then
    self.tab = 'Projects'
    if not vim.tbl_contains(self.tabs, 'Projects') then
      table.insert(self.tabs, 1, 'Projects')
    end
    self.rows = self.groups
  end
  local kind = dashboard.is_view(self.tab) and 'card'
    or ({ Agents = 'chat', Files = 'file', Projects = 'group' })[self.tab]
    or 'task'
  local chosen = self.selected
  if not chosen or chosen.kind ~= kind or not get(self.rows, chosen.id) then
    chosen = self.rows[1] and { kind = kind, id = self.rows[1].id } or nil
  end
  local anchor = self.compose and self.compose.anchor
  if anchor and (not chosen or anchor.kind ~= chosen.kind or anchor.id ~= chosen.id) then
    self:save_draft()
    self.compose = nil
    self.composing = false
    layout.resize(self)
    self.notice = 'Selection changed · draft kept with the original item'
  end
  self:select(chosen)
  self.rendering = true
  local ok, why = pcall(function()
    for _, pane in ipairs({ 'rail', 'board', 'detail', 'inbox' }) do
      self:draw(pane)
    end
    layout.status(self)
  end)
  self.rendering = false
  if not ok then
    error(why)
  end
end

function C:message(msg, bad)
  if bad then
    self.error = tostring(msg)
    self.notice = nil
  else
    self.error = nil
    self.notice = msg
  end
  self:render()
end

function C:read_chat()
  if not self.group or not self.chat or self.reading then
    return
  end
  local id, gid = self.chat.id, self.group.id
  local serial = (self.read_serial or 0) + 1
  self.read_serial = serial
  self.reading = true
  chats.read(gid, id, function(err, row)
    if serial ~= self.read_serial then
      return
    end
    self.reading = nil
    if not self.chat or self.chat.id ~= id or not self.group or self.group.id ~= gid then
      return
    end
    if err then
      self.chat.parts = nil
      self.chat.permission = nil
      self.chat.text = nil
      self.chat.read_error = 'Unable to read the current chat. ' .. err
    else
      self.chat = row
    end
    self:draw('detail')
  end)
end

function C:change_tab(tab, selection)
  self.restore_tab = nil
  self.restore = nil
  if not self.group and tab ~= 'Projects' then
    return
  end
  if self.composing then
    self:hide_compose()
  end
  self.filter = ''
  self.notice = nil
  self.error = nil
  if self.tab == 'People' and tab ~= 'People' then
    require('compos.meetings').stop(self.meetings)
  end
  self.tab = tab
  if tab == 'Research' then
    dashboard.reports(self)
  end
  if tab == 'Files' then
    tree.reload(self)
  end
  self:select(selection)
  self:render()
  layout.focus(self, 'board')
end

function C:switch(group, initial_tab, after)
  if self.writing or self.resolving or self.reconnect then
    return self:message('Wait for the pending action before switching groups.', true)
  end
  if self.composing then
    self:hide_compose()
  end
  state.remember(self)
  self.generation = self.generation + 1
  self.refreshing = nil
  self.resolving = false
  self.reconnect = nil
  dashboard.leave(self)
  self.group = group
  self.expanded, self.show_hidden, self.hidden_count = {}, false, 0
  self.questions = nil
  self.tasks, self.chats, self.files, self.filter = {}, {}, {}, ''
  self.error, self.notice = nil, nil
  self.opened_tools = nil
  self.chat, self.file, self.task, self.selected = nil, nil, nil, nil
  self.read_serial = (self.read_serial or 0) + 1
  self.reading = nil
  self.rail_pick = nil
  local old = group and self.memory.groups[group.id] or {}
  if type(old) ~= 'table' then
    old = {}
  end
  local home = dashboard.enter(self, initial_tab)
  self.tab = initial_tab or old.tab or home
  self.restore_tab = self.tab
  self.restore = not initial_tab and old.selected or nil
  self.busy = true
  if self:active() and not after then
    layout.focus(self, 'board')
  end
  self:render()
  if group then
    if self.meetings then
      require('compos.meetings').refresh(self)
    end
    self:refresh(true, after)
  else
    self.busy = false
    self:render()
  end
end

function C:refresh(force, after)
  if not self.group then
    return self:connect()
  end
  if self.resolving then
    return
  end
  if self.refreshing and not force then
    return
  end
  self.serial = (self.serial or 0) + 1
  local serial, gen, gid = self.serial, self.generation, self.group.id
  self.refreshing = true
  local remaining, problem, questions, inbox, native = 2
  local function receive(field)
    return function(err, val, open_questions, all_requests, desktop)
      if gen ~= self.generation or serial ~= self.serial then
        return
      end
      if err then
        problem = problem or err
      else
        self[field] = val
        if field == 'tasks' then
          questions, inbox, native = open_questions, all_requests, desktop
        end
      end
      remaining = remaining - 1
      if remaining ~= 0 then
        return
      end
      self.busy, self.refreshing = false, false
      if problem then
        self.online = false
        self.sync_error = problem
        self.error = problem
      else
        self.online = true
        if self.error == self.sync_error then
          self.error = nil
        end
        self.sync_error = nil
        if self.restore_tab then
          self.tab = self.restore_tab
          self.restore_tab = nil
        end
        if self.restore then
          local old = self.restore
          self.restore = nil
          if type(old) == 'table' then
            self:select(old)
          end
        end
        if self.tab == 'Research' then
          dashboard.reports(self)
        end
        if self.tab == 'Files' then
          if force and self.document and self.document.error then
            documents.clear(self)
          end
          tree.reload(self, force)
        end
      end
      self.questions = not problem and questions or nil
      require('compos.inbox').update(self, not problem and inbox or nil)
      if after and not problem then
        after()
      end
      self:render()
      if self.chat and (force or not self.chat.text) then
        self:read_chat()
      end
      if not problem and gen == self.generation and serial == self.serial then
        if type(inbox) == 'table' then
          require('compos.inbox').notify(self, native)
        else
          require('compos.questions').update(self, questions)
        end
      end
    end
  end
  groups.list_tasks(gid, receive('tasks'))
  chats.list(gid, receive('chats'))
end

function C:connect(target, tab, after)
  -- A manual refresh must never silently retarget an unresolved switch.
  if not target and not after and not tab then
    if self.resolving then
      return
    end
    if self.reconnect then
      target, tab, after = self.reconnect.target, self.reconnect.tab, self.reconnect.after
    end
  end
  if self.writing then
    return
  end
  self.serial = (self.serial or 0) + 1
  self.refreshing = nil
  self.connecting = (self.connecting or 0) + 1
  local seq = self.connecting
  local gen = self.generation
  self.resolving = true
  self.busy = true
  self.next_action = nil
  self.online = false
  self.error = nil
  self:render()
  groups.list(function(err, all)
    if seq ~= self.connecting or gen ~= self.generation then
      return
    end
    self.resolving = false
    self.busy = false
    if err then
      self.online = false
      self.reconnect = { target = target, tab = tab, after = after }
      return self:message(err, true)
    end
    self.reconnect = nil
    self.groups = all
    self.online = true
    local name = target or (self.group and self.group.id) or self.memory.last or self.config.default_workspace
    local match
    for _, v in ipairs(all) do
      if name and (v.id == name or v.name == name or v.dir == name) then
        match = v
        break
      end
    end
    if target and not match then
      self:switch(nil)
      return self:message('Workspace not found. Select one or press o for a folder.', true)
    end
    match = match or all[1]
    if self.group and match and self.group.id == match.id and not target then
      self.error = nil
      self.group = match
      self:refresh(true)
    else
      self:switch(match, tab)
    end
    if after then
      if self:active() then
        after()
      else
        self.next_action = after
      end
    end
  end)
end

function C:tick()
  if not self:active() or self.writing or self.resolving then
    return
  end
  if self.next_action then
    local action = self.next_action
    self.next_action = nil
    return action()
  end
  local now = vim.uv.now()
  if self.reconnect and now >= (self.next_connect or 0) then
    self.next_connect = now + 5000
    self:connect(self.reconnect.target, self.reconnect.tab, self.reconnect.after)
  elseif not self.reconnect and self.group and now >= (self.next_sync or 0) then
    self.next_sync = now + self.config.refresh_ms
    self:refresh(false)
  end
  if self.chat and self.online and self.chat.state ~= 'archived' then
    self:read_chat()
  end
end

function C:save_draft()
  local d = self.compose
  local b = self.buffers.composer
  if d and b and api.nvim_buf_is_valid(b) then
    local text = table.concat(api.nvim_buf_get_lines(b, 0, -1, false), '\n')
    self.drafts[d.key] = text ~= '' and text ~= d.generated and text or nil
  end
end

function C:hide_compose()
  self:save_draft()
  self.composing = false
  self.compose = nil
  if self:active() then
    layout.focus(self, 'board')
    layout.resize(self)
    self:render()
  end
end

function C:write(fn, done)
  if self.writing then
    return self:message('Another action is pending. Wait for its reply.', true)
  end
  if self.resolving then
    return self:message('Still resolving the target workspace.', true)
  end
  if self.reconnect or not self.online then
    return self:message('Reconnect to Compos before making changes.', true)
  end
  local gen = self.generation
  self.writing = true
  self.serial = (self.serial or 0) + 1
  self.refreshing = nil
  self:message('Waiting for Compos…')
  fn(function(err, v)
    self.writing = false
    if gen ~= self.generation then
      if err then
        vim.notify('Compos: ' .. err, vim.log.levels.WARN)
      end
      return
    end
    if err then
      return self:message(err, true)
    end
    self.notice = nil
    done(v)
  end)
end

function C:open(target, tab, after)
  layout.open(self)
  layout.resize(self)
  self.cols = vim.o.columns
  if self.group and not target then
    self:render()
  end
  self:connect(target, tab, after)
  if not self.timer then
    self.timer = vim.uv.new_timer()
    self.timer:start(
      self.config.refresh_ms,
      self.config.chat_ms,
      vim.schedule_wrap(function()
        self:tick()
      end)
    )
  end
end

function C:detach()
  documents.clear(self)
  dashboard.leave(self)
  self.reviewing_answer = nil
  self.opened_tools = nil
  self.generation = self.generation + 1
  if self.permission_card then
    require('compos.permission_ui').sync(self)
  end
  self.serial = (self.serial or 0) + 1
  self.read_serial = (self.read_serial or 0) + 1
  self.reading, self.refreshing, self.next_action = nil, nil, nil
  self.resolving = false
  self.busy = false
  self:save_draft()
  self.composing, self.compose = false, nil
  state.remember(self)
  state.save(self.memory)
  self.group = nil
  self.inbox_rows, self.inbox_pick, self.inbox_count, self.inbox_open = nil, nil, nil, nil
  self.inbox_cleared, self.inbox_stale = nil, nil
  if self.timer then
    self.timer:stop()
    self.timer:close()
    self.timer = nil
  end
end
return C
