local api = vim.api
local layout = require('compos.layout')
local state = require('compos.state')
local view = require('compos.view')
local md = require('compos.md_context')
local preview_text = require('compos.preview_text')
local documents = require('compos.documents')
local groups = require('compos.tasks')
local chats = require('compos.chats')
local files = require('compos.files')
local tree = require('compos.file_tree')
local dashboard = require('compos.dashboard')
local events = require('compos.workspace_events')
local explore = require('compos.explore')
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
    dash_hide_images = config.markdown and not config.markdown.inline_images or false,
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

local function dock_active(s)
  return s.tab == 'Overview' or s.tab == 'Graph' or s.tab == 'Explore' or s.chat_pinned == true
end

local cockpit_kinds = {
  chat = true,
  claim = true,
  entity = true,
  bridge = true,
  matrix_row = true,
  task = true,
  group = true,
  card = true,
  inbox_jump = true,
  meeting_jump = true,
  all_ops = true,
  report_jump = true,
  artifact = true,
}

local function pick_docked_chat(s)
  local list = s.chats or {}
  if #list == 0 then
    return
  end
  if s.tab == 'Explore' then
    return explore.chat(s)
  end
  if s.active_chat_id then
    local found = get(list, s.active_chat_id)
    if found then
      return found
    end
  end
  if s.tab == 'Overview' and not s.all_ops then
    local ok_d, designer = pcall(require, 'compos.designer')
    if ok_d and type(designer.find_chat) == 'function' then
      local found = designer.find_chat(list)
      if found then
        return found
      end
    end
  end
  if s.task then
    for _, c in ipairs(list) do
      if c.task_id == s.task.id or c.id == s.task.assignee then
        return c
      end
    end
  end
  local best, rank
  local order = { working = 1, running = 1, waiting = 2, blocked = 3, failed = 3, observing = 4, idle = 5 }
  for _, c in ipairs(list) do
    local st = type(c.state) == 'string' and c.state:lower() or ''
    local r = order[st] or (st == 'archived' and 8 or 6)
    if not rank or r < rank then
      best, rank = c, r
    end
  end
  return best
end

local function has_research(group, config)
  if not group then
    return false
  end
  if config and group.name == config.research_workspace then
    return true
  end
  return require('compos.research').directory(group) ~= nil
end

local function load_cockpit_sources(s, force)
  if not s.group then
    return
  end
  if has_research(s.group, s.config) then
    dashboard.reports(s)
  end
  if files.resolve(s.group) and (force or s.files_group ~= s.group.id) then
    tree.reload(s, force)
    s.files_group = s.group.id
  end
  if type(s.refresh_dashboard) == 'function' then
    s:refresh_dashboard(force)
  end
end

local function stop_dashboard(s)
  s.dash_serial = (s.dash_serial or 0) + 1
  s.dash_pending_key = nil
  if s.dash_timer then
    pcall(s.dash_timer.stop, s.dash_timer)
    pcall(s.dash_timer.close, s.dash_timer)
    s.dash_timer = nil
  end
  if s.dash_cancel then
    pcall(s.dash_cancel)
    s.dash_cancel = nil
  end
end

local function stop_hud(s)
  s.hud_serial = (s.hud_serial or 0) + 1
  s.hud_pending_key = nil
  if s.hud_timer then
    pcall(s.hud_timer.stop, s.hud_timer)
    pcall(s.hud_timer.close, s.hud_timer)
    s.hud_timer = nil
  end
  if s.hud_cancel then
    pcall(s.hud_cancel)
    s.hud_cancel = nil
  end
end

local function stop_graph(s)
  stop_hud(s)
  stop_dashboard(s)
  s.graph_serial = (s.graph_serial or 0) + 1
  s.graph_pending_key = nil
  if s.graph_timer then
    pcall(s.graph_timer.stop, s.graph_timer)
    pcall(s.graph_timer.close, s.graph_timer)
    s.graph_timer = nil
  end
  if s.graph_cancel then
    pcall(s.graph_cancel)
    s.graph_cancel = nil
  end
