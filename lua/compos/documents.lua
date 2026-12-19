-- Keep one document request per dashboard. No browser or PDF viewer is
-- opened until the user explicitly requests gx.
local api, uv = vim.api, vim.uv
local files = require('compos.files')
local M = {}
local here = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')
local local_helper = vim.fs.joinpath(here, 'support/html-preview')

function M.resolve_helper()
  local env = vim.env.COMPOS_HTML_PREVIEW
  local xdg_data = vim.env.XDG_DATA_HOME or vim.fs.joinpath(vim.env.HOME or '', '.local/share')
  local xdg_cache = vim.env.XDG_CACHE_HOME or vim.fs.joinpath(vim.env.HOME or '', '.cache')
  local candidates = {
    env and env ~= '' and env or nil,
    local_helper,
    vim.fs.joinpath(xdg_data, 'compos.nvim/current/lua/compos/support/html-preview'),
    vim.fs.joinpath(xdg_cache, 'compos.nvim/html-preview'),
  }
  for i = 1, 4 do
    local p = candidates[i]
    if type(p) == 'string' and p ~= '' and vim.fn.executable(p) == 1 then
      return p
    end
  end
end

function M.html_available()
  return M.resolve_helper() ~= nil
end

local formats = { pdf = 'pdf', html = 'html', htm = 'html' }

function M.kind(file)
  if file and not file.dir then
    return formats[((file.name or file.path or ''):match('%.(%w+)$') or ''):lower()]
  end
end

local function identity(group, path)
  if files.resolve(group, path) ~= path then
    return
  end
  local st = uv.fs_lstat(path)
  if st and st.type == 'file' then
    return { st.dev, st.ino, st.size, st.mtime.sec, st.mtime.nsec }
  end
end

local function stop(doc)
  if doc.cancel then
    doc.cancel()
  end
  doc.request, doc.cancel = nil, nil
end

function M.clear(s)
  if s.document then
    stop(s.document)
    s.document = nil
  end
end

function M.select(s)
  local kind = s.tab == 'Files' and M.kind(s.file)
  if not kind then
    return M.clear(s)
  end
  local path, old = s.file.path, s.document
  local stamp = identity(s.group, path)
  if old and old.path == path and vim.deep_equal(stamp, old.stamp) and old.group == s.group.id then
    return
  end
  M.clear(s)
  s.document = { path = path, kind = kind, stamp = stamp, group = s.group.id, page = 1 }
  if not stamp then
    s.document.error = 'File missing or outside the workspace'
  end
end

-- HTML is a bounded UTF-8 snapshot, with no file path or base URL supplied
-- to WebKit. The source view uses exactly the same bytes.
local function html(doc, width, height, done)
  if not doc.html then
    local size = doc.stamp[3]
    if size > 2 * 1024 * 1024 then
      return done('HTML preview supports files up to 2 MiB.')
    end
    local flags = uv.constants.O_RDONLY + (uv.constants.O_NONBLOCK or 0) + (uv.constants.O_NOFOLLOW or 0)
    local fd = uv.fs_open(doc.path, flags, 0)
    if not fd then
      return done('HTML file unavailable.')
    end
    local st = uv.fs_fstat(fd)
    local body = st
      and st.type == 'file'
      and st.dev == doc.stamp[1]
      and st.ino == doc.stamp[2]
      and uv.fs_realpath(doc.path) == doc.path
      and uv.fs_read(fd, size, 0)
    uv.fs_close(fd)
    if not body or #body ~= size or body:find('%z') then
      return done('Invalid or changed HTML file.')
    end
    doc.html = body:gsub('\r\n', '\n'):gsub('[%z\1-\8\11-\31]', ' ')
  end
  local helper = M.resolve_helper()
  if not helper then
    return done('WebKit helper unavailable')
  end
  local args = { helper, tostring(width), tostring(height), tostring(doc.page) }
  local ok, job = pcall(
    vim.system,
    args,
    { stdin = doc.html, timeout = 12000 },
    vim.schedule_wrap(function(result)
      local pages = tonumber((result.stderr or ''):match('^%s*(%d+)%s*$'))
      local png = result.stdout
      if
        result.code ~= 0
        or not pages
        or pages < 1
        or pages > 512
        or not png
        or not vim.startswith(png, '\137PNG\r\n\26\n')
      then
        return done('Could not render HTML')
      end
      done(nil, { page = math.min(doc.page, pages), pages = pages, png = png })
    end)
  )
  if not ok then
    return done('Cannot start WebKit')
  end
  return function()
    pcall(job.kill, job, 9)
  end
