-- Exercise real window geometry and command dispatch against local sample data.
-- All RPCs and open actions are replaced before the project is loaded.
local api = vim.api
local c = require('compos')
local controller = require('compos.controller')
local explore = require('compos.explore')
local layout = require('compos.layout')
local state = require('compos.state')
local groups = require('compos.tasks')
local chats = require('compos.chats')
local root = assert(vim.uv.fs_realpath('examples/phuket'))
local group = { id = 'grp:sample', name = 'Phuket', dir = root }
local available = {}
local s
state.load = function()
  return { groups = {} }
end
state.save = function()
  return true
end
local dirty = false
require('compos.rpc').request = function(expr, cb)
  -- A tracked first save checks for an unsaved desktop edit.
  assert(expr:find('(buffer-modified? p)', 1, true), 'Unexpected RPC')
  return cb(nil, dirty)
end
groups.list = function(cb)
  cb(nil, available)
end
groups.list_tasks = function(_, cb)
  cb(nil, {}, {}, {})
end
chats.list = function(_, cb)
  cb(nil, { { id = 'chat:unrelated', title = 'Other task', state = 'working' } })
end
chats.read = function(_, id, cb)
  assert(s.tab ~= 'Explore', 'Should not select another task in Explore')
  cb(nil, { id = id, title = 'Other task', state = 'idle', text = 'Other' })
end
local old_new = controller.new
controller.new = function(cfg)
  s = old_new(cfg)
  return s
