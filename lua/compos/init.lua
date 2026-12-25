local api = vim.api
local rpc = require('compos.rpc')
local layout = require('compos.layout')
local M = {}
local session
local config = require('compos.config')

local function attach(s)
  local id = api.nvim_create_augroup('ComposNvim', { clear = true })
  local function on(names, fn)
    api.nvim_create_autocmd(names, { group = id, callback = fn })
  end
  on('CursorMoved', function(ev)
    local pane = vim.b[ev.buf].compos_pane
    if pane and s.buffers[pane] == ev.buf then
      require('compos.actions').on_cursor(s, pane)
    end
  end)
  on('WinScrolled', function()
    require('compos.actions').on_scroll(s, vim.v.event)
  end)
  on('TabLeave', function()
    if layout.active(s) then
      if package.loaded['compos.media'] then
        local media = require('compos.media')
        for _, pane in ipairs({ 'detail', 'board' }) do
          if s.wins[pane] then
            media.clear(s.wins[pane])
          end
        end
      end
      s:save_draft()
      require('compos.state').save(s.memory)
    end
  end)
  on('TabEnter', function()
    if s:active() then
      vim.schedule(function()
        if s:active() then
          layout.resize(s)
          s:render()
          s.next_sync = 0
          s:tick()
        end
      end)
    end
  end)
  on({ 'VimResized', 'WinResized' }, function()
    if not s.sizing and s:active() and not s.resize_pending then
      s.resize_pending = true
      local cols = vim.o.columns
      vim.schedule(function()
        s.resize_pending = false
        if not s:active() then
          return
        end
        if s.cols ~= cols then
          layout.resize(s)
          s.cols = cols
        end
        s:render()
      end)
    end
  end)
  on({ 'TabClosed', 'WinClosed', 'BufWinLeave' }, function()
    if s.sizing or not s.page then
      return
    end
    vim.schedule(function()
      if not s.page or s.sizing then
        return
      end
      if not api.nvim_tabpage_is_valid(s.page) or not layout.valid(s, layout.primary_pane(s)) then
        s:detach()
        layout.cleanup(s)
      elseif s.composing and not layout.valid(s, 'composer') then
        s:hide_compose()
      end
    end)
  end)
  on('VimLeavePre', function()
    if s.page then
      s:detach()
    end
  end)
end

---@param opts? ComposOptions
function M.setup(opts)
  if
    (session and session.page) or (package.loaded['compos.live'] and require('compos.live').status().active)
  then
    error('Close the Compos tab before reconfiguring')
  end
  local cfg = config.resolve(opts)
  if package.loaded['compos.inline'] then
    require('compos.inline').reset()
  end
  rpc.setup(cfg)
  session = require('compos.controller').new(cfg)
  attach(session)
end

function M.history(action, argument)
  return require('compos.history').run(session, action, argument)
end

function M.chat_view(level)
  if session and session:active() and session.chat then
    require('compos.chatbar').choose(session, level)
    return true
  end
  return false
end

-- Neovim calls winbar click functions without focusing the clicked window.
function _G.ComposChatViewClick(index, _, button)
  if session and button == 'l' and vim.fn.getmousepos().winid == session.wins.detail then
    M.chat_view(require('compos.chatbar').levels[index])
  end
end

function _G.ComposWorkspaceClick(handle, _, button)
  if session and button == 'l' and vim.fn.getmousepos().winid == session.wins.board then
    require('compos.workspace_tabs').click(session, handle)
  end
end

local function client()
  if not session then
    M.setup()
  end
  return session
end

function M.app(name)
  return require('compos.live').open(client().config, name)
end

function M.demo(which)
  local cfg = client().config
  if which == 'notes' then
    return require('compos.live').open(cfg, 'nvim-field-notes', 'notes')
  end
  if which and which ~= '' then
    return vim.notify('Use :ComposDemo or :ComposDemo notes', vim.log.levels.WARN)
  end
  return require('compos.live').open(cfg, 'operations-preview', 'operations')
end

function M.pick(kind, query)
  client()
  return require('compos.catalog').open(kind, M.app, query)
end

function M.inline(question, spec)
  return require('compos.inline').ask(client().config, spec, question)
end

function M.reply(action, question)
  return require('compos.inline').reply(client(), action, question)
end

function M.inline_status(buf)
  if not package.loaded['compos.inline'] then
    return
  end
  return require('compos.inline').status(buf)
end

function M.open(target, tab)
  local s = client()
  if s.writing then
    return vim.notify('A Compos action is still pending', vim.log.levels.WARN)
  end
  s:open(target, tab)
end

function M.overview(target)
  local s = client()
  if s.writing then
    return vim.notify('A Compos action is still pending', vim.log.levels.WARN)
  end
  target = target and vim.trim(target) or ''
  if target == 'all' then
    if s:active() and s.group then
      s.all_ops = true
      s.selected = nil
      return s:change_tab('Overview')
    end
    return s:open(nil, 'Overview', function()
      s.all_ops = true
      s.selected = nil
      s:render()
    end)
  end
  s.all_ops = nil
  if target ~= '' then
    return M.open(target, 'Overview')
  end
  if s:active() and s.group then
    return s:change_tab('Overview')
  end
  M.open(nil, 'Overview')
end

function M.design(target)
  local s = client()
  if s.writing then
    return vim.notify('A Compos action is still pending', vim.log.levels.WARN)
  end
  target = target and vim.trim(target) or ''
  if s:active() and s.group and target == '' then
    s.all_ops = nil
    return require('compos.actions').design(s)
  end
  return s:open(target ~= '' and target or nil, 'Overview', function()
    if s:active() and s.group then
      s.all_ops = nil
      require('compos.actions').design(s)
    end
  end)
