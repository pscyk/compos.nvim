-- Local fixture and stubbed dirty checks only. No daemon or real workspace.
local api, uv = vim.api, vim.uv
local checklist = require('compos.checklist')
local files = require('compos.files')
local root = assert(uv.fs_realpath(assert(uv.fs_mkdtemp(vim.fn.tempname() .. ' checkbox.XXXXXX'))))
local group = { id = 'g', dir = root }
local path = root .. '/My list [1].md'
local function write(file, raw)
  local fd = assert(uv.fs_open(file, 'w', 384))
  assert(uv.fs_write(fd, raw, 0) == #raw)
  uv.fs_close(fd)
end
local function read()
  local fd = assert(uv.fs_open(path, 'r', 0))
  local body = assert(uv.fs_read(fd, uv.fs_fstat(fd).size, 0))
  uv.fs_close(fd)
  return body
end
local rpc = require('compos.rpc')
local dirty, delay, pending, failure
rpc.request = function(expr, cb)
  assert(expr:find('buffer%-modified'))
  if delay then
    pending = cb
  else
    cb(failure, dirty or false)
  end
end
local valid = true
local function current()
  return valid
end
local calls, error_text
local function result(err)
  calls = calls + 1
  assert(calls == 1)
  error_text = err
end
local function toggle(line, snapshot, other)
  calls, error_text = 0, nil
  checklist.toggle(
    group,
    other or path,
    snapshot or files.preview(group, { path = path }),
    line,
    current,
    result
  )
  if not delay then
    assert(calls == 1)
  end
  return error_text
end
local function undo(g)
  calls, error_text = 0, nil
  checklist.undo(g or group, path, current, result)
  assert(calls == 1)
  return error_text
end
local function redo()
  calls, error_text = 0, nil
  checklist.redo(group, path, current, result)
  assert(calls == 1)
  return error_text
end
local function replace(line, replacement, snapshot)
  calls, error_text = 0, nil
  checklist.replace(
    group,
    path,
    snapshot or files.preview(group, { path = path }),
    line,
    replacement,
    current,
    result
  )
  if not delay then
    assert(calls == 1)
  end
  return error_text
end

local function fire()
  pending(nil, false)
  pending(nil, false)
  assert(calls == 1 and error_text)
  delay, pending = nil, nil
end

assert(checklist.checked('- [ ] review') == false and checklist.checked('  * [X] review') == true)
assert(checklist.checked('1. [x] done') and checklist.checked('+ [ ] another') == false)
for _, line in ipairs({
  '- [ ]',
  '- [!] no',
  '- [ ]   ',
  'a [x] no',
  '`- [ ] example`',
  '- [x]no',
  '- [✗] no',
  '- [ ] a\n- [x] b',
}) do
  assert(checklist.checked(line) == nil)
end
local orig = '# 研究\r\n\r\n- [ ] Repeat ✓\r\n- [ ] Repeat ✓\n  * [X] child\r\n\n\tTail'
local first = orig:gsub('\r\n%- %[%s%] Repeat ✓\n', '\r\n- [x] Repeat ✓\n')
write(path, orig)
local inode = uv.fs_stat(path)
assert(not toggle(4))
assert(read() == first, read())
assert(uv.fs_stat(path).mode == inode.mode)
assert(undo({ id = 'other', dir = root }) and read() == first)
assert(not undo() and read() == orig and undo())
assert(not toggle(5) and read() == orig:gsub('%[X%]', '[ ]'))
assert(not undo() and read() == orig)
assert(toggle(1) and toggle(0) and toggle(100) and toggle(2.4) and read() == orig)
assert(toggle(3, '# 研究\n\n- [ ] Different') and read() == orig)
dirty = true
assert(toggle(3):find('Compos') and read() == orig)
dirty = false
failure = 'Offline'
assert(toggle(3) == failure and read() == orig)
failure = nil

for _, body in ipairs({
  '```markdown\n- [ ] code\n```\n',
  '~~~\n- [x] code\n~~~',
  '<!--\n- [ ] hidden\n-->',
  '\n    - [ ] code\n',
  '---\n- [ ] front matter\n---',
}) do
  write(path, body)
  assert(toggle(2) and read() == body, body)
end
write(path, '- [ ] task\n' .. string.rep('x', 33000))
assert(toggle(1) and read():sub(1, 5) == '- [ ]')
write(path, orig)
assert(uv.fs_symlink(path, root .. '/alias.md'))
assert(toggle(3, nil, root .. '/alias.md') and read() == orig)
assert(uv.fs_link(path, root .. '/hard.md'))
assert(toggle(3) and read() == orig)
uv.fs_unlink(root .. '/hard.md')

-- The dirty check yields. Re-check selection, file identity and editor state.
delay = true
toggle(3)
valid = false
fire()
valid = true
assert(read() == orig)
delay = true
toggle(3)
write(root .. '/replacement', orig)
assert(uv.fs_rename(root .. '/replacement', path))
fire()
assert(read() == orig)
delay = true
toggle(3)
local b = api.nvim_create_buf(true, false)
api.nvim_buf_set_name(b, root .. '/alias.md')
api.nvim_buf_set_lines(b, 0, -1, false, { 'Unsaved' })
local before = api.nvim_get_current_buf()
fire()
assert(read() == orig and vim.bo[b].modified and api.nvim_get_current_buf() == before)
api.nvim_buf_delete(b, { force = true })

assert(not toggle(4))
write(path, first .. '\nManual edit')
assert(undo() and read() == first .. '\nManual edit')
write(path, orig)
local existing = vim.fn.bufadd(path)
vim.fn.bufload(existing)
assert(not toggle(4))
assert(api.nvim_get_current_buf() == before and not vim.bo[existing].modified)
assert(api.nvim_buf_get_lines(existing, 3, 4, false)[1]:find('%[x%]'))
api.nvim_buf_delete(existing, { force = true })
-- Deltas use physical row and byte offsets. Variable-length edits near
-- the top cannot shift a later checkbox on undo or redo.
local source = '# Figures\r\n\r\n| run | score |\r\n| --- | --- |\n| A | 12 |\r\n| A | 12 |\n\n- [ ] rerun'
local updated = source:gsub('| A | 12 |\n', '| B | 23.5 |\n')
local longer = updated:gsub('# Figures', '# Experiment scores ✓')
local done = longer:gsub('%[ %]', '[x]')
write(path, source)
assert(uv.fs_chmod(path, tonumber('640', 8)))
local xattr = vim.fn.has('mac') == 1 and '/usr/bin/xattr'
if xattr then
  assert(vim.system({ xattr, '-w', 'user.compos.test', 'metadata', path }):wait().code == 0)
end
local start = uv.fs_stat(path)
assert(not replace(6, '| B | 23.5 |') and read() == updated)
assert(not replace(1, '# Experiment scores ✓') and read() == longer)
assert(not toggle(8) and read() == done)
assert(not undo() and read() == longer)
assert(not undo() and read() == updated)
assert(not undo() and read() == source)
assert(undo() and read() == source)
assert(not redo() and read() == updated)
assert(not redo() and read() == longer)
assert(not redo() and read() == done)
assert(redo() and read() == done)
if xattr then
  local attr = vim.system({ xattr, '-p', 'user.compos.test', path }):wait()
  assert(attr.code == 0 and vim.trim(attr.stdout) == 'metadata')
end
local finish = uv.fs_stat(path)
assert(finish.mode == start.mode and finish.gid == start.gid and finish.uid == start.uid)
assert(not undo() and read() == longer)
assert(not replace(2, 'Priority') and redo())
local changed = read()
assert(replace(4, 'first\nsecond') and replace(1, 'bad\r') and replace(6, 'a\0b'))
assert(replace(6, nil) and replace(18, 'phantom') and replace(1, 'new', source))
assert(read() == changed)
assert(not replace(8, '') and not undo() and read() == changed)
assert(not replace(2, '') and read() == longer and not undo() and read() == changed)

-- Failures do not consume history, modify a replaced file or leave staging files.
local old_sync = uv.fs_fsync
uv.fs_fsync = function()
  return nil
end
assert(replace(1, 'error') and read() == changed)
uv.fs_fsync = old_sync
assert(not undo() and read() == longer)
local old_rename = uv.fs_rename
uv.fs_rename = function()
  return nil
end
assert(redo() and read() == longer)
uv.fs_rename = old_rename
assert(not redo() and read() == changed)
uv.fs_fsync = function(fd)
  write(path, 'manual edit')
  return old_sync(fd)
end
assert(replace(2, 'new') and read() == 'manual edit')
uv.fs_fsync = old_sync
assert(undo() and redo() and read() == 'manual edit')
assert(vim.fn.glob(root .. '/.compos-md-*') == '')

-- Bounded in-memory history rejects old revisions, including after recreation.
write(path, '0')
for i = 1, 23 do
  assert(not replace(1, tostring(i)))
end
for i = 1, 20 do
  assert(not undo() and read() == tostring(23 - i))
end
assert(undo() and read() == '3')
assert(not redo() and read() == '4')
write(root .. '/new', '4')
assert(uv.fs_rename(root .. '/new', path))
assert(undo() and redo() and read() == '4')
assert(vim.fn.delete(root, 'rf') == 0)
print('Guarded Markdown checklist tests passed')
