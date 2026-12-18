-- Preview one page from a single local snapshot. Poppler gets bytes on stdin,
-- never a path, a URL, or a shell command. The caller checks workspace scope.
local uv = vim.uv
local M = {}
local limit = 32 * 1024 * 1024

local function matches(path, before, now)
  return now
    and now.type == 'file'
    and now.dev == before.dev
    and now.ino == before.ino
    and now.size == before.size
    and now.mtime.sec == before.mtime.sec
    and now.mtime.nsec == before.mtime.nsec
    and uv.fs_realpath(path) == path
end

local function cancel(p)
  p.closed = true
  p.input = nil
  if p.job then
    pcall(p.job.kill, p.job, 9)
    p.job = nil
  end
end

local function finish(p, err, result)
  if p.closed then
    return
  end
  cancel(p)
  if result and not matches(p.path, p.stat, uv.fs_lstat(p.path)) then
    return p.callback('PDF changed. Refresh the file list.')
  end
  p.callback(err, result)
end

-- Bound output while reading it, including diagnostics on damaged files.
local function run(p, args, max, next_step)
  if vim.fn.executable(args[1]) ~= 1 then
    return next_step(nil)
  end
  local chunks, size, failed, diagnostic = {}, 0, false, ''
  local opts = {
    env = { LC_ALL = 'C' },
    timeout = 4000,
    stdin = p.input,
    stdout = function(err, chunk)
      if not p.closed and not failed and (chunk or err) then
        size = size + (chunk and #chunk or 0)
        if err or size > max then
          failed = true
          if p.job then
            pcall(p.job.kill, p.job, 9)
          end
        else
          chunks[#chunks + 1] = chunk
        end
      end
    end,
    stderr = function(_, chunk)
      if chunk and #diagnostic < 4096 then
        diagnostic = diagnostic .. chunk:sub(1, 4096 - #diagnostic)
      end
    end,
  }
  local ok, job = pcall(
    vim.system,
    args,
    opts,
    vim.schedule_wrap(function(result)
      if not p.closed then
        p.job = nil
        local success = not failed and result.code == 0 and (result.signal or 0) == 0
        next_step(success and table.concat(chunks) or nil, diagnostic)
      end
    end)
  )
  if not ok then
    return next_step(nil)
  end
  p.job = job
end

local function extract(p, info, diagnostic)
  -- Poppler emits document metadata first. A title can contain newlines.
  local pages, encrypted
  if info then
    pages, encrypted = info:match('^.*\nPages:%s+(%d+)%s+Encrypted:%s+(%a+)')
    pages = tonumber(pages)
  end
  if encrypted == 'yes' or (not info and (diagnostic or ''):lower():find('password')) then
    return finish(p, 'Encrypted PDF. Open it in your PDF viewer.')
  end
  if not pages or pages < 1 or pages > 2147483647 or encrypted ~= 'no' then
    return finish(p, 'Cannot read this PDF.')
  end
  local page = math.min(pages, math.max(p.page, 1))
  local n = tostring(page)
  local text = { 'pdftotext', '-f', n, '-l', n, '-layout', '-enc', 'UTF-8', '-nopgbrk', '-', '-' }
  local png = { 'pdftoppm', '-f', n, '-l', n, '-scale-to', '1536', '-singlefile', '-png', '-' }
  run(p, text, 128 * 1024, function(body)
    body = (body or ''):gsub('[%z\1-\8\11-\31\127]', ' '):match('^(.*%S)') or ''
    run(p, png, 8 * 1024 * 1024, function(image)
      if not image or not vim.startswith(image, '\137PNG\r\n\26\n') then
        image = nil
        if body == '' then
          return finish(p, 'Cannot render this page. Check Poppler and pdftoppm.')
        end
      end
      finish(p, nil, { page = page, pages = pages, text = body, png = image })
    end)
  end)
end

local function load(p)
  local path = p.path
  if type(path) ~= 'string' or path:sub(1, 1) ~= '/' or path:find('[%c]') or uv.fs_realpath(path) ~= path then
    return finish(p, 'Expected a local PDF without symbolic links.')
  end
  if type(p.page) ~= 'number' or p.page % 1 ~= 0 then
    return finish(p, 'Expected a PDF page number.')
  end
  if
    vim.fn.executable('pdfinfo') ~= 1
    or (vim.fn.executable('pdftotext') ~= 1 and vim.fn.executable('pdftoppm') ~= 1)
  then
    return finish(p, 'Install Poppler to preview PDFs.')
  end
  local stat = uv.fs_lstat(path)
  if not stat or stat.type ~= 'file' or stat.size < 5 or stat.size > limit then
    return finish(p, 'Preview requires a regular PDF up to 32 MiB.')
  end
  p.stat = stat
  local flags = uv.constants.O_RDONLY + (uv.constants.O_NONBLOCK or 0) + (uv.constants.O_NOFOLLOW or 0)
  local fd = uv.fs_open(path, flags, 0)
  if not fd or not matches(path, stat, uv.fs_fstat(fd)) then
    if fd then
      uv.fs_close(fd)
    end
    return finish(p, 'PDF unavailable.')
  end
  uv.fs_read(fd, stat.size, 0, function(err, data)
    uv.fs_close(fd)
    vim.schedule(function()
      if p.closed then
        return
      end
      if
        err
        or not data
        or #data ~= stat.size
        or not vim.startswith(data, '%PDF-')
        or not matches(path, stat, uv.fs_lstat(path))
      then
        return finish(p, 'Invalid or changed PDF.')
      end
      p.input = data
      run(p, { 'pdfinfo', '-' }, 64 * 1024, function(info, diagnostic)
        extract(p, info, diagnostic)
      end)
    end)
  end)
end

-- Completion always runs on Neovim's main loop, including validation errors.
function M.read(path, page, callback)
  local p = { path = path, page = page or 1, callback = callback }
  vim.schedule(function()
    if not p.closed then
      load(p)
    end
  end)
  return function()
    cancel(p)
  end
end

return M