end

local function stop_only_graph(s)
  s.graph_serial = (s.graph_serial or 0) + 1
  s.graph_pending_key = nil
  if s.graph_timer then
    pcall(s.graph_timer.stop, s.graph_timer)
    pcall(s.graph_timer.close, s.graph_timer)
    s.graph_timer = nil
  end
  if s.graph_cancel then
    pcall(s.graph_cancel)
    s.graph_cancel = nil
  end
end

local function chat_image_allowed(s, fig)
  if not fig.chat_image or type(fig.path) ~= 'string' then
    return false
  end
  if s.group and files.resolve(s.group, fig.path) == fig.path then
    return true
  end
  if s.chat and type(s.chat.cwd) == 'string' and files.resolve({ dir = s.chat.cwd }, fig.path) == fig.path then
    return true
  end
  local home = vim.env.COMPOS_HOME or vim.fs.joinpath(uv.os_homedir() or '', '.compos')
  local attach_dir = uv.fs_realpath(vim.fs.joinpath(home, 'attachments'))
  if attach_dir and vim.startswith(fig.path, attach_dir .. '/') then
    return true
  end
  if fig.from_user and s.attached_images and s.attached_images[fig.path] then
    return true
  end
  return false
end

local function sync_media(s, pane, win, buf, figure, figures)
  local raw = type(figures) == 'table' and #figures > 0 and figures or (figure and { figure }) or {}
  local safe = {}
  for _, fig in ipairs(raw) do
    if type(fig) == 'table' then
      if
        type(fig.png) == 'string'
        or (s.group and fig.path and files.resolve(s.group, fig.path) == fig.path)
        or (s.tab == 'Explore' and fig.path and require('compos.designer').root_group(s.group, fig.path))
        or chat_image_allowed(s, fig)
      then
        safe[#safe + 1] = fig
      end
    end
  end
  if #safe > 0 then
    require('compos.media').sync(win, buf, safe)
  elseif package.loaded['compos.media'] then
    require('compos.media').clear(win)
  end
end

function C:active()
  return layout.active(self) and layout.valid(self, layout.primary_pane(self))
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

function C:apply_chat(row, changed)
  if not row then
    if self.chat or changed then
      self.chat = nil
      self.opened_tools = nil
      self.read_serial = (self.read_serial or 0) + 1
      self.reading = nil
    end
    return
  end
  if changed then
    self.chat = nil
    self.opened_tools = nil
    self.scroll_top = true
    self.follow = true
    self.read_serial = (self.read_serial or 0) + 1
    self.reading = nil
  end
  -- Keep single-chat metadata across list refreshes without carrying
  -- the old question or permission after it has been resolved.
  local old = self.chat or {}
  local retained = {}
  for _, key in ipairs({
    'text',
    'parts',
    'truncated',
    'cursor',
    'history',
    'original_id',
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
  self.active_chat_id = row.id
  if changed then
    self:read_chat()
  end
end

function C:select(item)
  local prev = self.selected
  local prev_chat_id = self.chat and self.chat.id
  local changed = (prev and prev.id) ~= (item and item.id) or (prev and prev.kind) ~= (item and item.kind)
  self.selected = item and { kind = item.kind, id = item.id } or nil
  self.task, self.file, self.card = nil, nil, nil
  if changed then
    self.scroll_top = true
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
    end
  end
  local chat_row
  if item and item.kind == 'chat' then
    chat_row = get(self.chats, item.id)
  elseif dock_active(self) then
    chat_row = pick_docked_chat(self)
  end
  local chat_changed = prev_chat_id ~= (chat_row and chat_row.id)
  self:apply_chat(chat_row, chat_changed)
  if self.chat and dock_active(self) then
    documents.clear(self)
  else
    documents.select(self)
  end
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
  local saved = md.anchor(self, pane)
  local preview
  if pane == 'detail' then
    if self.chat then
      documents.clear(self)
    else
      documents.prepare(self)
      preview = preview_text.language(self)
    end
    layout.detail_buffer(self, preview)
  end
  local w, b = self.wins[pane], self.buffers[pane]
  require('compos.actions').view_maps(self, b, pane)
  local anchor, offset, win_view, tick
  if pane == 'detail' and self.chat then
    tick = api.nvim_buf_get_changedtick(b)
    win_view = api.nvim_win_call(w, vim.fn.winsaveview)
    if not self.follow then
      anchor = self:current(pane)
      offset = anchor and win_view.lnum - anchor.line
    end
  end
  if pane == 'detail' and not self.rendering then
    layout.status(self, pane)
  end
  local entries, targets, figure, figures, md_rows
  if preview then
    preview_text.render(self, preview)
  else
    entries, targets, figure, figures, md_rows =
      view.render(b, pane, self, api.nvim_win_get_width(w), api.nvim_win_get_height(w))
  end
  if pane == 'detail' or pane == 'board' then
    sync_media(self, pane, w, b, figure, figures)
  end
  entries = entries or {}
  self.items[pane] = entries
  if pane == 'board' then
    self.targets = targets or {}
  end
  local painted = tick ~= nil and api.nvim_buf_get_changedtick(b) ~= tick
  local prev_drawing = self.drawing
  self.drawing = true
  local ok, why = pcall(function()
    local line
    if pane == 'detail' and self.chat then
      local max_line = math.max(1, api.nvim_buf_line_count(b))
      if self.follow then
        local bot = vim.fn.line('w$', w)
        if painted or win_view.lnum ~= max_line or (bot > 0 and bot < max_line) then
          api.nvim_win_set_cursor(w, { max_line, 0 })
          local after = api.nvim_win_call(w, vim.fn.winsaveview)
          self.detail_scroll_mark = { topline = after.topline, lnum = after.lnum }
        end
      elseif self.scroll_top then
        api.nvim_win_set_cursor(w, { 1, 0 })
        local after = api.nvim_win_call(w, vim.fn.winsaveview)
        self.detail_scroll_mark = { topline = after.topline, lnum = after.lnum }
      elseif painted then
        local target = math.min(win_view.lnum, max_line)
        if anchor then
          local found = entries[index(entries, anchor)]
          if found then
            local upper = found.last or max_line
            target = math.max(1, math.min(found.line + offset, upper, max_line))
          end
        end
        local next_view = vim.deepcopy(win_view)
        next_view.lnum = target
        next_view.topline = math.max(1, math.min(max_line, win_view.topline + (target - win_view.lnum)))
        local cur_view = api.nvim_win_call(w, vim.fn.winsaveview)
        if cur_view.lnum ~= next_view.lnum or cur_view.topline ~= next_view.topline then
          api.nvim_win_call(w, function()
            vim.fn.winrestview(next_view)
          end)
          local after = api.nvim_win_call(w, vim.fn.winsaveview)
          self.detail_scroll_mark = { topline = after.topline, lnum = after.lnum }
        end
      end
      self.scroll_top = false
    elseif pane == 'detail' then
      if self.scroll_top then
        line = 1
      end
      self.scroll_top = false
    elseif pane == 'inbox' then
      local pick = entries[index(entries, { kind = 'inbox', id = self.inbox_pick })]
      line = pick and pick.line or 1
    elseif explore.surface(self, pane) then
      if explore.listing(self, pane) then
        local pos = index(entries, self.selected)
        line = pos and entries[pos].line or 1
      elseif self.explore and self.explore.reset then
        line = 1
        self.explore.reset = nil
      end
    elseif pane == 'board' and require('compos.overview').is_markdown_mode(self) then
      -- Preserve smooth manual scroll position on interactive Markdown dashboards.
      local max_line = math.max(1, api.nvim_buf_line_count(b))
      local cur = api.nvim_win_get_cursor(w)[1]
      if cur > max_line then
        line = max_line
      end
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
  end)
  self.drawing = prev_drawing
  if not ok then
    error(why)
  end
  if pane == 'detail' or pane == 'board' then
    md.attach(self, pane, md_rows, saved)
    if not self.rendering then
      layout.status(self, pane)
    end
  end
end

function C:refresh_dashboard(force)
  local designer = require('compos.designer')
  local cache = require('compos.cache')
  if not self.group then
    stop_dashboard(self)
    self.dash_info, self.dash_html, self.dash_md, self.dash_png, self.dash_error = nil, nil, nil, nil, nil
    self.dash_staleness = nil
    return false
  end
  local info = designer.inspect(self.group)
  local old = self.dash_info
  local same_html = old and info and old.html_path == info.html_path and vim.deep_equal(old.stamp, info.stamp)
  local same_md = old and info and old.md_path == info.md_path and vim.deep_equal(old.md_stamp, info.md_stamp)
  local changed = force == true or (info == nil) ~= (old == nil) or not same_html or not same_md
  if changed then
    if not info then
      stop_dashboard(self)
      self.dash_info, self.dash_html, self.dash_md, self.dash_png, self.dash_error = nil, nil, nil, nil, nil
      self.dash_page, self.dash_pages = nil, nil
    else
      local path_changed = not old or old.html_path ~= info.html_path or old.md_path ~= info.md_path
      if path_changed then
        self.dash_page = 1
        self.dash_pages = nil
        self.dash_png = nil
        self.dash_text_mode = nil
        self.md_table = nil
        self.dash_collapsed = {}
        self.dash_expanded_images = {}
      end
      self.dash_info = info
      self.dash_error = nil
      if info.html_path then
        local html, err = designer.read_file(self.group, info.html_path, designer.max_raw_html_bytes)
        if html then
          self.dash_html = html
        else
          self.dash_html = nil
          self.dash_error = err or 'Could not read Dashboard/dashboard.html'
        end
      else
        self.dash_html = nil
      end
      if info.md_path then
        local md = designer.read_file(self.group, info.md_path, designer.max_md_bytes)
        self.dash_md = md
      else
        self.dash_md = nil
      end
      if (self.dash_html and self.dash_html ~= '') or (self.dash_md and self.dash_md ~= '') then
        designer.sync_cache(self, info, self.dash_html, self.dash_md)
      end
      self.dash_pending_key = nil
    end
  end
  local has_dash = self.dash_info ~= nil
    and (self.dash_info.md_path ~= nil or self.dash_info.html_path ~= nil)
  local st = cache.staleness(self, has_dash)
  if not vim.deep_equal(st, self.dash_staleness) then
    self.dash_staleness = st
    changed = true
  end
  return changed
end

function C:sync_dashboard()
  if
    not self:active()
    or not layout.valid(self, 'board')
    or self.tab ~= 'Overview'
    or self.all_ops
    or not self.dash_info
    or not self.dash_info.html_path
    or require('compos.overview').is_markdown_mode(self)
    or type(self.dash_html) ~= 'string'
  then
    stop_dashboard(self)
    return
  end
  local designer = require('compos.designer')
  local win = self.wins.board
  local cols = math.max(24, api.nvim_win_get_width(win))
  local win_h = math.max(12, api.nvim_win_get_height(win))
  local rows = require('compos.overview').dashboard_height(win_h)
  local logical_w = designer.design_width
  local logical_h = math.min(1200, math.max(420, math.floor(logical_w * (rows * 20) / (cols * 10))))
  local page = math.max(1, math.floor(tonumber(self.dash_page) or 1))
  local key = table.concat({
    self.group and self.group.id or '',
    vim.fn.sha256(self.dash_html):sub(1, 16),
    logical_w,
    logical_h,
    page,
  }, '|')
  if self.dash_png and self.dash_png.key == key then
    return
  end
  if self.dash_pending_key == key then
    return
  end
  stop_dashboard(self)
  self.dash_serial = (self.dash_serial or 0) + 1
  local serial, gen, group, html = self.dash_serial, self.generation, self.group, self.dash_html
  self.dash_pending_key = key
  local timer = vim.uv.new_timer()
  self.dash_timer = timer
  timer:start(
    30,
    0,
    vim.schedule_wrap(function()
      if self.dash_timer == timer then
        pcall(timer.stop, timer)
        pcall(timer.close, timer)
        self.dash_timer = nil
      end
      if serial ~= self.dash_serial or gen ~= self.generation or not self:active() then
        return
      end
      if self.tab ~= 'Overview' or self.all_ops or require('compos.overview').is_markdown_mode(self) then
        return
      end
      self.dash_cancel = designer.render_png(group, html, logical_w, logical_h, page, function(err, res)
        if serial ~= self.dash_serial or gen ~= self.generation then
          return
        end
        self.dash_cancel = nil
        self.dash_pending_key = nil
        if err then
          self.dash_error = err
          self.dash_png = nil
        else
          self.dash_error = nil
          self.dash_page = res.page
          self.dash_pages = res.pages
          self.dash_png = {
            key = key,
            png = res.png,
            page = res.page,
            pages = res.pages,
            cached = res.cached,
          }
        end
        if self:active() and self.tab == 'Overview' and not self.all_ops then
          self:draw('board')
        end
      end)
    end)
  )
end

function C:sync_hud(intel, win)
  if type(intel.render_overview_png) ~= 'function' then
    return
  end
  local cols = math.max(24, api.nvim_win_get_width(win))
  local win_h = math.max(12, api.nvim_win_get_height(win))
  local pad = cols >= 30 and 4 or cols >= 8 and 2 or 0
  local rows = require('compos.overview').hud_height(win_h)
  local logical_w = math.min(1024, math.max(640, (cols - pad) * 10))
  local logical_h = math.min(768, math.max(380, rows * 20))
  local is_all_ops = self.all_ops == true
  local html_fn = is_all_ops and intel.all_ops_hud_html or intel.overview_hud_html
  local digest = ''
  if type(html_fn) == 'function' then
    local ok_h, html = pcall(html_fn, self, self.intel, logical_w, logical_h)
    digest = ok_h and type(html) == 'string' and vim.fn.sha256(html):sub(1, 16) or ''
  end
  local key = table.concat({
    is_all_ops and 'all' or (self.group and self.group.id or ''),
    logical_w,
    logical_h,
    digest,
  }, '|')
  if self.hud_png and self.hud_png.key == key then
    return
  end
  if self.hud_pending_key == key then
    return
  end
  stop_hud(self)
  self.hud_serial = (self.hud_serial or 0) + 1
  local serial, gen, index = self.hud_serial, self.generation, self.intel
  local snap = self
  self.hud_pending_key = key
  local timer = vim.uv.new_timer()
  self.hud_timer = timer
  timer:start(
    60,
    0,
    vim.schedule_wrap(function()
      if self.hud_timer == timer then
        pcall(timer.stop, timer)
        pcall(timer.close, timer)
        self.hud_timer = nil
      end
      if serial ~= self.hud_serial or gen ~= self.generation or not self:active() then
        return
      end
      if self.tab ~= 'Overview' then
        return
      end
      self.hud_cancel = intel.render_overview_png(snap, index, logical_w, logical_h, function(err, png)
        if serial ~= self.hud_serial or gen ~= self.generation then
          return
        end
        self.hud_cancel = nil
        self.hud_pending_key = nil
        self.hud_png = {
          key = key,
          all_ops = is_all_ops,
          png = (not err) and png or nil,
          error = err,
        }
        if self:active() and self.tab == 'Overview' then
          self:draw('board')
        end
      end)
    end)
  )
end

function C:sync_graph()
  local want = self:active()
    and layout.valid(self, 'board')
    and (self.tab == 'Graph' or self.tab == 'Overview')
  if not want or not self.intel then
    stop_graph(self)
    return
  end
  local ok_intel, intel = pcall(require, 'compos.intel')
  if not ok_intel then
    return
  end
  local win = self.wins.board
  if self.tab == 'Overview' then
    stop_only_graph(self)
    if self.all_ops then
      stop_dashboard(self)
      if type(intel.render_overview_png) == 'function' then
        self:sync_hud(intel, win)
      end
      return
    end
    stop_hud(self)
    self:sync_dashboard()
    return
  else
    stop_hud(self)
    stop_dashboard(self)
  end
  if type(intel.render_graph_png) ~= 'function' then
    return
  end
  local cols = math.max(24, api.nvim_win_get_width(win))
  local win_h = math.max(12, api.nvim_win_get_height(win))
  local pad = cols >= 30 and 4 or cols >= 8 and 2 or 0
  local rows = math.max(12, math.min(34, math.floor(win_h * 0.65)))
  local width = math.min(1024, math.max(640, (cols - pad) * 10))
  local height = math.min(768, math.max(380, rows * 20))
  local focus = self.graph_focus
  if not (focus and self.intel.by_id and self.intel.by_id[focus]) then
    local sel = self.selected
    if
      sel
      and sel.id
      and self.intel.by_id
      and self.intel.by_id[sel.id]
      and (sel.kind == 'entity' or sel.kind == 'claim' or sel.kind == 'bridge')
    then
      focus = sel.id
    elseif type(intel.default_focus) == 'function' then
      focus = intel.default_focus(self.intel)
    end
  end
  local ok_html, html = pcall(intel.graph_html, self.intel, focus, width, height)
  local digest = ok_html and type(html) == 'string' and vim.fn.sha256(html):sub(1, 16) or ''
  local key = table.concat({ self.group and self.group.id or '', focus or '', width, height, digest }, '|')
  if self.graph_png and self.graph_png.key == key then
    return
  end
  if self.graph_pending_key == key then
    return
  end
  stop_only_graph(self)
  self.graph_serial = (self.graph_serial or 0) + 1
  local serial, gen, index = self.graph_serial, self.generation, self.intel
  self.graph_pending_key = key
  local timer = vim.uv.new_timer()
  self.graph_timer = timer
  timer:start(
    80,
    0,
    vim.schedule_wrap(function()
      if self.graph_timer == timer then
        pcall(timer.stop, timer)
        pcall(timer.close, timer)
        self.graph_timer = nil
      end
      if serial ~= self.graph_serial or gen ~= self.generation or not self:active() then
        return
      end
      if self.tab ~= 'Graph' and self.tab ~= 'Overview' then
        return
      end
      self.graph_cancel = intel.render_graph_png(index, focus, width, height, function(err, png)
        if serial ~= self.graph_serial or gen ~= self.generation then
          return
        end
        self.graph_cancel = nil
        self.graph_pending_key = nil
        self.graph_png = {
          key = key,
          focus = focus,
          png = (not err) and png or nil,
          error = err,
        }
        if self:active() and (self.tab == 'Graph' or self.tab == 'Overview') then
          self:draw('board')
        end
      end)
    end)
  )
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
  if self.tab == 'Overview' or self.tab == 'Graph' then
    local ok_intel, intel = pcall(require, 'compos.intel')
    if ok_intel and type(intel.build) == 'function' then
      local ok_build, built = pcall(intel.build, self)
      self.intel = ok_build and built or nil
    end
  end
  local chosen = self.selected
  if self.tab == 'Explore' then
    local item = explore.item(self)
    chosen = item and { kind = 'explore_item', id = item.id } or nil
  elseif self.tab == 'Overview' or self.tab == 'Graph' then
    if chosen and not cockpit_kinds[chosen.kind] then
      chosen = nil
    end
  else
    local kind = dashboard.is_view(self.tab) and 'card'
      or ({ Agents = 'chat', Files = 'file', Projects = 'group' })[self.tab]
      or 'task'
    if not chosen or chosen.kind ~= kind or not get(self.rows, chosen.id) then
      chosen = self.rows[1] and { kind = kind, id = self.rows[1].id } or nil
    end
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
  self:sync_graph()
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
  if not self.group or not self.chat or self.reading or self.chat.history or self.chat.reopened then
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
      self.chat.cursor, self.chat.truncated, self.chat.original_id = nil, nil, nil
      self.chat.parts = nil
      self.chat.permission = nil
      self.chat.live_question = nil
      self.chat.text = nil
      self.chat.read_error = 'Unable to read the current chat. ' .. err
    else
      self.chat = row
    end
    self:draw('detail')
    if not err and self:active() and self.tab == 'Overview' and not self.all_ops then
      if self:refresh_dashboard(false) then
        self:draw('board')
        self:sync_dashboard()
      end
    end
  end)
end

function C:change_tab(tab, selection, keep_focus)
  self.md_return, self.workspace_anchor = nil, nil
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
  if tab ~= 'Overview' then
    self.all_ops = nil
  end
  if self.tab == 'Graph' or self.tab == 'Overview' then
    if tab ~= 'Graph' and tab ~= 'Overview' then
      stop_graph(self)
    end
  end
  local was_explore = self.tab == 'Explore'
  self.tab = tab
  if tab == 'Explore' then
    explore.refresh(self)
    if self.explore then
      self.explore.listing = false
      self.explore.reset = true
    end
  end
  if was_explore ~= (tab == 'Explore') then
    layout.resize(self)
  end
  if tab == 'Research' then
    dashboard.reports(self)
  elseif tab == 'Overview' or tab == 'Graph' then
    load_cockpit_sources(self, false)
  end
  if tab == 'Files' then
    tree.reload(self)
  end
  self:select(selection)
  self:render()
  if keep_focus then
    return
  end
  if self.tab == 'Explore' and not self.zoom and layout.focus(self, 'rail') then
    return
  end
  if self.zoom and self.zoom ~= 'pair' then
    layout.focus(self, layout.primary_pane(self))
  else
    layout.focus(self, 'board')
  end
end

function C:switch(group, initial_tab, after)
  if self.writing or self.resolving or self.reconnect then
    return self:message('Wait for the pending action before switching groups.', true)
  end
  if self.composing then
    self:hide_compose()
  end
  events.stop(self)
  local old = state.switch(self, group, initial_tab)
  self.generation = self.generation + 1
  self.refreshing = nil
  self.resolving = false
  self.reconnect = nil
  stop_graph(self)
  dashboard.leave(self)
  self.md_return, self.md_table, self.workspace_anchor = nil, nil, old.anchor
  self.explore = nil
  self.group = group
  self.expanded, self.show_hidden, self.hidden_count = old.expanded or {}, old.show_hidden or false, 0
  self.active_chat_id, self.chat_pinned = old.active_chat_id, old.chat_pinned
  self.questions = nil
  self.tasks, self.chats, self.files, self.filter = {}, {}, {}, old.filter or ''
  self.archive_page, self.archive_next = nil, nil
  self.error, self.notice = nil, nil
  self.opened_tools = nil
  self.chat, self.file, self.task, self.selected = nil, nil, nil, nil
  self.read_serial = (self.read_serial or 0) + 1
  self.reading = nil
  self.rail_pick = nil
  local home = dashboard.enter(self, initial_tab)
  local use_overview = self.config.cockpit_default == true or (self.bare_open and group ~= nil)
  self.bare_open = nil
  local has_collection = group and explore.present(group)
  self.tab = initial_tab or old.tab or (has_collection and 'Explore') or (use_overview and 'Overview') or home
  if group and (self.tab == 'Explore' or has_collection) then
    self.explore = {
      index = 1,
      photo = 1,
      reset = true,
      listing = old.listing,
      restore_photo = old.photo,
      restore = old.selected and old.selected.id,
    }
    explore.refresh(self)
  end
  -- If an asynchronous connection finishes in another editor tab, apply
  -- the destination layout only when this dashboard is visible again.
  self.workspace_layout = {
    zoom = old.zoom,
    show_detail = old.show_detail,
    pane = not after and (old.pane or (self.tab == 'Explore' and not old.zoom and 'rail') or 'board'),
  }
  layout.resize(self)
  if self.tab == 'Overview' or self.tab == 'Graph' then
    load_cockpit_sources(self, true)
  end
  self.restore_tab = self.tab
  self.restore = old.selected
  self.busy = true
  self:render()
  if group then
    if self.meetings then
      require('compos.meetings').refresh(self)
    end
    events.start(self, after)
  else
    self.busy = false
    self:render()
  end
end

-- Local files may change without any Compos event. Keep their normal
-- discovery cadence, including the immediate check on entering the tab.
local function refresh_local(s, force)
  local discovering = not s.explore
  if s.tab == 'Explore' or discovering then
    explore.refresh(s)
  end
  if s.tab == 'Explore' then
    return true
  elseif s.tab == 'Research' then
    dashboard.reports(s)
  elseif s.tab == 'Overview' or s.tab == 'Graph' then
    load_cockpit_sources(s, force)
  elseif s.tab == 'Files' then
    if force and s.document and s.document.error then
      documents.clear(s)
    end
    tree.reload(s, force)
  else
    return discovering and s.explore ~= nil
  end
  return true
end

function C:refresh(force, after, archive_page)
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
  local remaining, problem, questions, inbox, native, rows, cursor = 2
  local function receive(field)
    return function(err, val, extra, all_requests, desktop)
      if gen ~= self.generation or serial ~= self.serial then
        return
      end
      if err then
        problem = problem or err
      else
        if field == 'chats' then
          rows, cursor = val, extra
        else
          self.tasks = val
          questions, inbox, native = extra, all_requests, desktop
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
        -- Keep a selected preview while a desktop reopen removes it from
        -- the closed logs. Following the live owner is an explicit action.
        local c = self.chat
        if not archive_page and c and c.original_id and get(rows, c.original_id) and not get(rows, c.id) then
          rows[#rows + 1] = { id = c.id, group = gid, title = c.title, state = 'archived', reopened = true }
        end
        self.chats, self.archive_next = rows, cursor
        self.archive_page = archive_page or self.archive_page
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
        refresh_local(self, force)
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
  local page = archive_page or self.archive_page
  chats.list(gid, receive('chats'), page and page.after)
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
  events.stop(self)
  self.bare_open = (target == nil and tab == nil)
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
    local function ready()
      if after then
        if self:active() then
          after()
        else
          self.next_action = after
        end
      end
    end
    -- Named destinations can depend on the target group's actual chat
    -- list. An unscoped request such as registering the first folder must
    -- still be usable without a task list or even an existing group.
    if (target or tab) and match and after then
      return self:switch(match, tab, ready)
    end
    if self.group and match and self.group.id == match.id and not target then
      self.error = nil
      self.group = match
      events.start(self)
    else
      self:switch(match, tab)
    end
    ready()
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
  elseif not self.reconnect and events.tick(self) then
    if not self.refreshing and not self.busy and now >= (self.next_sync or 0) then
      self.next_sync = now + self.config.refresh_ms
      if refresh_local(self, false) then
        self:render()
      end
    end
    return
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
  local context = self.compose and (self.compose.markdown or self.compose.explore)
  local origin = context and context.pane
  self:save_draft()
  self.composing = false
  self.compose = nil
  if self:active() then
    layout.focus(self, layout.primary_pane(self))
    layout.resize(self)
    self:render()
    if origin then
      layout.focus(self, origin)
    end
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
  events.stop(self)
  if self.md_doc then
    require('compos.md_display').clear(self.md_doc)
  end
  self.md_doc, self.md_table, self.md_return = nil, nil, nil
  stop_graph(self)
  self.graph_pending_key = nil
  documents.clear(self)
  dashboard.leave(self)
  self.reviewing_answer = nil
  self.live_review = nil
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
  self.workspace_views, self.workspace_bar, self.workspace_layout, self.workspace_anchor = nil, nil, nil, nil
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
