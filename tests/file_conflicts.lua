-- Native Neovim write paths with a disconnected or controlled second editor.
local api, uv, fn = vim.api, vim.uv, vim.fn
local files, rpc = require('compos.files'), require('compos.rpc')
local root = assert(uv.fs_realpath(assert(uv.fs_mkdtemp(fn.tempname() .. ' conflict.XXXXXX'))))
local folder = root .. '/project'
assert(uv.fs_mkdir(folder, 448))
local alias = root .. '/alias'
assert(uv.fs_symlink(folder, alias))
local conflicts = require('compos.file_conflicts')
local session = { group = { id = 'grp:fixture', dir = folder }, config = { refresh_ms = 60000 } }
local board = api.nvim_get_current_win()
local notices = {}
vim.notify = function(body)
  notices[#notices + 1] = body
end
local function noticed(needle)
  local msg = notices[#notices] or ''
  assert(msg:find(needle, 1, true), msg)
end
local function disk(path, line)
  if line then
    assert(fn.writefile({ line }, path) == 0)
  end
  return fn.readfile(path)[1]
end
local function edit(value)
  api.nvim_buf_set_lines(0, 0, -1, true, { value })
end
local function text()
  return table.concat(api.nvim_buf_get_lines(0, 0, -1, true), '\n')
end
local function open(path)
  files.tabedit(path, session)
  assert(api.nvim_buf_get_name(0) == path and fn.exists(':ComposConflict') == 2)
  return api.nvim_get_current_buf()
end
local function blocked(needle, command)
  local before, win = text(), api.nvim_get_current_win()
  local ok, err = pcall(vim.cmd, command or 'silent! write!')
  assert(not ok and tostring(err):find(needle, 1, true), vim.inspect({ ok, err, needle }))
  assert(before == text() and api.nvim_get_current_win() == win)
end
-- A top-level :silent! can suppress a BufWritePre error and still
-- write the file. Exercise the command line itself, outside pcall.
local function typed(command)
  api.nvim_feedkeys(vim.keycode(':' .. command .. '<CR>'), 'tx', false)
end
local function held(command, path)
  local before, old, buf = text(), fn.readfile(path, 'b'), api.nvim_get_current_buf()
  typed(command)
  assert(api.nvim_get_current_buf() == buf and text() == before and vim.bo.modified)
  assert(vim.deep_equal(fn.readfile(path, 'b'), old), 'The conflicting write reached disk: ' .. command)
end
local function diff(arg)
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  vim.cmd('ComposConflict diff' .. (arg and ' ' .. arg or ''))
  assert(api.nvim_get_current_win() ~= win and vim.bo.buftype == 'nofile')
  assert(not vim.bo.modifiable and not vim.bo.swapfile and not vim.bo.modeline)
  local preview = text()
  api.nvim_feedkeys('q', 'mx', false)
  assert(api.nvim_get_current_win() == win and api.nvim_get_current_buf() == buf)
  return preview
end
local function event(name)
  api.nvim_exec_autocmds(name, { buffer = api.nvim_get_current_buf(), modeline = false })
end
local function close()
  vim.cmd('quit')
  assert(api.nvim_get_current_win() == board and fn.exists(':ComposConflict') == 0)
end

-- Real missing socket. The dashboard and unrelated buffers keep their behavior.
rpc.setup({ socket = root .. '/missing.sock' })
local path = folder .. '/a #100% β.md'
disk(path, 'before')
open(path)
edit('offline edits')
vim.cmd('silent write')
assert(disk(path) == 'offline edits' and not vim.bo.modified)
close()
local dirty = false
rpc.request = function(expr, cb)
  assert(expr:find('buffer%-modified'))
  cb(nil, dirty and expr:find('buffer%-text') and 'Compos draft\n' or dirty)
end

-- Simultaneous edits, including atomic replacement, with identical byte count.
local tracked = open(path)
edit('my draft')
local old = uv.fs_stat(path)
local next_path = folder .. '/from-agent'
disk(next_path, 'external save')
assert(uv.fs_utime(next_path, old.atime.sec, old.mtime.sec))
assert(uv.fs_rename(next_path, path))
assert(uv.fs_stat(path).ino ~= old.ino and uv.fs_stat(path).size == old.size)
local win = api.nvim_get_current_win()
event('CursorHold')
local count = #notices
event('FocusGained')
assert(count == #notices and win == api.nvim_get_current_win() and vim.bo.modified)
noticed('Disk revision changed')
blocked('Disk revision changed', 'write')
blocked('Disk revision changed')
vim.cmd('ComposConflict reload')
noticed('Unsaved Neovim edits kept')
assert(text() == 'my draft' and disk(path) == 'external save')
vim.cmd('ComposConflict resolve')
noticed('Review this disk revision')
dirty = true
event('CursorHold')
blocked('Compos has unsaved edits', 'silent! update')
local d = diff()
for _, value in ipairs({ '-my draft', '+external save', '+Compos draft' }) do
  assert(d:find(value, 1, true), d)
end
assert(not diff('disk'):find('Compos draft', 1, true))
assert(not diff('compos'):find('external save', 1, true))
vim.cmd('ComposConflict resolve')
noticed('Compos has unsaved edits')
dirty = false
disk(path, 'an even newer version')
vim.cmd('ComposConflict resolve')
noticed('Review this disk revision')
blocked('Disk revision changed')
assert(diff():find('+an even newer version', 1, true))
edit('the merge')
vim.cmd('ComposConflict resolve')
assert(vim.bo.modified and disk(path) == 'an even newer version')
vim.cmd('silent write!')
assert(not vim.bo.modified and disk(path) == 'the merge')

-- A native reload fires BufUnload as well. The next write must still be checked.
disk(path, 'reloaded content')
vim.cmd('ComposConflict reload')
vim.wait(10)
assert(text() == 'reloaded content' and not vim.bo.modified and fn.exists(':ComposConflict') == 2)
assert(api.nvim_get_current_buf() == tracked and api.nvim_get_current_win() == win)
api.nvim_cmd({ cmd = 'file', args = { path }, magic = { bar = false, file = false } }, {})
assert(fn.exists(':ComposConflict') == 2, 'Renaming a file to itself dropped the guard')
edit('my copy')
local moved = folder .. '/renamed.md'
assert(uv.fs_rename(path, moved))
blocked('renamed or deleted')
assert(diff():find('Last disk snapshot', 1, true))
assert(
  vim.bo.modified and text() == 'my copy' and disk(moved) == 'reloaded content' and not uv.fs_lstat(path)
)
local backup = folder .. '/copy.txt'
vim.cmd('silent write ' .. fn.fnameescape(backup))
assert(disk(backup) == 'my copy' and vim.bo.modified)
blocked('renamed or deleted')
assert(uv.fs_symlink(moved, path))
blocked('unsafe')
held('silent! write!', moved)
held('silent! update', moved)
held('silent! 1write!', moved)
held('silent! write! >> %', moved)
assert(disk(moved) == 'reloaded content')
assert(uv.fs_unlink(path))
vim.cmd('silent saveas ' .. fn.fnameescape(folder .. '/rescued.txt'))
assert(disk(folder .. '/rescued.txt') == 'my copy' and not uv.fs_lstat(path))
close()

-- A symlink to the parent can identify a missing leaf even when realpath
-- has no result. Treat the alternate spelling as the same guarded source.
local literal = '/deleted [id] #100% *.md'
local deleted = folder .. literal
disk(deleted, 'original')
local deleted_buf = open(deleted)
edit('dirty')
assert(uv.fs_unlink(deleted))
assert(not conflicts.allow(deleted_buf, alias .. literal))
typed('silent! write! ' .. fn.fnameescape(alias .. literal))
assert(not uv.fs_lstat(deleted) and vim.bo.modified and text() == 'dirty')
local other = '/a different [id] #100% *.md'
typed('silent! write ' .. fn.fnameescape(alias .. other))
assert(disk(folder .. other) == 'dirty' and vim.bo.modified and not uv.fs_lstat(deleted))
api.nvim_buf_delete(0, { force = true })
assert(api.nvim_get_current_win() == board)

-- Missing files may be created once. Path lookup never creates a directory.
local new = folder .. '/Dashboard/explore.md'
local prepared = 0
files.tabedit(new, session, {
  prepare_first_write = function(target)
    assert(target == new)
    prepared = prepared + 1
    assert(uv.fs_mkdir(folder .. '/Dashboard', 448))
    return true
  end,
})
vim.cmd.tcd(fn.fnameescape(folder))
local function handlers()
  return #api.nvim_get_autocmds({
    event = 'BufWriteCmd',
    buffer = api.nvim_get_current_buf(),
    group = 'ComposFileConflicts',
  })
end
assert(handlers() == 1 and not uv.fs_lstat(folder .. '/Dashboard'))
edit('draft copy')
vim.cmd('silent write preview-copy.md')
assert(handlers() == 1 and disk(folder .. '/preview-copy.md') == 'draft copy' and prepared == 0)
local alternate = alias .. '/Dashboard/explore.md'
dirty = true
typed('silent! write!')
assert(not conflicts.allow(api.nvim_get_current_buf(), alternate))
typed('silent! write! ' .. fn.fnameescape(alternate))
assert(prepared == 0 and not uv.fs_lstat(folder .. '/Dashboard') and vim.bo.modified)
dirty = false
edit('new document')
typed('silent! write ' .. fn.fnameescape(alternate))
assert(disk(new) == 'new document' and handlers() == 1)
edit('v2')
vim.cmd('silent write')
assert(disk(new) == 'v2' and handlers() == 1 and prepared == 1 and not vim.b.compos_conflict)
assert(uv.fs_unlink(new))
edit('more')
blocked('renamed or deleted')
api.nvim_buf_delete(0, { force = true })
assert(api.nvim_get_current_win() == board)
local fresh = folder .. '/new.md'
open(fresh)
edit('draft')
disk(fresh, 'created elsewhere')
blocked('Disk revision changed')
assert(disk(fresh) == 'created elsewhere')
api.nvim_buf_delete(0, { force = true })
assert(api.nvim_get_current_win() == board)

-- Detect a replacement that arrives while the write's post hooks run.
local racing = folder .. '/race.txt'
disk(racing, 'old')
api.nvim_create_autocmd('BufWritePost', {
  pattern = 'race.txt',
  once = true,
  callback = function()
    disk(racing, 'another writer')
  end,
})
open(racing)
edit('my write')
vim.cmd('silent write')
assert(disk(racing) == 'another writer' and text() == 'my write')
edit('next local edit')
blocked('Disk revision changed')
api.nvim_buf_delete(0, { force = true })
assert(api.nvim_get_current_win() == board)

-- Relative event paths, format flags, partial copies and append writes.
local under = folder .. '/current [item] # %.md'
disk(under, 'v1')
open(under)
vim.cmd.tcd(fn.fnameescape(folder))
local writes = { BufWritePre = 0, BufWritePost = 0 }
api.nvim_create_autocmd({ 'BufWritePre', 'BufWritePost' }, {
  buffer = 0,
  callback = function(ev)
    writes[ev.event] = writes[ev.event] + 1
  end,
})
for _, value in ipairs({ 'v2', 'v3' }) do
  edit(value)
  typed('silent! write')
  assert(disk(under) == value and not vim.bo.modified and handlers() == 1 and not vim.b.compos_conflict)
end
assert(writes.BufWritePre == 2 and writes.BufWritePost == 2)
disk(under, 'changed externally')
vim.cmd('ComposConflict reload')
vim.wait(10)
assert(text() == 'changed externally' and handlers() == 1 and not vim.b.compos_conflict)
edit('after reload')
vim.cmd('silent write')
assert(disk(under) == 'after reload' and not vim.b.compos_conflict)
api.nvim_buf_set_lines(0, 0, -1, true, { 'line one', 'line two', 'line three' })
local dest = folder .. '/copy # % [brackets].txt'
vim.cmd('silent write ++ff=dos ' .. fn.fnameescape(dest))
assert(fn.readfile(dest, 'b')[1] == 'line one\r' and vim.bo.modified)
vim.cmd('silent 2,3write! ' .. fn.fnameescape(dest))
vim.cmd('silent 1write >> ' .. fn.fnameescape(dest))
assert(vim.deep_equal(fn.readfile(dest), { 'line two', 'line three', 'line one' }))
assert(disk(under) == 'after reload' and vim.bo.modified)
vim.cmd('silent write')
close()

-- Native permission, copy and filesystem errors are not disk conflicts.
local normal = folder .. '/normal.md'
disk(normal, 'original')
open(normal)
edit('local text')
local function ordinary_failure(cmd, code)
  local ok, err = pcall(vim.cmd, cmd)
  assert(not ok and tostring(err):find(code, 1, true), tostring(err))
  assert(
    not tostring(err):find('ComposConflict diff', 1, true) and vim.b.compos_conflict == nil,
    tostring(err)
  )
  assert(vim.bo.modified and disk(normal) == 'original' and handlers() == 1)
end
ordinary_failure('silent write ' .. fn.fnameescape(folder .. '/preview-copy.md'), 'E13')
ordinary_failure('silent write ' .. fn.fnameescape(folder .. '/missing/copy.md'), 'E212')
vim.bo.readonly = true
ordinary_failure('silent write', 'E45')
vim.bo.readonly = false
vim.cmd('silent write')
assert(disk(normal) == 'local text')
close()

-- Opening an existing Neovim buffer must compare its literal path, not a glob.
local wildcard = folder .. '/[id]*?.md'
disk(wildcard, 'before')
api.nvim_cmd({ cmd = 'edit', args = { wildcard }, magic = { file = false, bar = false } }, {})
vim.bo.autoread = false
disk(wildcard, 'after')
open(wildcard)
assert(text() == 'before' and vim.b.compos_conflict)
edit('edited')
blocked('Disk revision changed')
held('silent! write!', wildcard)
assert(disk(wildcard) == 'after')
vim.cmd('quit')
assert(api.nvim_get_current_win() == board and vim.bo.modified)
api.nvim_buf_delete(0, { force = true })

-- A zero-byte source already open in Neovim is an exact match.
local empty = folder .. '/empty.md'
assert(fn.writefile({}, empty, 'b') == 0)
api.nvim_cmd({ cmd = 'edit', args = { empty }, magic = { file = false, bar = false } }, {})
open(empty)
assert(not vim.b.compos_conflict)
edit('first')
vim.cmd('silent write')
assert(disk(empty) == 'first' and not vim.b.compos_conflict)
vim.cmd('quit')
assert(api.nvim_get_current_win() == board)
vim.cmd('enew')

-- A file initially missing its final newline is read with 'noeol'.
-- With 'fixeol', native writes can add that newline while 'eol' stays off.
for _, case in ipairs({
  { 'default', true, '', true },
  { 'preserve', false, '', false },
  { 'binary-opt', true, ' ++bin', false },
}) do
  local target = folder .. '/' .. case[1] .. '.txt'
  assert(fn.writefile({ 'before' }, target, 'b') == 0)
  open(target)
  assert(not vim.bo.eol and vim.bo.fixeol)
  vim.bo.fixeol = case[2]
  for _, line in ipairs({ 'after', 'v2' }) do
    edit(line)
    vim.cmd('silent write' .. case[3])
    local expected = case[4] and { line, '' } or { line }
    assert(vim.deep_equal(fn.readfile(target, 'b'), expected) and not vim.b.compos_conflict)
  end
  close()
end

-- ++ settings affect the saved bytes without changing local options.
for i, case in ipairs({ { '++ff=mac', 'café\rafter\r' }, { '++enc=latin1', 'caf\233\nafter\n' } }) do
  local target = folder .. '/format-' .. i .. '.txt'
  disk(target, 'before')
  open(target)
  for _ = 1, 2 do
    api.nvim_buf_set_lines(0, 0, -1, true, { 'café', 'after' })
    vim.cmd('silent write ' .. case[1])
    local fd = assert(uv.fs_open(target, 'r', 0))
    assert(uv.fs_read(fd, 64, 0) == case[2] and not vim.b.compos_conflict)
    uv.fs_close(fd)
  end
  close()
end

-- get_offset may include a potential newline on an exact-limit source.
local boundary = folder .. '/boundary.md'
assert(fn.writefile({ string.rep('x', 512 * 1024) }, boundary, 'b') == 0)
api.nvim_cmd({ cmd = 'edit', args = { boundary }, magic = { file = false, bar = false } }, {})
open(boundary)
assert(not vim.bo.eol and not vim.b.compos_conflict)
vim.cmd('quit')
vim.cmd('enew')

-- Oversize and binary snapshots require a separate explicit acknowledgement.
for i, value in ipairs({ string.rep('A', 513 * 1024), 'bin\0ary' }) do
  local data = folder .. '/external-' .. i
  disk(data, 'before')
  open(data)
  edit('local')
  local fd = assert(uv.fs_open(data, 'w', 384))
  assert(uv.fs_write(fd, value, 0) == #value)
  uv.fs_close(fd)
  blocked('Disk revision changed')
  local shown = diff()
  assert(shown:find('No text compared', 1, true) and shown:find('Disk metadata only', 1, true))
  vim.cmd('ComposConflict resolve')
  noticed('resolve external')
  blocked('Disk revision changed')
  vim.cmd('ComposConflict resolve external')
  noticed('Disk metadata acknowledged')
  assert(uv.fs_stat(data).size == #value and vim.bo.modified)
  vim.cmd('silent write!')
  assert(disk(data) == 'local')
  close()
end

-- An older callback cannot clear a newer daemon conflict or move focus.
local pending
local probe = rpc.request
local function defer(_, cb)
  pending = cb
end
local remote = folder .. '/remote.txt'
disk(remote, 'saved')
open(remote)
edit('local')
rpc.request = defer
event('CursorHold')
assert(pending)
rpc.request = probe
dirty = true
blocked('Compos has unsaved edits')
held('silent! write!', remote)
held('silent! update', remote)
held('silent! wall!', remote)
pending(nil, false)
rpc.request = function(_, cb)
  cb('disconnected')
end
blocked('Compos has unsaved edits')
assert(disk(remote) == 'saved')
dirty = false
rpc.request = probe
vim.cmd('silent write')
assert(disk(remote) == 'local')
rpc.request = defer
vim.cmd('ComposConflict diff')
close()
pending(nil, 'late answer')
assert(api.nvim_get_current_win() == board and fn.exists(':ComposConflict') == 0)
rpc.request = probe
open(remote)
edit('after timeout')
local cancelled = false
rpc.request = function(_, _, opts)
  assert(opts.timeout_ms <= 200)
  return function()
    cancelled = true
  end
end
local started = uv.hrtime()
vim.cmd('silent write')
assert(cancelled and (uv.hrtime() - started) / 1e6 < 1000 and disk(remote) == 'after timeout')
close()
fn.delete(root, 'rf')
print('File conflicts, unsaved edits, offline writes, external replacement and rename protection passed')