end
require('compos.media').sync = function() end
local opened = {}
vim.ui.open = function(url)
  opened[#opened + 1] = url
end
vim.o.columns, vim.o.lines = 196, 54
vim.o.showtabline = 0
vim.o.mouse = 'a'
vim.cmd('runtime plugin/compos.lua')
c.setup({ inbox = false, question_notifications = false, refresh_ms = 60000, chat_ms = 60000 })
local function keys(input)
  api.nvim_feedkeys(vim.keycode(input), 'mx', false)
end
local function resize(columns, lines)
  vim.o.columns, vim.o.lines = columns, lines
  layout.resize(s)
  s:render()
end
local function board()
  return table.concat(api.nvim_buf_get_lines(s.buffers.board, 0, -1, false), '\n')
end
local function target(kind, index)
  for _, entry in ipairs(s.items.board) do
    if entry.kind == kind and entry.index == index and not entry.hero then
      return entry
    end
  end
end

-- A missing workspace must leave the project picker usable.
vim.cmd.ComposExplore()
assert(c.status().tab == 'Projects', vim.inspect(c.status()))
explore.list(s)
explore.detail(s)
assert(not explore.activate(s, 'board'))
s:switch(nil, 'Explore')
assert(c.status().tab == 'Projects')
c.close()
-- Creating a scratch plan leaves the filesystem alone until :write.
local tmp = assert(vim.uv.fs_realpath(assert(vim.uv.fs_mkdtemp(vim.fn.tempname() .. '.XXXXXXXX'))))
local temporary = { id = 'grp:empty', name = 'Empty', dir = tmp }
available = { temporary }
vim.cmd.ComposExplore()
local path = tmp .. '/Dashboard/explore.md'
local function guarded()
  for _, event in ipairs({ 'BufWriteCmd', 'FileWriteCmd', 'FileAppendCmd' }) do
    assert(#api.nvim_get_autocmds({ buffer = api.nvim_get_current_buf(), event = event }) == 1, event)
  end
end
local function typed(cmd)
  api.nvim_feedkeys(vim.keycode(':' .. cmd .. '<CR>'), 'tx', false)
  vim.v.errmsg = ''
end
explore.edit(s)
guarded()
assert(api.nvim_buf_get_name(0) == path)
dirty = true
typed('silent! write!')
assert(vim.bo.modified and not vim.uv.fs_lstat(tmp .. '/Dashboard'))
dirty = false
vim.cmd('quit!')
assert(not vim.uv.fs_stat(tmp .. '/Dashboard'))
explore.edit(s)
-- A partial first save would create an incomplete collection. Refuse
-- writes to the plan itself but still allow range exports elsewhere.
for _, cmd in ipairs({ 'silent! 1write', 'silent! 1write!', 'silent! 1write! >> %' }) do
  typed(cmd)
  assert(vim.bo.modified and not vim.uv.fs_lstat(tmp .. '/Dashboard'))
  assert(not vim.b.compos_conflict)
  guarded()
end
local ok, reason = pcall(vim.cmd, '1write!')
assert(not ok and tostring(reason):find('Save the full plan', 1, true), tostring(reason))
assert(not tostring(reason):find('ComposConflict diff', 1, true))
local excerpt = tmp .. '/first line.md'
vim.cmd('silent 1write! ' .. vim.fn.fnameescape(excerpt))
assert(vim.deep_equal(vim.fn.readfile(excerpt), { '# Empty' }) and not vim.uv.fs_lstat(tmp .. '/Dashboard'))
local copy = tmp .. '/copy.md'
vim.cmd('silent write ' .. vim.fn.fnameescape(copy))
assert(vim.uv.fs_stat(copy) and not vim.uv.fs_stat(tmp .. '/Dashboard'))
guarded()
vim.cmd('silent write')
guarded()
assert(vim.uv.fs_stat(path) and vim.fn.readfile(path)[1] == '# Empty')
vim.cmd('quit')
vim.cmd('bwipeout! ' .. vim.fn.bufnr(path))
assert(vim.uv.fs_unlink(path))
explore.edit(s)
local sentinel = tmp .. '/unrelated.md'
vim.fn.writefile({ 'Sentinel' }, sentinel)
assert(vim.uv.fs_symlink(sentinel, path))
-- This must also protect an interactive write with errors suppressed.
typed('silent! write!')
assert(vim.fn.readfile(sentinel)[1] == 'Sentinel' and vim.bo.modified)
assert(vim.uv.fs_lstat(path).type == 'link')
local draft = api.nvim_get_current_buf()
vim.cmd('quit!')
if api.nvim_buf_is_valid(draft) then
  api.nvim_buf_delete(draft, { force = true })
end
assert(vim.uv.fs_unlink(path))

-- A plan arriving before the first save is a conflict for full, partial
-- and append writes. Reloading it must not detach the shared write guard.
explore.edit(s)
guarded()
vim.fn.writefile({ 'external' }, path)
for _, cmd in ipairs({ 'silent! 1write!', 'silent! 1write! >> %', 'silent! write!' }) do
  typed(cmd)
  assert(vim.bo.modified and vim.deep_equal(vim.fn.readfile(path), { 'external' }))
end
vim.cmd('silent undo')
assert(not vim.bo.modified)
vim.cmd('ComposConflict reload')
vim.wait(10)
assert(vim.fn.getline(1) == 'external')
guarded()
api.nvim_buf_set_lines(0, 0, -1, true, { 'a local edit' })
vim.fn.writefile({ 'changed again' }, path)
typed('silent! write!')
assert(
  vim.bo.modified and vim.fn.getline(1) == 'a local edit' and vim.fn.readfile(path)[1] == 'changed again'
)
vim.cmd('quit!')
c.close()
vim.fn.delete(tmp, 'rf')
available = { group }
vim.cmd.ComposExplore()
assert(s.tab == 'Explore' and s.explore and s.group.id == group.id)
assert(s.wins.rail == api.nvim_get_current_win() and layout.valid(s, 'detail'))
assert(#s.explore.doc.items >= 4 and not s.chat)
assert(board():find('Google Maps', 1, true) and board():find('Wikipedia', 1, true) and #opened == 0)
-- All three surfaces keep the selected item and restore the user's focus.
for _, surface in ipairs({ 'rail', 'board', 'detail' }) do
  assert(layout.focus(s, surface))
  keys('i')
  assert(s.compose and s.compose.explore and s.compose.explore.scope:find('Longtails', 1, true), surface)
  assert(s.compose.id == nil, 'Do not use another task for a collection request')
  keys('q')
  assert(api.nvim_get_current_win() == s.wins[surface], 'Lost focus on ' .. surface)
end
layout.focus(s, 'rail')
keys('j')
assert(s.explore.index == 2 and board():find('Old Town', 1, true))
keys('k<CR>')
assert(s.explore.index == 1 and api.nvim_get_current_win() == s.wins.board)
local win = s.wins.board
vim.wo[win].signcolumn = 'yes:2'
s:draw('board')
vim.cmd.redraw()
local offset = vim.fn.getwininfo(win)[1].textoff
assert(offset >= 2)
local entry = assert(target('explore_photo', 2))
local function click(line, col, screen)
  return explore.activate(s, 'board', { line = line, column = col + 1, wincol = screen + 1 })
end
assert(not click(entry.top, 0, offset - 1))
assert(click(entry.top, entry.col, offset + entry.col))
assert(s.explore.photo == 2)
local last = assert(target('explore_photo', 4))
assert(click(last.line, last.first, offset + last.col))
assert(s.explore.photo == 4)
assert(not click(1, 0, offset))
local link = assert(target('explore_link', 1))
local body = api.nvim_buf_line_count(s.buffers.board)
assert(not click(body, 3, offset + 3))
assert(#opened == 0)
-- Feed a native mouse to the actual mapping, including the gutter offset.
vim.cmd.redraw()
local pos = vim.fn.screenpos(win, body, 4)
assert(pos.row > 0 and pos.col > 0, vim.inspect(pos))
api.nvim_input_mouse('left', 'press', '', 0, pos.row - 1, pos.col - 1)
-- nvim -l does not run a TUI event loop. Consume the mouse event and
-- dispatch that event through the real buffer-local mapping.
local m = vim.fn.getchar(0)
assert(type(m) == 'string', 'expected a mouse event')
api.nvim_feedkeys(m, 'mx', false)
api.nvim_input_mouse('left', 'release', '', 0, pos.row - 1, pos.col - 1)
local rel = vim.fn.getchar(0)
if type(rel) == 'string' then
  api.nvim_feedkeys(rel, 'mx', false)
end
assert(api.nvim_win_get_cursor(win)[1] == body)
assert(#opened == 0)
assert(click(link.line, 2, offset + 2) and #opened == 1 and opened[1]:find('google.com/maps', 1, true))
-- An asynchronous picker result must not follow the cursor to another item.
local selection
vim.ui.select = function(choices, _, cb)
  selection = function()
    cb(choices[1])
  end
end
keys('gx')
assert(selection)
keys(']i')
selection()
assert(#opened == 1 and s.explore.index == 2)
keys('[i')
vim.wo[win].signcolumn = 'no'
resize(78, 24)
assert(not layout.valid(s, 'rail') and not s.explore.listing)
keys('<BS>')
assert(s.explore.listing and board():find('Old Town', 1, true))
keys('j<CR>')
assert(s.explore.index == 2 and not s.explore.listing and board():find('Old Town', 1, true))
resize(150, 38)
assert(layout.valid(s, 'rail') and layout.valid(s, 'detail'))
keys('gO')
assert(s.tab == 'Overview' and not vim.fn.maparg(']i', 'n', false, true).callback)
keys('gV')
assert(s.tab == 'Explore' and s.explore.index == 2)
assert(#opened == 1)
c.close()
assert(vim.v.errmsg == '', vim.v.errmsg)
print('Explore empty group, native mouse, text offsets, links, narrow index and keyboard passed')
