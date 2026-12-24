-- Single-line Markdown edits. Display lines identify a source position, but
-- only the verified, full on-disk bytes ever supply the surrounding content.
local api, uv = vim.api, vim.uv
local designer = require('compos.designer')
local files = require('compos.files')
local M = {}
local stale = 'Markdown changed. Refresh and select the line again.'
local history = {}

local function marker(line)
  if type(line) ~= 'string' or line:find('[\r\n]') then
    return
  end
  local col, value = line:match('^[ \t]*[-*+][ \t]+()%[([ xX])%][ \t]+%S')
  if not col then
    col, value = line:match('^[ \t]*%d+[.)][ \t]+()%[([ xX])%][ \t]+%S')
  end
  return col, value
end

function M.checked(line)
  local _, value = marker(line)
  if value then
    return value ~= ' '
  end
end

-- The grammar distinguishes a real list item from a code sample or comment.
-- A virtual final newline lets it recognize closing front matter at EOF.
local function literal(raw, line, col)
  local parser = vim.treesitter.get_string_parser(raw .. '\n', 'markdown', { injections = { markdown = '' } })
  local root = parser:parse()[1]:root()
  local node = root:named_descendant_for_range(line - 1, col, line - 1, col + 1)
  return node and (node:type() == 'task_list_marker_checked' or node:type() == 'task_list_marker_unchecked')
end

local function same(a, b)
  return a
    and b
    and b.type == 'file'
    and b.nlink == 1
    and a.dev == b.dev
    and a.ino == b.ino
    and a.size == b.size
    and vim.deep_equal(a.mtime, b.mtime)
    and vim.deep_equal(a.ctime, b.ctime)
end

local function read(path, original)
  local flags = uv.constants.O_RDONLY + (uv.constants.O_NONBLOCK or 0) + (uv.constants.O_NOFOLLOW or 0)
  local fd = uv.fs_open(path, flags, 0)
  if not fd then
    return
  end
  local raw = same(original, uv.fs_fstat(fd))
    and uv.fs_realpath(path) == path
    and uv.fs_read(fd, original.size, 0)
  uv.fs_close(fd)
  if raw and #raw == original.size and not raw:find('%z') then
    return raw
  end
end

-- Honor the physical line number, even when labels repeat. Keep the exact
-- separator of each line, including mixed LF/CRLF and missing final EOL.
local function edit(raw, snapshot, line, replacement)
  if raw:gsub('\r\n', '\n'):gsub('[%z\1-\8\11-\31]', ' ') ~= snapshot then
    return nil, stale
  end
  local row = 0
  for at, value in (raw .. '\n'):gmatch('()([^\n]*)\n') do
    row = row + 1
    if row == line and at <= #raw then
      value = value:gsub('\r$', '')
      if value:find('[%z\1-\8\11-\31]') then
        return nil, 'Edit this line in the Markdown source.'
      end
      if replacement ~= nil then
        return { at = at, before = value, after = replacement }
      end
      local col, ch = marker(value)
      if not col or not literal(raw, line, col) then
        return nil, 'Select a Markdown checkbox outside code or comments.'
      end
      return { at = at + col, before = ch, after = ch == ' ' and 'x' or ' ' }
    end
  end
  return nil, 'Choose an existing Markdown line.'
end

