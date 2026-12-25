-- One independent browser frame per Neovim process. Only an explicit open
-- command may focus the tab. No RPC is sent to the desktop's selected window.
local api = vim.api
local runtime = require('compos.live_runtime')
local rpc = require('compos.rpc')
local M = {}
local current
local root = vim.fs.dirname(
  vim.fs.dirname(vim.fs.dirname(assert(vim.uv.fs_realpath(debug.getinfo(1, 'S').source:sub(2)))))
)

local function valid(s)
  return s and s == current and api.nvim_win_is_valid(s.win) and api.nvim_win_get_buf(s.win) == s.buf
end

local function focused(s)
  return valid(s) and api.nvim_get_current_win() == s.win
end

local function clean(value)
  return vim.fn.strcharpart(tostring(value):gsub('%c', ' '), 0, 150)
end

local function header(s)
  if not valid(s) then
    return
  end
  local mode = s.failed and 'OFFLINE'
    or s.busy and 'OPENING'
    or not s.online and 'CONNECTING'
    or s.capture and (s.prompt and 'PROMPT' or 'APP KEYS')
    or 'NAV'
  local face = (s.failed or s.disconnected) and 'BarAlert'
    or s.capture and 'AppKeys'
    or s.ready and 'StatusActive'
    or 'StatusDim'
  local width = api.nvim_win_get_width(s.win)
  local hint
  if s.failed then
    hint = 'q  close'
  elseif s.capture then
    hint = width >= 80 and 'Keys go to Compos    Esc  navigation' or 'Esc  navigation'
  elseif width >= 108 then
    hint = 'hjkl  arrows    i  app keys    F2  M-x    ?  keys    q  close'
  elseif width >= 65 then
    hint = 'i  app keys    F2  M-x    q  close'
  else
    hint = width >= 38 and 'i  app keys    ?' or '?'
  end
  local label = s.notice or s.title or 'Connecting to local Compos'
  local prefix = width >= 52 and ' COMPOS ' or ''
  local room = math.max(0, width - #mode - #hint - #prefix - 7)
  local title = require('compos.view_text').fit(clean(label), room)
  local value = ('%%#ComposStatus#%s%%#Compos%s# %s %%#ComposStatus#  %s%%=%%#ComposStatusKey# %s  '):format(
    prefix,
    face,
    mode,
    title:gsub('%%', '%%%%'),
    hint
  )
  if vim.wo[s.win].winbar ~= value then
    vim.wo[s.win].winbar = value
  end
end

local function stop(s)
  if current ~= s then
    return
  end
  current = nil
  if s.events then
    api.nvim_del_augroup_by_id(s.events)
  end
  if s.cancel then
    s.cancel()
  end
  if s.pipe then
    s.pipe.close()
  end
  if s.input then
    s.input.detach()
  end
  if s.screen then
    s.screen:close()
  end
end

function M.close()
  local s = current
  if not s then
    return
  end
  local own = valid(s)
  stop(s)
  if own then
    if
      #api.nvim_list_wins() > 1 and (#api.nvim_list_tabpages() > 1 or #api.nvim_tabpage_list_wins(0) > 1)
    then
      pcall(api.nvim_win_close, s.win, true)
    end
    if api.nvim_buf_is_valid(s.buf) then
      api.nvim_buf_delete(s.buf, { force = true })
    end
  end
end

local function fail(s, reason)
  if not valid(s) then
    return
  end
  s.failed, s.ready, s.online, s.busy = true, false, false, false
  s.notice = clean(reason)
  s.input.capture(false)
  s.screen:clear()
  if focused(s) then
    s.screen:paint({ text = s.notice .. '\n\nClose with q and run :ComposApp to reconnect.' })
  end
  header(s)
end

local function write(s, m)
  m.epoch = s.epoch
  if s.pipe and s.pipe.send(m) then
    return true
  end
  fail(s, 'Compos browser is unavailable. Reopen the app.')
  return false
end

local function dispatch(s, name)
  if not focused(s) or not s.ready then
    return
  end
  s.request = s.request + 1
  s.ready, s.busy, s.notice = false, true, nil
  header(s)
  write(s, { type = 'command', name = name, request = s.request })
end

local function receive(s, m)
  if not valid(s) or (m.epoch and s.epoch ~= m.epoch) then
    return
  end
  if m.type == 'link' and type(m.url) == 'string' and m.url:match('^https?://') then
    s.link, s.notice = m.url, 'Link ready. Use :ComposOpenLink to open it'
  elseif m.type == 'notice' then
    s.notice = clean(m.message)
  elseif m.type == 'connection' then
    s.online = m.online
    if m.online and s.disconnected then
      s.notice, s.disconnected = 'Reconnected. Check the last action before retrying', false
    end
    if not s.online then
      s.disconnected = true
      -- A queued picker choice is only valid for this connection. Reopening
      -- or reconnecting must never be interpreted as confirming it again.
      s.pending, s.prompt = nil, nil
      s.input.capture(false)
      s.ready = false
      s.notice = 'Reconnecting. Check the last action before retrying'
    end
  elseif m.type == 'frame' and focused(s) and s.visible then
    if m.seq <= s.seq or (m.request or 0) < s.request or m.width ~= s.width or m.height ~= s.height then
      return
    end
    s.seq, s.title, s.id = m.seq, m.title, m.id
    s.online, s.busy, s.ready = m.online, m.busy, m.online and not m.busy
    if s.ready then
      s.screen:paint(m)
      local wrap = not s.screen.front and not s.screen.job
      if vim.wo[s.win].wrap ~= wrap then
        vim.wo[s.win].wrap, vim.wo[s.win].linebreak = wrap, wrap
      end
      if s.pending then
        local name = s.pending
        s.pending = nil
        return dispatch(s, name)
      end
      if m.prompt ~= s.prompt then
        s.prompt = m.prompt
        s.input.capture(m.prompt)
      end
    end
  end
  header(s)
end

local function viewport(s, init)
  if not focused(s) or not s.pipe or s.failed then
    return
  end
  local graphical = s.screen:graphical()
  local size = s.screen:size()
  s.width, s.height, s.visible, s.ready = size.width, size.height, true, false
  s.epoch = s.epoch + 1
  size.type, size.graphics = 'view', graphical
  if init then
    size.type, size.url, size.dark = 'init', init, vim.o.background == 'dark'
    size.layout, size.executable = s.opts.layout, s.opts.executable
    size.name, s.pending = s.pending, nil
    s.started = true
  end
  write(s, size)
end

local function update(s, force)
  if not focused(s) or not s.pipe or not s.url or s.failed then
    return
  end
  local size = s.screen:size()
  if not s.started then
    viewport(s, s.url)
  elseif force or not s.visible or size.width ~= s.width or size.height ~= s.height then
    viewport(s)
  end
end

local function bind(s)
  s.input = require('compos.live_input').attach(s.buf, {
    close = M.close,
    help = function()
      vim.cmd('tab help compos-live')
    end,
    mode = function(on)
      s.capture = on
      header(s)
    end,
    refresh = function()
      update(s, true)
    end,
    open_commands = function()
      if s.ready then
        write(s, { type = 'key', key = 'Alt+x' })
      end
    end,
    send = function(m)
      if not focused(s) or not s.ready or not s.visible then
        return
      end
      if m.type == 'mouse' and not s.screen.front then
        return
      end
      if m.text and #m.text > 131072 then
        s.notice = 'Paste at most 128 KiB at once'
      else
        s.notice = nil
        write(s, m)
      end
      header(s)
    end,
  })
  s.events = api.nvim_create_augroup('ComposLiveFrame', { clear = true })
  local function on(events, fn, options)
    api.nvim_create_autocmd(
      events,
      vim.tbl_extend('force', { group = s.events, callback = fn }, options or {})
    )
  end
  on({ 'TabLeave', 'WinLeave' }, function()
    if not focused(s) or not s.visible then
      return
    end
    s.visible, s.ready, s.pending = false, false, nil
    s.epoch = s.epoch + 1
    s.screen:clear()
    if s.pipe and not s.failed then
      write(s, { type = 'hide' })
    end
  end)
  on({ 'TabEnter', 'WinEnter', 'BufWinEnter' }, function()
    if focused(s) then
      vim.schedule(function()
        update(s)
      end)
    end
  end)
  on({ 'VimResized', 'WinResized' }, function()
    if not focused(s) or s.resize then
      return
    end
    s.resize = true
    vim.defer_fn(function()
      s.resize = nil
      update(s)
    end, 65)
  end)
  on('FocusLost', function()
    s.input.capture(false)
  end)
  on('VimLeavePre', function()
    stop(s)
  end)
  on('WinClosed', function()
    stop(s)
  end, { pattern = tostring(s.win) })
  on({ 'BufHidden', 'BufWipeout' }, function()
    stop(s)
  end, { buffer = s.buf })
end

local function mount(opts, name)
  require('compos.style').setup()
  vim.cmd('tabnew')
  local s = {
    win = api.nvim_get_current_win(),
    buf = api.nvim_get_current_buf(),
    seq = 0,
    epoch = 0,
    opts = opts,
    pending = name,
    request = 0,
    socket = rpc.socket(),
    busy = true,
    title = 'Opening a private frame…',
  }
  current = s
  local o = vim.bo[s.buf]
  o.buftype, o.bufhidden, o.buflisted = 'nofile', 'wipe', false
  o.swapfile, o.modeline, o.undolevels = false, false, -1
  o.filetype = 'compos-live'
  api.nvim_buf_set_lines(s.buf, 0, -1, false, { 'Connecting to the Compos editor…' })
  o.modified, o.modifiable, o.readonly = false, false, true
  local w = vim.wo[s.win]
  w.number, w.relativenumber, w.wrap, w.list = false, false, false, false
  w.signcolumn, w.foldcolumn, w.statuscolumn, w.colorcolumn = 'no', '0', '', ''
  w.cursorline, w.cursorcolumn, w.foldenable, w.spell = false, false, false, false
  w.winhighlight = 'EndOfBuffer:Normal'
  w.statusline = '%#ComposStatusDim#  [w ]w  groups    [t ]t  views    F5  repaint    F6  toggle app keys'
  header(s)
  s.screen = require('compos.live_screen').new(s.win, s.buf, opts)
  bind(s)
  return s
end

local function warn(text)
  vim.notify(text, vim.log.levels.WARN, { title = 'Compos' })
end

function M.open(opts, name)
  name = name and name ~= '' and name or nil
  if name and (#name > 240 or name:find('[%c%s]')) then
    return warn('Use an exact Compos command name')
  end
  local s = current
  if valid(s) and not s.failed then
    if s.socket ~= rpc.socket() then
      return warn('Close this Compos frame before switching daemons')
    end
    api.nvim_set_current_win(s.win)
    if name then
      if s.ready then
        dispatch(s, name)
      elseif s.started and not s.busy and not s.disconnected and not s.pending then
        -- A picker closes before its confirm callback. WinEnter can already
        -- have requested a repaint even though no new frame has arrived.
        s.pending = name
      else
        warn('Wait for Compos to finish opening the current app')
      end
    end
    return
  end
  if s then
    M.close()
  end
  local argv, why = runtime.argv()
  if not argv then
    return warn(why)
  end
  s = mount(opts, name)
  s.cancel = rpc.request('(editor-url)', function(err, url)
    s.cancel = nil
    if not valid(s) or rpc.socket() ~= s.socket then
      return stop(s)
    end
    if err or type(url) ~= 'string' then
      return fail(s, err or 'No Compos editor URL')
    end
    s.url = url
    s.pipe, why = require('compos.live_transport').open(argv, function(m)
      receive(s, m)
    end, function(reason)
      fail(s, reason)
    end)
    if not s.pipe then
      return fail(s, why)
    end
    update(s)
  end)
end

-- Only this explicitly requested sample is loaded from disk. A dashboard
-- or remote label cannot supply a file path or arbitrary Scheme expression.
function M.demo(opts)
  local _, problem = runtime.argv()
  if problem then
    return warn(problem)
  end
  local socket, win, buf = rpc.socket(), api.nvim_get_current_win(), api.nvim_get_current_buf()
  local path = root .. '/examples/operations-preview/operations-preview.scm'
  if vim.fn.filereadable(path) ~= 1 then
    return warn('Missing the packaged operations example')
  end
  local expr = [[(begin (unless (featurep 'operations-preview) (load ]]
    .. rpc.str(path)
    .. [[)) (and (featurep 'operations-preview) (command-fn "operations-preview") #t))]]
  rpc.request(expr, function(err, ok)
    if err or ok ~= true then
      return warn(err or 'Could not register operations-preview')
    end
    if socket ~= rpc.socket() or win ~= api.nvim_get_current_win() or buf ~= api.nvim_get_current_buf() then
      return
    end
    M.open(opts, 'operations-preview')
  end)
end

function M.open_link()
  local url = valid(current) and current.link
  if not url then
    return warn('No link has been requested by this frame')
  end
  vim.ui.select({ 'Cancel', 'Open in browser' }, {
    prompt = 'Open ' .. clean(url) .. '?',
  }, function(_, choice)
    if choice == 2 then
      vim.ui.open(url)
    end
  end)
end

function M.status()
  local s = current
  if not valid(s) then
    return { active = false }
  end
  return {
    active = true,
    ready = s.ready,
    frame = s.id,
    title = s.title,
    online = s.online,
    epoch = s.epoch,
    visible = s.visible,
    captured = s.capture,
    graphical = s.screen.front ~= nil,
    error = s.failed and s.notice or nil,
  }
end
return M
