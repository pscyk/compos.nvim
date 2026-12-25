-- Watches only real buffers opened by Compos. Neovim still owns every
-- write, undo block and file-format conversion. The daemon is read-only.
local api, uv = vim.api, vim.uv
local rpc = require('compos.rpc')
local M = {}
local records = {}
local group = api.nvim_create_augroup('ComposFileConflicts', { clear = true })
local limit = 512 * 1024
local wait_ms = 180

local function stamp(st)
  if st and st.type == 'file' then
    return { dev = st.dev, ino = st.ino, size = st.size, mtime = st.mtime, ctime = st.ctime }
  end
end

-- A missing path is a valid baseline only for a new file. Reject symlinks
-- and replaced parent directories that now point outside the workspace.
local function revision(path)
  local st, _, code = uv.fs_lstat(path)
  if st and uv.fs_realpath(path) == path then
    return stamp(st) or 'unsafe'
  end
  if not st and code == 'ENOENT' then
    -- A new Explore file may be opened before Dashboard exists. Validate
    -- its nearest existing parent without creating any directory.
    local parent = vim.fs.dirname(path)
    while parent and parent ~= '/' and not uv.fs_lstat(parent) do
      parent = vim.fs.dirname(parent)
    end
    if parent and uv.fs_realpath(parent) == parent and (uv.fs_stat(parent) or {}).type == 'directory' then
      return 'missing'
    end
  end
  return 'unsafe'
end

local function normalize(raw)
  if raw and #raw <= limit and not raw:find('%z') then
    return (raw:gsub('\r\n', '\n'))
  end
end

-- Never diff truncated previews or follow a path swapped while opening it.
local function read(path, rev)
  if type(rev) ~= 'table' or rev.size > limit then
    return
  end
  local flags = uv.constants.O_RDONLY + (uv.constants.O_NONBLOCK or 0) + (uv.constants.O_NOFOLLOW or 0)
  local fd = uv.fs_open(path, flags, 0)
  if not fd then
    return
  end
  local raw = vim.deep_equal(stamp(uv.fs_fstat(fd)), rev)
    and uv.fs_realpath(path) == path
    and uv.fs_read(fd, rev.size, 0)
  uv.fs_close(fd)
  if raw and #raw == rev.size and vim.deep_equal(revision(path), rev) then
    return normalize(raw)
  end
end

local function contents(buf, written)
  -- get_offset counts a possible final newline with 'fixeol', including
  -- before the buffer has been written. Check exact size in normalize().
  if api.nvim_buf_get_offset(buf, api.nvim_buf_line_count(buf)) > limit + 1 then
    return
  end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, true)
  if #lines == 1 and lines[1] == '' then
    return ''
  end
  local bo = vim.bo[buf]
  local eol = bo.eol or written and bo.fixeol and not bo.binary and not vim.v.cmdarg:find(' ++bin', 1, true)
  return normalize(table.concat(lines, '\n') .. (eol and '\n' or ''))
end

-- Compare the bytes Neovim actually wrote. Explicit ++ options apply to
-- one write and may differ from the buffer's persistent format settings.
local function matches(buf, raw, written)
  local bo = vim.bo[buf]
  if not raw or bo.binary then
    return nil
  end
  local args = written and vim.v.cmdarg or ''
  local encoding = args:match('%+%+enc=(%S+)') or bo.fileencoding
  if encoding ~= '' and encoding ~= 'utf-8' then
    raw = normalize(vim.iconv(raw, encoding, 'utf-8'))
    if not raw then
      return nil
    end
  end
  if (args:match('%+%+ff=(%S+)') or bo.fileformat) == 'mac' then
    raw = raw:gsub('\r', '\n')
  end
  if bo.bomb then
    raw = raw:gsub('^\239\187\191', '')
  end
  local value = contents(buf, written)
  if not value then
    return nil
  end
  return value == raw or (value == '' and raw == '\n')
end

local function live(r)
  return records[r.buf] == r and api.nvim_buf_is_loaded(r.buf) and api.nvim_buf_get_name(r.buf) == r.path
end

