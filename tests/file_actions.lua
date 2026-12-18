-- Use a real Snacks checkout with a disposable folder. No daemon or models.
local api, uv = vim.api, vim.uv
vim.opt.rtp:prepend(assert(vim.env.COMPOS_SNACKS))
require('snacks').setup({
  picker = { enabled = true },
  explorer = { enabled = true, replace_netrw = false, trash = false },
  notifier = { enabled = false },
})
local cwd = vim.fn.getcwd()
local root = vim.fn.tempname() .. ' workspace'
assert(vim.fn.mkdir(root) == 1)
root = assert(uv.fs_realpath(root))
local function write(name, line)
  assert(vim.fn.writefile({ line or name }, root .. '/' .. name) == 0)
end
write('alpha.md')
write('existing.md')
local group = { id = 'grp:1', name = 'Temporary', dir = root }
local state = require('compos.state')
state.load = function()
  return { groups = {} }
end
state.save = function()
  return true
end
local tasks = require('compos.tasks')
local requests, dirty, pending = 0, false
tasks.list = function(cb)
  requests = requests + 1
  cb(nil, { group })
end
tasks.list_tasks = function(_, cb)
  cb(nil, {})
end
require('compos.chats').list = function(_, cb)
  cb(nil, {})
end
require('compos.rpc').request = function(expr, cb)
  assert(expr:find('buffer%-modified'))
  if pending then
    pending = cb
  else
    cb(nil, dirty)
  end
end
local s = require('compos.controller').new({ refresh_ms = 60000, chat_ms = 60000 })
s:open(group.id, 'Files')
local board = s.wins.board
local function expect(predicate, label)
  assert(vim.wait(1800, predicate, 10), label .. ' ' .. tostring(s.error) .. ' current ' .. vim.bo.filetype)
end
local function press(key)
  assert(board == api.nvim_get_current_win(), 'focus left the board')
  api.nvim_feedkeys(vim.keycode(key), 'mx', false)
end
local function answer(key, value)
  local input, confirm = vim.ui.input, Snacks.picker.util.confirm
  local asked
  Snacks.picker.util.confirm = function(message, callback)
    assert(message:find(s.file.name, 1, true))
    asked = true
    if value == 'y' then
      callback()
    end
  end
  vim.ui.input = function(opts, callback)
    assert(opts.default == s.file.name)
    asked = true
    callback(value)
  end
  press(key)
  Snacks.picker.util.confirm, vim.ui.input = confirm, input
  assert(asked, s.error or 'missing prompt')
end
assert(s.file.name == 'alpha.md')
assert(vim.wo[board].statusline:find('rename'))

press('d')
expect(function()
  return Snacks.picker.get({ source = 'select' })[1] ~= nil
end, 'missing delete confirmation')
local dialog = Snacks.picker.get({ source = 'select' })[1]
assert(dialog:current().item == 'No')
dialog:action('confirm')
expect(function()
  return api.nvim_get_current_win() == board
end, 'delete cancellation')
vim.wait(20)
answer('d', 'n')
assert(uv.fs_stat(root .. '/alpha.md'))
answer('r', '../escape.md')
assert(s.error and s.error:find('single filename'))
answer('r', 'existing.md')
assert(s.error and s.error:find('already exists'))
dirty = true
answer('d', 'y')
assert(s.error and s.error:find('unsaved'))
dirty = false
local buf = vim.fn.bufadd(s.file.path)
vim.fn.bufload(buf)
api.nvim_buf_set_lines(buf, 0, -1, false, { 'unsaved' })
answer('d', 'y')
assert(s.error and s.error:find('unsaved Neovim') and uv.fs_stat(s.file.path))
api.nvim_buf_delete(buf, { force = true })
pending = true
answer('r', 'stale.md')
s:change_tab('Open')
pending(nil, false)
pending = nil
assert(not uv.fs_stat(root .. '/stale.md'))
s:change_tab('Files')
pending = true
answer('d', 'y')
assert(uv.fs_rename(s.file.path, root .. '/old'))
write('alpha.md')
pending(nil, false)
pending = nil
assert(s.error and s.error:find('File changed') and uv.fs_stat(s.file.path))
assert(uv.fs_unlink(root .. '/old'))
answer('r', 'fresh name.md')
expect(function()
  return s.file.name == 'fresh name.md'
end, 'rename failed')
assert(not uv.fs_stat(root .. '/alpha.md'))
assert(vim.fn.readfile(s.file.path)[1] == 'alpha.md')
assert(s.file.text:find('alpha.md'))
answer('d', 'y')
expect(function()
  return s.file.name == 'existing.md'
end, 'delete failed')
assert(not uv.fs_stat(root .. '/fresh name.md'))
local function tree()
  press('E')
  expect(function()
    local p = Snacks.picker.get({ source = 'explorer' })[1]
    return p
      and p:cwd() == root
      and p:current()
      and p:current().file == root .. '/existing.md'
      and p.list.win.win == api.nvim_get_current_win()
  end, 'explorer selection missing')
  assert(vim.fn.getcwd() == cwd)
  assert(api.nvim_win_get_config(0).relative ~= '')
end
tree()
write('added.md')
api.nvim_feedkeys('q', 'mx', false)
expect(function()
  return api.nvim_get_current_win() == board and #s.files == 2
end, 'tree close did not refresh')
-- Keep a tab to the right. Native :q would otherwise switch to that
-- unrelated editor when the file was opened after the board.
local original_close = vim.o.tabclose
local page = s.page
vim.cmd.tabnew()
local right = api.nvim_get_current_tabpage()
api.nvim_set_current_tabpage(page)
local before = api.nvim_list_tabpages()
local function quit_file()
  expect(function()
    return api.nvim_get_current_tabpage() ~= page and api.nvim_buf_get_name(0) == root .. '/existing.md'
  end, 'file did not open in a new tab')
  vim.cmd.quit()
  expect(function()
    return api.nvim_get_current_win() == board and api.nvim_get_current_tabpage() == page
  end, 'lost Files board')
  assert(vim.deep_equal(api.nvim_list_tabpages(), before), 'changed unrelated tabs')
  assert(s.file.path == root .. '/existing.md')
end
for _, close in ipairs({ '', 'left', 'uselast', 'left,uselast' }) do
  vim.o.tabclose = close
  press('e')
  quit_file()
  assert(vim.o.tabclose == close)
end
vim.o.tabclose = ''
tree()
api.nvim_feedkeys(vim.keycode('<CR>'), 'mx', false)
quit_file()
vim.o.tabclose = original_close
api.nvim_set_current_tabpage(right)
vim.cmd.tabclose()
assert(api.nvim_get_current_win() == board)
assert(vim.fn.getcwd() == cwd)
press('R')
assert(requests == 2)
s:change_tab('Open')
press('r')
assert(requests == 3)
s:detach()
require('compos.layout').cleanup(s)
vim.fn.delete(root, 'rf')
print('Snacks file actions and workspace navigation passed')