local function buffers(path)
  local refresh = {}
  for _, b in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(b) then
      local name = api.nvim_buf_get_name(b)
      if name == path or (name ~= '' and uv.fs_realpath(name) == path) then
        if vim.bo[b].modified then
          return nil, 'Save unsaved Neovim edits before changing this file.'
        end
        if vim.bo[b].readonly or not vim.bo[b].modifiable then
          return nil, 'This Markdown source is read-only in Neovim.'
        end
        refresh[#refresh + 1] = b
      end
    end
  end
  return refresh
end

-- Use a private directory on the same filesystem. Mac cp -p copies ACLs,
-- Finder tags and other extended attributes that libuv's copyfile omits.
local function stage(path, tmp, original, body)
  local fd
  if vim.fn.has('mac') == 1 then
    local copied = vim.system({ '/bin/cp', '-pnP', path, tmp }, { timeout = 1500 }):wait()
    local st = uv.fs_lstat(tmp)
    if copied.code ~= 0 or not st or st.type ~= 'file' or st.nlink ~= 1 or uv.fs_realpath(tmp) ~= tmp then
      return
    end
    fd = uv.fs_open(tmp, 'r+', 0)
  else
    fd = uv.fs_open(tmp, 'wx', 384)
  end
  if not fd then
    return
  end
  local st = uv.fs_fstat(fd)
  local ready = st
    and st.uid == original.uid
    and st.gid == original.gid
    and same(st, uv.fs_lstat(tmp))
    and uv.fs_realpath(tmp) == tmp
    and uv.fs_write(fd, body, 0) == #body
    and uv.fs_ftruncate(fd, #body)
    and uv.fs_fchmod(fd, bit.band(original.mode, 511))
    and uv.fs_fsync(fd)
  local staged = uv.fs_fstat(fd)
  if uv.fs_close(fd) and ready then
    return staged
  end
end

local function save(path, original, body, valid)
  local dir = uv.fs_mkdtemp(vim.fs.joinpath(vim.fs.dirname(path), '.compos-md-XXXXXX'))
  if not dir then
    return 'Could not stage a Markdown edit.'
  end
  local tmp = vim.fs.joinpath(dir, 'edit')
  local ok, problem = pcall(function()
    if uv.fs_realpath(dir) ~= dir or not same(original, uv.fs_lstat(path)) then
      return stale
    end
    local staged = stage(path, tmp, original, body)
    if not staged then
      return 'Could not stage a Markdown edit.'
    end
    if
      not valid()
      or not same(original, uv.fs_lstat(path))
      or uv.fs_realpath(path) ~= path
      or uv.fs_realpath(tmp) ~= tmp
      or not same(staged, uv.fs_lstat(tmp))
    then
      return stale
    end
    local _, err = buffers(path)
    if err then
      return err
    end
    if not uv.fs_rename(tmp, path) then
      return 'Could not save the Markdown edit.'
    end
  end)
  if uv.fs_realpath(dir) == dir then
    uv.fs_unlink(tmp)
    uv.fs_rmdir(dir)
  end
  if not ok then
    return 'Could not verify the Markdown edit. Refresh before continuing.'
  end
  return problem
end

-- Store only reversible deltas for the last eight files, never a rendered
-- buffer or a document on disk. A different revision invalidates both stacks.
local function apply(group, path, st, request, valid)
  if not valid() then
    return stale
  end
  local refresh, err = buffers(path)
  if not refresh then
    return err
  end
  local raw = read(path, st)
  if not raw then
    return stale
  end
  local h = { group = group.id, path = path, undo = {}, redo = {} }
  local index
  for i, old in ipairs(history) do
    if old.path == path then
      index = i
      if old.group == group.id and same(old.stamp, st) and old.hash == vim.fn.sha256(raw) then
        h = old
      end
      break
    end
  end
  local direction = request.direction
  local delta
  if direction then
    delta = h[direction][#h[direction]]
    if not delta then
      return 'No matching Markdown edit to ' .. direction .. '.'
    end
  else
    delta, err = edit(raw, request.snapshot, request.line, request.replacement)
    if not delta then
      return err
    end
  end
  local before, after = delta.before, delta.after
  if direction == 'undo' then
    before, after = after, before
  end
  if before == after then
    return
  end
  local body = raw:sub(1, delta.at - 1) .. after .. raw:sub(delta.at + #before)
  if #body > designer.max_md_bytes then
    return 'Edit exceeds the Markdown preview limit.'
  end
  err = save(path, st, body, valid)
  if err then
    return err
  end
  if direction then
    table.remove(h[direction])
  else
    h.redo = {}
  end
  local dest = direction == 'undo' and h.redo or h.undo
  dest[#dest + 1] = delta
  -- Keep a small worst-case memory bound even for very long table cells.
  if #dest > 20 then
    table.remove(dest, 1)
  end
  local bytes = 0
  for i = #dest, 1, -1 do
    bytes = bytes + #dest[i].before + #dest[i].after
    if bytes > designer.max_md_bytes * 2 then
      table.remove(dest, i)
    end
  end
  h.stamp, h.hash = uv.fs_lstat(path), vim.fn.sha256(body)
  if index then
    table.remove(history, index)
  end
  table.insert(history, 1, h)
  history[9] = nil
  for _, b in ipairs(refresh) do
    local autoread = vim.bo[b].autoread
    if autoread or (autoread == nil and vim.go.autoread) then
      pcall(vim.cmd.checktime, { args = { tostring(b) }, mods = { silent = true, noautocmd = true } })
    end
  end
end

local function run(group, path, request, valid, callback)
  local root = type(group) == 'table' and designer.root_group(group, path)
  local st = root and uv.fs_lstat(path)
  if
    not st
    or st.type ~= 'file'
    or st.nlink ~= 1
    or st.size > designer.max_md_bytes
    or path:find('[%c]')
    or vim.filetype.match({ filename = vim.fs.basename(path):lower() }) ~= 'markdown'
    or not uv.fs_access(path, 'W')
  then
    return callback('Choose a writable Markdown file inside the workspace.')
  end
  local snapshot, line = request.snapshot, request.line
  if
    not request.direction
    and (
      type(snapshot) ~= 'string'
      or #snapshot > designer.max_md_bytes
      or snapshot:find('\n… Preview truncated$')
      or type(line) ~= 'number'
      or line < 1
      or line % 1 ~= 0
    )
  then
    return callback('Choose a line in a complete Markdown preview.')
  end
  local finished = false
  files.edit(root, { path = path }, function(err, target)
    if finished then
      return
    end
    finished = true
    if err then
      return callback(err)
    end
    if target ~= path or not designer.root_group(group, path) or not same(st, uv.fs_lstat(path)) then
      return callback(stale)
    end
    local ok, problem = pcall(apply, group, path, st, request, valid)
    if not ok then
      return callback('Could not verify the Markdown edit. Refresh before continuing.')
    end
    callback(problem)
  end)
end

function M.toggle(group, path, snapshot, line, valid, callback)
  run(group, path, { snapshot = snapshot, line = line }, valid, callback)
end

function M.replace(group, path, snapshot, line, replacement, valid, callback)
  if
    type(replacement) ~= 'string'
    or #replacement > designer.max_md_bytes
    or replacement:find('[%z\1-\8\10-\31]')
  then
    return callback('The replacement must be one line.')
  end
  run(group, path, { snapshot = snapshot, line = line, replacement = replacement }, valid, callback)
end

function M.undo(group, path, valid, callback)
  run(group, path, { direction = 'undo' }, valid, callback)
end

function M.redo(group, path, valid, callback)
  run(group, path, { direction = 'redo' }, valid, callback)
end
return M
