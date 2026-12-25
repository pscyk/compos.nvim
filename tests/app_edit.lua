-- No daemon. Drive actual Vim write commands, undo, close and hidden buffers.
local api = vim.api
local edit = require('compos.app_edit')
local original = api.nvim_get_current_win()
vim.cmd('vnew')
local buf, win = api.nvim_get_current_buf(), api.nvim_get_current_win()
local name = 'compos://app/23/notes'
api.nvim_buf_set_name(buf, name)
local bo = vim.bo[buf]
local global_undo = vim.go.undolevels
local sent, behavior, late, cancelled = {}, 'ok'
local function write(text, done)
  sent[#sent + 1] = text
  assert(edit.content(buf) == text)
  assert(not edit.replace(buf, 'remote race', false))
  if behavior == 'timeout' then
    late = done
    return function()
      cancelled = true
    end
  elseif behavior == 'throw' then
    error('socket closed')
  elseif behavior == 'sync' then
    return done()
  end
  vim.defer_fn(function()
    if behavior == 'edit' then
      api.nvim_buf_set_lines(buf, 0, 1, true, { 'newer edit' })
    end
    done(behavior == 'conflict' and 'version conflict' or nil)
    done('duplicate acknowledgement')
  end, 8)
end

edit.attach(buf, write, 500)
assert(bo.buftype == 'acwrite' and bo.bufhidden == 'hide' and bo.modifiable)
assert(not (bo.readonly or bo.modeline or bo.undofile or bo.swapfile or bo.fixendofline))
local undo = bo.undolevels
for _, text in ipairs({ '', '\n', 'one', 'one\n', 'β\nहिन्दी\n\n', 'one\r\ntwo\r\n', 'One\nTwo' }) do
  assert(edit.replace(buf, text, true))
  assert(
    edit.content(buf) == text and not bo.modified,
    vim.inspect({ text, edit.content(buf), bo.modified, bo.endofline })
  )
  assert(bo.undolevels == undo and vim.go.undolevels == global_undo)
end
assert(not edit.replace(buf, 'unsupported\0bytes', true))
assert(edit.content(buf) == 'One\nTwo')
local function fail(cmd, reason)
  local ok, err = pcall(vim.cmd, cmd)
  assert(not ok and tostring(err):find(reason, 1, true), vim.inspect({ cmd, ok, err }))
  assert(api.nvim_get_current_win() == win and api.nvim_get_current_buf() == buf)
  assert(bo.modified and api.nvim_buf_get_name(buf) == name)
end
vim.cmd('normal! GAcafé')
assert(bo.modified and edit.content(buf) == 'One\nTwocafé')
assert(not edit.replace(buf, 'remote', false))
assert(not edit.replace(buf, 'remote', true))
local alt = vim.fn.fnameescape(vim.fn.tempname())
for _, cmd in ipairs({
  'silent! saveas! ' .. alt,
  'silent! file ' .. alt,
  'write ' .. alt,
  'silent! write! ' .. alt,
  '1write!',
  '1write! >> ' .. alt,
  'write ++ff=dos',
}) do
  fail(cmd, 'Compos')
  assert(#sent == 0 and not vim.uv.fs_stat(alt))
end

behavior = 'conflict'
fail('wq', 'version conflict')
fail('silent! wq!', 'version conflict')
behavior = 'throw'
fail('write', 'socket closed')
behavior = 'timeout'
edit.attach(buf, write, 15)
fail('write', 'timed out')
assert(cancelled and late)
late()
assert(bo.modified)
behavior = 'ok'
edit.attach(buf, write, 500)
vim.cmd('silent write')
assert(#sent == 5 and sent[5] == 'One\nTwocafé' and not bo.modified)
assert(edit.replace(buf, sent[5], false))
vim.cmd('silent undo')
assert(edit.content(buf) == 'One\nTwo' and bo.modified)
vim.cmd('silent redo')
assert(edit.content(buf) == sent[5] and not bo.modified)
-- A remote baseline must not become an undoable local change.
assert(edit.replace(buf, 'Remote\nBody\n', false))
vim.cmd('silent undo')
assert(edit.content(buf) == 'Remote\nBody\n' and not bo.modified)
bo.endofline = false
assert(not edit.replace(buf, 'Remote\nBody\n', false) and bo.modified)
behavior = 'sync'
vim.cmd('write')
assert(sent[#sent] == 'Remote\nBody' and not bo.modified)
vim.cmd('normal! ggIedit ')
behavior = 'edit'
fail('wq', 'Newer local edits')
assert(edit.content(buf) == 'newer edit\nBody')
vim.cmd('hide')
assert(api.nvim_buf_is_loaded(buf) and bo.modified and api.nvim_get_current_win() == original)
vim.cmd('vert sbuffer ' .. buf)
win = api.nvim_get_current_win()
behavior = 'ok'
vim.cmd('wq')
assert(not api.nvim_win_is_valid(win) and api.nvim_get_current_win() == original)
assert(sent[#sent] == 'newer edit\nBody' and not bo.modified)
api.nvim_buf_delete(buf, { force = true })
print('Compos app writes, EOL, native undo, rejection, concurrent changes and :wq passed')