end

-- The file tree is rebuilt on every daemon poll. Reuse successful snapshots
-- across those polls and discard callbacks from superseded selections.
function M.prepare(s)
  local doc = s.document
  if not doc or doc.error then
    return
  end
  local win = s.wins.detail
  local width = math.min(1600, math.max(320, api.nvim_win_get_width(win) * 10))
  -- nvim_win_get_height includes the one-row preview bar.
  local height = math.min(1800, math.max(200, (api.nvim_win_get_height(win) - 1) * 20))
  if doc.kind == 'html' and not doc.source and (doc.width ~= width or doc.height ~= height) then
    stop(doc)
    doc.width, doc.height, doc.result = width, height, nil
  end
  if doc.request or doc.result or (doc.kind == 'html' and doc.source and doc.html) then
    return
  end
  local token = {}
  doc.request = token
  local function done(err, result)
    if doc.request ~= token or s.document ~= doc then
      return
    end
    doc.request, doc.cancel = nil, nil
    if not vim.deep_equal(doc.stamp, identity(s.group, doc.path)) then
      doc.error, doc.html = 'File changed. Refresh the file list.', nil
    elseif err then
      doc.error = err
      doc.source = doc.html ~= nil
    else
      doc.result = result
      doc.page = result.page or doc.page
      doc.pages = result.pages
      local ok, backend = require('compos.media').available()
      if doc.kind == 'pdf' and doc.source == nil then
        doc.source = backend ~= 'kitty' and result.text ~= ''
      end
      if not ok or not result.png then
        doc.source = true
      end
    end
    if s:active() then
      s:draw('detail')
    end
  end
  vim.defer_fn(function()
    if doc.request ~= token or s.document ~= doc then
      return
    end
    if not vim.deep_equal(doc.stamp, identity(s.group, doc.path)) then
      return done('File changed. Refresh the file list.')
    end
    if doc.kind == 'html' then
      doc.cancel = html(doc, width, height, done)
    else
      doc.cancel = require('compos.pdf').read(doc.path, doc.page, done)
    end
  end, 70)
end

function M.navigate(s, delta)
  local doc = s.document
  if not doc then
    return
  end
  if delta == 0 then
    if doc.kind == 'html' and doc.html then
      stop(doc)
      doc.source, doc.error = not doc.source, nil
    elseif doc.kind == 'pdf' and doc.result and doc.result.png and doc.result.text ~= '' then
      doc.source = not doc.source
    else
      return
    end
  else
    if doc.kind == 'html' and doc.source then
      return
    end
    local n = math.min(doc.pages or 1, math.max(1, doc.page + delta))
    if n == doc.page then
      return
    end
    stop(doc)
    doc.page, doc.result, doc.error = n, nil, nil
  end
  s.scroll_top = true
  s:draw('detail')
end

function M.header(s)
  local path = require('compos.view_text').clean(vim.fn.fnamemodify(s.file.path, ':~')):gsub('%%', '%%%%')
  local doc = s.document
  local right = ''
  if doc then
    if doc.kind == 'html' and doc.source then
      right = doc.error and (doc.error .. ' · source') or 'HTML source'
    elseif doc.pages then
      right = ('%s %d / %d'):format(doc.kind:upper(), doc.page, doc.pages)
    end
  end
  return '%#ComposStatusKey# PREVIEW  %#ComposStatus#%<'
    .. path
    .. '%=%#ComposStatusKey# '
    .. right:gsub('%%', '%%%%')
    .. ' '
end

function M.paint(f, doc)
  local r = doc.result
  if doc.error then
    return f:wrap(doc.error, 'Warn')
  end
  if not r then
    return f:wrap('Loading ' .. doc.kind:upper() .. '…', 'Muted')
  end
  if r.png and (not doc.source or r.text == '') then
    local ok, reason = require('compos.media').available()
    if not ok then
      return f:wrap(reason, 'Warn')
    end
    local rows = math.max(1, f.height - 1)
    f.figure = { top = 1, height = rows, path = doc.path, png = r.png }
    for _ = 1, rows do
      f:line()
    end
  else
    f:wrap(r.text or 'No page text.')
  end
end

return M