end

function M.explore(request)
  local s = client()
  if s.writing or s.resolving then
    return vim.notify('Wait for Compos to finish the current action.', vim.log.levels.WARN)
  end
  local function open()
    if not s.group then
      return s:message('Choose a workspace with :ComposFolder first.')
    end
    require('compos.actions').explore(s, request)
  end
  if s:active() and s.group then
    return open()
  end
  return s:open(s.group and s.group.id or nil, 'Explore', open)
end

function M.focus(pane)
  if not session or not session:active() then
    return vim.notify('Open :Compos first.', vim.log.levels.INFO)
  end
  local ok, err = layout.toggle_zoom(session, pane ~= '' and pane or nil)
  if not ok then
    return vim.notify(err, vim.log.levels.WARN)
  end
  session:render()
end

function M.research(target)
  local s = client()
  M.open(target and target ~= '' and target or s.config.research_workspace, 'Research')
end

function M.meetings(tab)
  local s = client()
  M.open(s.config.meetings_workspace, tab or 'Meetings')
end

function M.google_connect()
  require('compos.calendar').google_connect(function(err, started)
    if err then
      return vim.notify(err, vim.log.levels.WARN)
    end
    if started then
      vim.notify('Finish Google consent in your browser. Reopen :ComposMeetings to load events.')
    end
  end)
end

function M.calendar_connect()
  local s = client()
  if s:active() and s.meetings then
    return require('compos.meetings').connect(s)
  end
  vim.notify('Open :ComposMeetings before connecting a calendar.', vim.log.levels.INFO)
end

function M.inbox()
  local s = client()
  if s:active() then
    return require('compos.inbox').focus(s)
  end
  s.inbox_open = true
  s:open(nil, nil, function()
    require('compos.inbox').focus(s)
  end)
end

function M.apply()
  if not session or not session:active() then
    return vim.notify('Select a job in :ComposJobs first.', vim.log.levels.INFO)
  end
  require('compos.actions').apply(session)
end

function M.model(query)
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').pick_model(session, query)
end

function M.steer(text)
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').steer(session, text)
end

function M.unqueue()
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').unqueue(session)
end

function M.archive()
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').archive(session)
end

function M.compact()
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').compact(session)
end

function M.unstick()
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').unstick(session)
end

function M.reset()
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').reset(session)
end

function M.mode(mode)
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').pick_mode(session, mode)
end

function M.attach(path, clear)
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').attach_image(session, path, clear)
end

function M.paste_image()
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').paste_image(session)
end

function M.retitle(title)
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').retitle(session, title)
end

function M.cwd(dir)
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').set_cwd(session, dir)
end

function M.heal()
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').heal(session)
end

function M.refresh_tools()
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').refresh_tools(session)
end

function M.kill_runtime()
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').kill_runtime(session)
end

function M.star()
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').toggle_star(session)
end

function M.usage()
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').usage(session)
end

function M.perm_mode(mode)
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').perm_mode(session, mode)
end

function M.skill(name)
  if not session or not session:active() then
    return vim.notify('Open :Compos and select a chat first.', vim.log.levels.INFO)
  end
  require('compos.actions').pick_skill(session, name)
end

function M.send_region(prompt, range)
  local buf = vim.api.nvim_get_current_buf()
  local line1 = range and range.line1 or vim.api.nvim_win_get_cursor(0)[1]
  local line2 = range and range.line2 or line1
  local lines = vim.api.nvim_buf_get_lines(buf, math.max(0, line1 - 1), line2, false)
  local payload = {
    path = vim.api.nvim_buf_get_name(buf),
    ft = vim.bo[buf].filetype,
    line1 = line1,
    line2 = line2,
    text = table.concat(lines, '\n'),
    prompt = prompt,
  }
  local s = client()
  if s:active() then
    return require('compos.actions').send_region(s, payload)
  end
  s:open(nil, nil, function()
    require('compos.actions').send_region(s, payload)
  end)
end

function M.jobs()
  M.open(client().config.jobs_workspace, 'Pending')
end
function M.folder(path)
  local s = client()
  if s.writing then
    return
  end
  local expanded = path and path ~= '' and vim.fs.normalize(path, { expand_env = false }) or vim.fn.getcwd()
  local abs = vim.uv.fs_realpath(expanded)
  if not abs or vim.fn.isdirectory(abs) == 0 then
    return vim.notify('Choose an existing folder', vim.log.levels.WARN)
  end
  s:open(nil, nil, function()
    require('compos.actions').folder(s, abs)
  end)
end

function M.close()
  if session and session:active() and not session.writing then
    session:detach()
    layout.close(session)
  end
end

function M.status()
  if not session then
    return { active = false }
  end
  local s = session
  return {
    active = s:active() or false,
    online = s.online,
    workspace_events = s.event_watch and s.event_watch.active or false,
    group = s.group and s.group.name,
    explore = s.tab == 'Explore' and s.explore and {
      index = s.explore.index,
      photo = s.explore.photo,
      path = s.explore.doc and s.explore.doc.path,
    } or nil,
    tab = s.tab,
    zoom = s.zoom,
    chat_pinned = s.chat_pinned or false,
    all_ops = s.all_ops or false,
    active_chat_id = s.active_chat_id,
    chat_view = s.chat and require('compos.chatbar').level(s) or nil,
    selected = s.selected and vim.deepcopy(s.selected),
    busy = s.busy or s.writing or false,
    counts = vim.deepcopy(s.counts or {}),
    error = s.error,
  }
end

function M.refresh()
  if package.loaded['compos.live'] and require('compos.live').current() then
    return require('compos.live').refresh()
  end
  if session and session:active() then
    session:connect()
  else
    M.open()
  end
end

return M