local function notify(r, message, level)
  vim.notify(vim.fs.basename(r.path) .. ' · ' .. message, level or vim.log.levels.INFO, { title = 'Compos' })
end

local function problem(r, rev)
  local disk
  if rev == 'unsafe' then
    disk = 'File moved or path is unsafe'
  elseif rev == 'missing' and r.base ~= 'missing' then
    disk = 'File renamed or deleted'
  elseif r.unverified or not vim.deep_equal(rev, r.base) then
    disk = 'Disk revision changed'
  end
  if r.dirty then
    return (disk and disk .. ' and ' or '') .. 'Compos has unsaved edits'
  end
  return disk
end

local function status(r, announce)
  local rev = revision(r.path)
  local reason = problem(r, rev)
  vim.b[r.buf].compos_conflict = reason
  if not reason then
    r.alert = nil
  elseif announce and r.alert ~= reason and api.nvim_get_current_buf() == r.buf then
    r.alert = reason
    notify(r, reason .. '. Use :ComposConflict diff or :ComposConflict reload.', vim.log.levels.WARN)
  end
  return reason, rev
end

-- In-flight replies are scoped to the exact buffer, path, daemon and probe.
-- An unavailable daemon never clears a known dirty state.
local function probe(r, want_text, callback, timeout)
  r.serial = r.serial + 1
  local serial = r.serial
  r.pending = true
  local function finish(err, result)
    if not live(r) or r.serial ~= serial then
      return
    end
    r.pending = false
    r.offline = err ~= nil or r.socket ~= rpc.socket() or result == nil
    local remote
    if not r.offline then
      r.dirty = result ~= false
      remote = type(result) == 'string' and normalize(result) or nil
    end
    callback(remote)
  end
  if r.socket ~= rpc.socket() then
    return finish('Socket changed')
  end
  local text = want_text
      and ('(let ((s (buffer-text p))) (if (<= (string-byte-length s) ' .. limit .. ') s #t))')
    or '#t'
  local expr = '(let ((p '
    .. rpc.str(r.path)
    .. ')) (if (and (buffer-known? p) (buffer-modified? p)) '
    .. text
    .. ' #f))'
  return rpc.request(expr, finish, { timeout_ms = timeout or 1200 })
end

local function poll(r)
  if live(r) and api.nvim_get_current_buf() == r.buf and not r.pending and not r.saving then
    probe(r, false, function()
      status(r, true)
    end)
  end
end

local function baseline(r, rev, body)
  r.base, r.original = rev, body
  if type(rev) == 'table' then
    r.prepare_first_write = nil
  end
  r.unverified, r.reviewed, r.external = nil, nil, nil
  status(r, false)
end

