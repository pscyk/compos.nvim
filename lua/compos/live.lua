-- A native tab attached to one private Compos frame. The daemon supplies
-- buffer data and app policy. Neovim owns windows, editing and navigation.
local api, uv = vim.api, vim.uv
local rpc = require('compos.rpc')
local bridge = require('compos.app_rpc')
local panes = require('compos.app_panes')
local layout = require('compos.app_layout')
local actions = require('compos.app_actions')
local media = require('compos.app_media')
local edit = require('compos.app_edit')
local M, Session = {}, {}
Session.__index = Session
local current, stop

local function warn(msg)
  vim.notify(tostring(msg), vim.log.levels.WARN, { title = 'Compos' })
end

function Session:visible()
  return current == self and self.page == api.nvim_get_current_tabpage()
end

function Session:message(msg)
  if self:visible() then
    warn(msg)
  end
end

local function allowed_mode()
  local mode = api.nvim_get_mode()
  return not mode.blocking and mode.mode == 'n'
end

function Session:draw(snapshot, why)
  if not self:visible() then
    self.deferred = { snapshot, why }
    return
  end
  if not self.snapshot then
    local first = layout.anchor(self)
    if not first or api.nvim_win_get_buf(first) ~= self.blank then
      return stop(self)
    end
  end
  self.applying = true
  local ok, err = pcall(panes.apply, self, snapshot, why)
  self.applying = false
  if not ok then
    self.error = tostring(err)
    self:message(self.error)
    return
  end
  if type(snapshot.prompt) == 'table' and why ~= 'read' and why ~= 'resize' and why ~= 'move' then
    vim.schedule(function()
      if self:visible() and self.snapshot == snapshot then
        actions.prompt(self)
      end
    end)
  end
end

local function release(s)
  if s.id and not s.released then
    s.released = true
    bridge.request(s, 'close', nil, { delay = s.settling }, function()
      s.closed = true
    end)
  end
end

local function stop_timers(s)
  for _, name in ipairs({ 'timer', 'heartbeat' }) do
    local timer = s[name]
    if timer then
      timer:stop()
      timer:close()
      s[name] = nil
    end
  end
end

stop = function(s)
  if current ~= s then
    return
  end
  current = nil
  s.motion_id = s.motion_id + 1
  stop_timers(s)
  if s.events then
    api.nvim_del_augroup_by_id(s.events)
  end
  for w in pairs(s.owned) do
    actions.highlight(s.panes[w], false)
    media.clear(w)
  end
  -- Even during startup the create reply carries the ID needed for cleanup.
  release(s)
  for _, rec in pairs(s.buffers) do
    if
      api.nvim_buf_is_valid(rec.buf)
      and not vim.bo[rec.buf].modified
      and #vim.fn.win_findbuf(rec.buf) == 0
    then
      pcall(api.nvim_buf_delete, rec.buf, { force = false })
    end
  end
end