local function compare(r, rev, remote, which)
  local local_text = contents(r.buf)
  local parts = {}
  local function add(label, value)
    local delta = local_text
      and value
      and vim.text.diff(local_text, value, { result_type = 'unified', ctxlen = 3, algorithm = 'histogram' })
    parts[#parts + 1] = 'Neovim → '
      .. label
      .. '\n'
      .. (
        not delta and 'No text compared. Snapshot unavailable, binary or over 512 KiB.'
        or delta == '' and 'Same text.'
        or delta
      )
  end
  local disk
  if which ~= 'compos' then
    if type(rev) == 'table' then
      disk = read(r.path, rev)
      add('Disk', disk)
    elseif r.original then
      add('Last disk snapshot', r.original)
    end
  end
  if which ~= 'disk' and r.dirty then
    add('Compos (unsaved)', remote)
  end
  if #parts == 0 then
    return notify(
      r,
      r.offline and which == 'compos' and 'Compos unavailable.' or 'No matching snapshot to compare.',
      vim.log.levels.WARN
    )
  end
  local metadata = which ~= 'compos' and type(rev) == 'table' and not (disk and local_text)
  if metadata then
    parts[#parts + 1] = ('Disk metadata only · %d bytes · modified %s\nReview externally before :ComposConflict resolve external.'):format(
      rev.size,
      os.date('%Y-%m-%d %H:%M:%S', rev.mtime.sec)
    )
  end
  require('compos.inline_ui').open({
    title = 'Compare · ' .. vim.fs.basename(r.path),
    text = table.concat(parts, '\n\n'),
    diff = true,
  })
  if disk or metadata then
    r.reviewed, r.external = rev, metadata
  end
end

local function command(r, args)
  local action, which = args[1] or 'check', args[2]
  local win = api.nvim_get_current_win()
  if
    #args > 2
    or which and not ((action == 'diff' and (which == 'disk' or which == 'compos')) or (action == 'resolve' and which == 'external'))
    or not vim.tbl_contains({ 'check', 'diff', 'reload', 'resolve' }, action)
  then
    return notify(r, 'Use check, diff [disk|compos], reload or resolve [external].', vim.log.levels.WARN)
  end
  probe(r, action == 'diff' and which ~= 'disk', function(remote)
    if api.nvim_get_current_win() ~= win or api.nvim_get_current_buf() ~= r.buf or vim.fn.mode() ~= 'n' then
      return
    end
    local reason, rev = status(r, false)
    if action == 'check' then
      return notify(
        r,
        (reason or 'Disk unchanged')
          .. (r.offline and ' · Compos unavailable' or '')
          .. (reason and ' · :ComposConflict diff' or '')
      )
    end
    if action == 'diff' then
      return compare(r, rev, remote, which)
    end
    if type(rev) ~= 'table' then
      return notify(r, 'No safe file at this path. Use :saveas with a new name.', vim.log.levels.WARN)
    end
    if r.dirty then
      return notify(r, 'Compos has unsaved edits. Save them there and check again.', vim.log.levels.WARN)
    end
    if action == 'reload' then
      if vim.bo[r.buf].modified then
        return notify(
          r,
          'Unsaved Neovim edits kept. Compare first or use :saveas with a new name.',
          vim.log.levels.WARN
        )
      end
      -- Native :edit refuses a dirty buffer. No forced reload.
      vim.cmd('keepjumps edit')
      return
    end
    if not vim.deep_equal(r.reviewed, rev) then
      return notify(r, 'Review this disk revision with :ComposConflict diff first.', vim.log.levels.WARN)
    end
    if r.external and which ~= 'external' then
      return notify(
        r,
        'No text compared. Review elsewhere, then use :ComposConflict resolve external.',
        vim.log.levels.WARN
      )
    end
    local disk = read(r.path, rev)
    if (not disk and not r.external) or not vim.deep_equal(revision(r.path), rev) then
      return notify(r, 'The file changed during review. Compare again.', vim.log.levels.WARN)
    end
    local label = r.external and 'Disk metadata acknowledged.' or 'Reviewed revision accepted.'
    baseline(r, rev, disk)
    notify(r, label .. ' Use :write when your merge is ready.')
  end)
end

-- realpath needs a live leaf. Vim's resolve() also follows symlinks in
-- ancestor directories of a new or deleted file, leaving literal names
-- (including $, %, brackets and wildcard characters) intact.
local function original(r, target)
  if target == r.path then
    return true
  end
  local path = uv.fs_realpath(target)
  if not path then
    local ok, resolved = pcall(vim.fn.resolve, target)
    path = ok and resolved or nil
  end
  return path == r.path
end

-- Run on BufWritePre, including :wall. Bound the local socket wait even
-- when the daemon is busy. Offline edits can save if no conflict is known.
function M.allow(buf, target)
  local r = records[buf]
  if not r or not live(r) or r.saving then
    return false
  end
  if not original(r, target) then
    return true -- :write another-file must not advance the original revision
  end
  if r.forwarding then
    return not status(r, false)
  end
  r.saving = true
  local done = false
  local cancel = probe(r, false, function()
    done = true
  end, wait_ms)
  if not done and not vim.wait(wait_ms, function()
    return done
  end, 5) then
    r.serial, r.pending, r.offline = r.serial + 1, false, true
    if cancel then
      cancel()
    end
  end
  r.saving = false
  return live(r) and not status(r, false)
end

-- Capture identity on both sides of :tabedit so a concurrent replace during
-- the open cannot silently become the baseline of a different buffer.
function M.opening(path)
  local rev = revision(path)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and api.nvim_buf_get_name(buf) == path then
      return { rev = rev, loaded = true }
    end
  end
  return { rev = rev }
end

-- Only a conflict should mark the buffer or offer a diff. A native
-- write error belongs to one command, including when writing a copy.
function M.write_error(buf)
  local r = records[buf]
  if r and r.failure then
    local message = r.failure
    r.failure = nil
    return message
  end
  return (vim.b[buf].compos_conflict or 'File changed') .. '. Use :ComposConflict diff'
end

-- A :silent! command typed at the prompt can suppress a BufWritePre
-- exception and proceed with a write. Claim the matching *Cmd event so
-- nothing is written unless we explicitly delegate to Neovim.
local function install(r, event)
  local command = ([[if !v:lua.require'compos.file_conflicts'.forward(%d, '%s', expand('<afile>:p')) | throw v:lua.require'compos.file_conflicts'.write_error(%d) | endif]]):format(
    r.buf,
    event,
    r.buf
  )
  r.writers[event] =
    api.nvim_create_autocmd(event, { group = group, buffer = r.buf, nested = true, command = command })
end

local function protect(r)
  r.writers = {}
  for _, event in ipairs({ 'BufWriteCmd', 'FileWriteCmd', 'FileAppendCmd' }) do
    install(r, event)
  end
end

-- Other plugins may already implement a custom writer for this extension
-- or buffer. In that case this outer event already invokes their writer.
local function custom_writer(event, buf, path)
  for _, other in ipairs(api.nvim_get_autocmds({ event = event })) do
    if other.group ~= group then
      if other.buflocal then
        if other.buffer == buf then
          return true
        end
      else
        local name = other.pattern:find('/', 1, true) and path or vim.fs.basename(path)
        if vim.fn.match(name, vim.fn.glob2regpat(other.pattern)) >= 0 then
          return true
        end
      end
    end
  end
  return false
end

function M.forward(buf, event, target)
  local r = records[buf]
  if not r or not live(r) then
    return false
  end
  r.failure = nil
  if custom_writer(event, buf, target) then
    return true
  end
  if original(r, target) then
    target = r.path
  end
  local bang, extra = vim.v.cmdbang == 1, vim.trim(vim.v.cmdarg)
  local range = event ~= 'BufWriteCmd' and { vim.fn.line("'["), vim.fn.line("']") } or nil
  if not M.allow(buf, target) then
    return false
  end
  -- A new Explore source can prepare a missing parent only after all
  -- checks passed. Copy writes never prepare or promote the source.
  if target == r.path and r.prepare_first_write then
    if event ~= 'BufWriteCmd' then
      r.failure = 'Save the full plan with :write before partial or append writes.'
      return false
    end
    local ready, reason = r.prepare_first_write(target)
    if not ready then
      r.failure = reason or 'Could not prepare the new file'
      return false
    end
    if not live(r) or status(r, false) then
      return false
    end
    -- Preserve Neovim's own new-file check even for :write! on a plan.
    bang = false
  end
  local function write()
    if event == 'FileAppendCmd' then
      local cmd = ('%d,%dwrite%s %s >> %s'):format(
        range[1],
        range[2],
        bang and '!' or '',
        extra,
        vim.fn.fnameescape(target)
      )
      return vim.cmd(cmd)
    end
    local arg = target ~= r.path and (extra ~= '' and extra .. ' ' or '') .. target or extra
    api.nvim_cmd({
      cmd = 'write',
      bang = bang,
      range = range,
      args = arg ~= '' and { arg } or {},
      magic = { bar = false, file = false },
    }, {})
  end
  -- Restore the writer even if a formatter or the native write fails.
  api.nvim_del_autocmd(r.writers[event])
  r.forwarding = true
  local ok, err = pcall(api.nvim_buf_call, buf, write)
  r.forwarding = nil
  if live(r) then
    install(r, event)
    if not ok then
      local message = tostring(err)
      r.failure = 'Write failed. ' .. (message:match('E%d+: [^\n]+') or message:match('[^\n]+') or message)
    end
  end
  return ok
end

function M.attach(buf, path, session, opening, opts)
  if api.nvim_buf_get_name(buf) ~= path or vim.bo[buf].buftype ~= '' or records[buf] then
    return
  end
  local r = { buf = buf, path = path, socket = rpc.socket(), serial = 0 }
  local config, gid = session.config or {}, session.group and session.group.id
  records[buf] = r
  r.base = opening.rev
  r.original = read(path, r.base)
  r.unverified = opening.loaded and r.base ~= 'missing' and not matches(buf, r.original)
  local function on(event, callback)
    api.nvim_create_autocmd(event, { group = group, buffer = buf, callback = callback })
  end
  api.nvim_buf_create_user_command(buf, 'ComposConflict', function(c)
    command(r, c.fargs)
  end, {
    nargs = '*',
    desc = 'Inspect disk and Compos edits before saving',
    complete = function(prefix, line)
      local choices = line:match('ComposConflict%s+resolve%s+') and { 'external' }
        or line:match('ComposConflict%s+diff%s+') and { 'disk', 'compos' }
        or { 'check', 'diff', 'reload', 'resolve' }
      return vim.tbl_filter(function(item)
        return vim.startswith(item, prefix)
      end, choices)
    end,
  })
  if r.base == 'missing' and opts then
    r.prepare_first_write = opts.prepare_first_write
  end
  protect(r)
  api.nvim_create_autocmd({ 'BufWritePre', 'FileWritePre', 'FileAppendPre' }, {
    group = group,
    buffer = buf,
    command = ([[if !v:lua.require'compos.file_conflicts'.allow(%d, expand('<afile>:p')) | throw getbufvar(%d, 'compos_conflict', 'File changed') .. '. Use :ComposConflict diff' | endif]]):format(
      buf,
      buf
    ),
  })
  on('BufReadPre', function()
    r.reading = revision(path)
  end)
  on({ 'BufWritePost', 'BufReadPost' }, function(ev)
    local target = vim.fn.fnamemodify(ev.file, ':p')
    if live(r) and target == path then
      local rev = ev.event == 'BufReadPost' and r.reading or revision(path)
      r.reading = nil
      local disk = read(path, rev)
      -- A different writer, including an earlier BufWritePost hook, may
      -- replace the freshly saved file before this callback runs.
      if ev.event == 'BufWritePost' and (type(rev) ~= 'table' or matches(buf, disk, true) == false) then
        r.unverified = true
        status(r, true)
        return
      end
      baseline(r, rev, disk)
      if ev.event == 'BufReadPost' and gid and config.inline and config.inline.enabled then
        vim.schedule(function()
          if live(r) and r.socket == rpc.socket() then
            require('compos.inline').attach(buf, config, gid)
          end
        end)
      end
    end
  end)
  on('FileChangedShell', function()
    vim.v.fcs_choice = ''
    vim.schedule(function()
      if live(r) then
        status(r, true)
      end
    end)
  end)
  local timer = assert(uv.new_timer())
  local interval = math.max(1000, config.refresh_ms or 4500)
  local function watch()
    timer:start(
      interval,
      interval,
      vim.schedule_wrap(function()
        poll(r)
      end)
    )
  end
  on('BufEnter', function()
    watch()
    poll(r)
  end)
  on('BufLeave', function()
    timer:stop()
  end)
  on({ 'FocusGained', 'CursorHold' }, function()
    poll(r)
  end)
  local function detach()
    if records[buf] ~= r then
      return
    end
    records[buf] = nil
    timer:stop()
    timer:close()
    api.nvim_clear_autocmds({ group = group, buffer = buf })
    if api.nvim_buf_is_valid(buf) then
      pcall(api.nvim_buf_del_user_command, buf, 'ComposConflict')
      vim.b[buf].compos_conflict = nil
    end
  end
  on('BufWipeout', detach)
  on('BufFilePost', function()
    if api.nvim_buf_get_name(buf) ~= path then
      detach()
    end
  end)
  on('BufUnload', function()
    -- :edit unloads the buffer and immediately reads it again. Keep the
    -- guard across that transition and disregard callbacks from before it.
    r.serial, r.pending = r.serial + 1, false
    vim.schedule(function()
      if not live(r) then
        detach()
      end
    end)
  end)
  watch()
  status(r, true)
end

return M