function M.close(recover)
  local s = current
  if not s then
    return
  end
  if s.writing then
    return warn('Wait for the write receipt before closing the app')
  end
  if panes.dirty(s) then
    if not recover then
      return warn('App edits are pending. Write them or use :ComposLiveClose! to keep an unlinked copy.')
    end
    for _, rec in pairs(s.buffers) do
      if api.nvim_buf_is_loaded(rec.buf) and vim.bo[rec.buf].modified then
        edit.detach(rec.buf)
        for _, win in ipairs(vim.fn.win_findbuf(rec.buf)) do
          if s.owned[win] then
            s.owned[win] = nil
            panes.clear_bars(win)
          end
        end
      end
    end
    vim.notify('Kept app edits in unnamed buffers. Use :ls and :write {path} to save them.')
  end
  local managed = {}
  for win in pairs(s.owned) do
    local p = s.panes[win]
    if layout.valid(s, win) and api.nvim_win_get_buf(win) == (p and p.buf or s.blank) then
      managed[#managed + 1] = win
    end
  end
  s.applying = true
  for _, win in ipairs(managed) do
    if api.nvim_win_is_valid(win) then
      if #api.nvim_list_tabpages() == 1 and #api.nvim_tabpage_list_wins(s.page) == 1 then
        api.nvim_win_set_buf(win, api.nvim_create_buf(true, false))
        panes.clear_bars(win)
      else
        pcall(api.nvim_win_close, win, false)
      end
    end
  end
  stop(s)
end

local function header_error(s, msg)
  local prior = s.error
  s.error = tostring(msg)
  if
    s.error:find('frame expired', 1, true)
    or s.error:find('app client expired', 1, true)
    or s.error:find('unbound variable: nvim-app-call-v1', 1, true)
  then
    s.expired = true
    s.queued = nil
    stop_timers(s)
    s.error = 'The Compos frame expired. Reopen with :ComposApp or keep local edits with :ComposLiveClose!'
  end
  if s:visible() then
    if s.error ~= prior then
      s:message(s.error)
    end
    for _, p in pairs(s.panes) do
      panes.header(s, p)
    end
  end
end

local function drain(s)
  local queued = s.queued
  s.queued = nil
  if queued then
    vim.schedule(function()
      if s:visible() and queued.win == api.nvim_get_current_win() then
        queued.fn()
      end
    end)
  end
end

function Session:request(kind, row, args, why, after)
  if self.expired or self.busy or self.writing or current ~= self then
    return
  end
  local origin = api.nvim_get_current_win()
  local generation = self.generation
  self.busy = kind
  bridge.request(self, kind, row, args, function(err, data)
    self.busy = nil
    if current ~= self then
      return release(self)
    end
    if err then
      self.queued = nil
      if kind == 'open' then
        M.close()
        return warn(err)
      end
      return header_error(self, err)
    end
    self.error = nil
    if self.generation == generation and not self.writing then
      if after then
        after(data)
      end
      if why == 'read' and (not allowed_mode() or self.answering) then
        -- Do not disturb operators, selections or an active prompt.
      else
        if origin ~= api.nvim_get_current_win() and self:visible() then
          why = 'read'
        end
        self:draw(data, why)
      end
    end
    -- Some list modes schedule their detail page after a configurable
    -- delay. Finish that preview before sending a command into another app.
    -- Neovim cursor motion remains local throughout.
    if type(data.delay) == 'number' and data.delay > 0 and kind ~= 'read' and not data.prompt then
      self.settling = math.floor(math.min(data.delay, 2500) + 60)
      vim.defer_fn(function()
        self.settling = nil
        if current ~= self then
          return release(self)
        end
        if self:visible() and not self.writing and not self.busy then
          self:request('read', nil, nil, 'read')
        else
          drain(self)
        end
      end, self.settling)
    else
      drain(self)
    end
  end)
end

function Session:refresh(force)
  if not self:visible() or not self.id or self.answering or self.applying or self.writing then
    return
  end
  if self.busy or self.settling then
    if force and not self.queued then
      self.queued = {
        win = api.nvim_get_current_win(),
        fn = function()
          self:refresh(true)
        end,
      }
    end
    return
  end
  if not force and (not allowed_mode() or self.moving) then
    return
  end
  self:request('read', nil, nil, force and 'refresh' or 'read')
end

function Session:invoke(p, kind, args)
  if not self:visible() or not self.id or self.applying or self.writing then
    return
  end
  if p and (panes.here(self) ~= p or vim.bo[p.buf].modified) then
    return self:message('Write the current app buffer before running an action')
  end
  if kind ~= 'move' and panes.dirty(self) then
    return self:message('An app buffer has unsaved edits. Write it before switching or acting.')
  end
  local row = p and panes.target(p)
  if self.busy or self.settling then
    if self.busy and self.busy ~= 'read' and self.busy ~= 'move' then
      if kind ~= 'move' then
        self:message('A Compos command is still running')
      end
      return
    end
    if self.queued and self.queued.kind ~= 'move' then
      return
    end
    self.queued = {
      win = api.nvim_get_current_win(),
      kind = kind,
      fn = function()
        if p then
          if panes.here(self) ~= p then
            return
          end
          local now = panes.target(p)
          if not bridge.same(row, now, kind == 'move') then
            if kind ~= 'move' then
              self:message('App selection changed. Choose the action again.')
            end
            return
          end
        end
        self:invoke(p, kind, args)
      end,
    }
    return
  end
  self.motion_id = self.motion_id + 1
  self.moving = false
  self:request(kind, row, args, kind)
end

function Session:motion()
  if not self:visible() or self.applying or self.answering or not allowed_mode() then
    return
  end
  local p = panes.here(self)
  actions.highlight(p, true)
  if not p or not p.view or type(p.row.list) ~= 'table' then
    return
  end
  self.motion_id = self.motion_id + 1
  self.moving = false
  local row = panes.target(p)
  if not row.index or row.index == p.row.index then
    return
  end
  self.moving = true
  local seq = self.motion_id
  vim.defer_fn(function()
    if self.motion_id ~= seq then
      return
    end
    self.moving = false
    if not self:visible() or panes.here(self) ~= p or not allowed_mode() then
      return
    end
    local now = panes.target(p)
    if bridge.same(row, now, true) then
      self:invoke(p, 'move', {})
    end
  end, self.opts.preview_ms)
end

function Session:write(rec, body, done)
  if self.expired or current ~= self or not self.id or self.writing then
    return done('App is not ready for writing')
  end
  if self.busy and self.busy ~= 'read' then
    return done('A Compos command is still running')
  end
  if rec.conflict then
    return done('Compos changed. See :ComposAppDiff or :ComposAppReload!')
  end
  local base = rec.base
  if #body > 680 * 1024 then
    return done('Edit exceeds the Compos write limit')
  end
  self.writing = true
  self.generation = self.generation + 1
  self.queued = nil
  local sent = true
  local function finish(err, reply)
    if not sent then
      return
    end
    sent, self.writing = false, false
    if not err and reply.text ~= body then
      err = 'Compos returned a different revision. Recheck before retrying'
    end
    if not err then
      local update = { version = reply.version, text = reply.text }
      rec.base = vim.tbl_extend('force', base, update)
      -- Two splits may show the same buffer at different window points.
      for _, p in pairs(self.panes) do
        if p.rec == rec then
          p.row = vim.tbl_extend('force', p.row, update)
        end
      end
    end
    done(err)
    vim.schedule(function()
      self:refresh(false)
    end)
  end
  local ok, cancel = pcall(bridge.request, self, 'write', base, bridge.delta(base.text, body), finish)
  if not ok then
    return finish(tostring(cancel))
  end
  return function()
    if not sent then
      return
    end
    sent, self.writing = false, false
    if type(cancel) == 'function' then
      cancel()
    end
  end
end

local function hook(s)
  s.events = api.nvim_create_augroup('ComposAppWindows', { clear = true })
  local function on(name, fn)
    api.nvim_create_autocmd(name, { group = s.events, callback = fn })
  end
  on('CursorMoved', function()
    s:motion()
  end)
  on({ 'WinLeave', 'BufLeave' }, function()
    actions.highlight(panes.here(s), false)
  end)
  on({ 'WinEnter', 'BufEnter' }, function()
    if s:visible() and not s.applying then
      local win = api.nvim_get_current_win()
      if s.panes[win] and s.panes[win].buf ~= api.nvim_get_current_buf() then
        panes.clear_bars(win)
      end
      actions.highlight(panes.here(s), true)
      for _, p in pairs(s.panes) do
        panes.header(s, p)
      end
    end
  end)
  on('WinClosed', function(ev)
    if s.applying then
      return
    end
    local win = tonumber(ev.match)
    if not s.owned[win] then
      return
    end
    layout.hide(s, win)
    actions.highlight(s.panes[win], false)
    media.clear(win)
    s.panes[win] = nil
    vim.schedule(function()
      if current == s and not layout.anchor(s) and not panes.dirty(s) then
        stop(s)
      end
    end)
  end)
  on('TabLeave', function()
    if s:visible() then
      s.motion_id = s.motion_id + 1
      s.queued, s.moving = nil, false
      for w in pairs(s.owned) do
        media.clear(w)
      end
    end
  end)
  on('TabEnter', function()
    if s:visible() then
      vim.schedule(function()
        if not s:visible() then
          return
        end
        if s.deferred then
          local data = s.deferred
          s.deferred = nil
          s:draw(data[1], data[2])
        elseif s.snapshot then
          s:draw(s.snapshot, 'resize')
        end
        s:refresh(false)
      end)
    end
  end)
  on({ 'VimResized', 'WinResized' }, function()
    if s:visible() and s.snapshot and not s.applying and not s.resizing then
      s.resizing = true
      vim.defer_fn(function()
        s.resizing = false
        if s:visible() and s.snapshot and allowed_mode() then
          s:draw(s.snapshot, 'resize')
        end
      end, 75)
    end
  end)
  on('VimLeavePre', function()
    stop(s)
    vim.wait(250, function()
      return s.closed
    end, 10)
  end)
end

local function tab(s)
  vim.cmd('tabnew')
  s.page = api.nvim_get_current_tabpage()
  s.blank = api.nvim_get_current_buf()
  vim.bo[s.blank].bufhidden = 'wipe'
  vim.bo[s.blank].buftype = 'nofile'
  vim.bo[s.blank].buflisted = false
  api.nvim_buf_set_lines(s.blank, 0, -1, false, { 'Opening Compos…' })
  vim.bo[s.blank].modified = false
  vim.bo[s.blank].modifiable = false
  s.owned = { [api.nvim_get_current_win()] = true }
  s.windows, s.panes, s.hidden, s.shape = {}, {}, {}, nil
end

function M.open(config, name, demo)
  if name == '' then
    name = nil
  end
  if name and (#name > 256 or name:find('[%c%s]')) then
    return warn('Use one exact Compos command name')
  end
  local s = current
  if s and s.expired then
    if panes.dirty(s) then
      return warn(s.error)
    end
    M.close()
    s = nil
  end
  if s and not layout.anchor(s) then
    if panes.dirty(s) then
      tab(s)
      if s.snapshot then
        s:draw(s.snapshot, 'refresh')
      end
      return s:message('Unsaved app edits restored')
    end
    stop(s)
    s = nil
  end
  if s then
    if s.socket ~= rpc.socket() then
      return warn('Close this app before switching daemons')
    end
    api.nvim_set_current_tabpage(s.page)
    if not name then
      if s.snapshot and next(s.hidden) then
        s:refresh(true)
      end
      return
    end
    local p = panes.here(s)
    if not p then
      api.nvim_set_current_win(layout.anchor(s))
      p = panes.here(s)
    end
    if not p then
      return warn('Wait for Compos to finish opening')
    end
    return s:invoke(p, 'command', { command = name, demo = demo })
  end
  require('compos.style').setup()
  s = setmetatable({
    opts = config.live,
    timeout = config.timeout_ms,
    owner = ('%s-%s'):format(uv.os_getpid(), uv.hrtime()),
    socket = rpc.socket(),
    buffers = {},
    generation = 0,
    motion_id = 0,
  }, Session)
  current = s
  tab(s)
  hook(s)
  s.busy = 'new'
  bridge.request(s, 'new', nil, nil, function(err, id)
    s.busy = nil
    if err then
      if current == s then
        M.close()
        warn(err)
      end
      return
    end
    s.id = id
    local first = layout.anchor(s)
    if current ~= s or not first or api.nvim_win_get_buf(first) ~= s.blank then
      stop(s)
      release(s)
      return
    end
    -- Even a hidden tab keeps its dedicated frame. A lost client times out
    -- on the daemon rather than retaining a timer after Neovim is gone.
    s.heartbeat = uv.new_timer()
    s.heartbeat:start(
      20000,
      20000,
      vim.schedule_wrap(function()
        if current ~= s or s.expired or s.renewing then
          return
        end
        s.renewing = true
        bridge.request(s, 'heartbeat', nil, nil, function(problem)
          s.renewing = false
          if current == s and problem then
            header_error(s, problem)
          end
        end)
      end)
    )
    s.timer = uv.new_timer()
    s.timer:start(
      s.opts.refresh_ms,
      s.opts.refresh_ms,
      vim.schedule_wrap(function()
        s:refresh(false)
      end)
    )
    s:request('open', nil, { command = name or 'app-registry', layout = s.opts.layout, demo = demo }, 'open')
  end)
end

function M.current()
  return current and current:visible()
end

function M.status()
  local s = current
  if not s then
    return { active = false }
  end
  local p = panes.here(s)
  return {
    active = true,
    visible = s:visible(),
    frame = s.id,
    expired = s.expired == true,
    ready = not s.expired and s.snapshot ~= nil and not s.busy and not s.writing and not s.settling,
    busy = not not (s.busy or s.writing or s.moving or s.settling),
    error = s.error,
    conflict = not not (p and p.rec.conflict),
    title = p and p.row.name,
    windows = vim.tbl_values(s.windows),
  }
end

function M.refresh()
  if current then
    current:refresh(true)
  end
end
function M.actions()
  if current and current:visible() then
    actions.picker(current)
  end
end
function M.key(value)
  if current and current:visible() then
    actions.key(current, value)
  end
end
function M.prompt()
  if current and current:visible() then
    actions.prompt(current)
  end
end

local function latest(discard, diff)
  local s = current
  local p = s and panes.here(s)
  if not p or p.rec.readonly then
    return warn('Choose an editable app buffer')
  end
  if s.busy or s.writing then
    return warn('Wait for the current Compos request')
  end
  if not diff and not discard and vim.bo[p.buf].modified then
    return warn('Unsaved edits. Compare with :ComposAppDiff or use :ComposAppReload! to discard them.')
  end
  local tick = api.nvim_buf_get_changedtick(p.buf)
  s:request('read', nil, nil, 'read', function(snapshot)
    if not s:visible() or panes.here(s) ~= p or api.nvim_buf_get_changedtick(p.buf) ~= tick then
      return
    end
    for _, row in ipairs(snapshot.windows) do
      if row.uid == p.row.uid and not row.ro then
        if diff then
          local delta = vim.text.diff(edit.content(p.buf), row.text, { result_type = 'unified', ctxlen = 3 })
          if delta == '' then
            return s:message('The local and Compos text match')
          end
          vim.cmd('tabnew')
          local b = api.nvim_get_current_buf()
          vim.bo[b].buftype, vim.bo[b].bufhidden, vim.bo[b].modeline = 'nofile', 'wipe', false
          api.nvim_buf_set_lines(b, 0, -1, false, vim.split(delta, '\n', { plain = true }))
          vim.bo[b].filetype, vim.bo[b].modifiable, vim.bo[b].modified = 'diff', false, false
        else
          vim.bo[p.buf].modified = false
          edit.attach(p.buf, function(body, done)
            return s:write(p.rec, body, done)
          end, s.timeout + 500)
          local ok, reason = edit.replace(p.buf, row.text, true)
          if not ok then
            vim.bo[p.buf].modified = true
            return s:message(reason)
          end
          p.rec.base, p.rec.conflict, p.row = row, nil, row
        end
        return
      end
    end
    s:message('The original buffer is no longer in the app')
  end)
end
function M.reload(discard)
  latest(discard, false)
end
function M.diff()
  latest(false, true)
end
return M
