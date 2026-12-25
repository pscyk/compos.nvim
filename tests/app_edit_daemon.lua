-- Exercise native editing through the real socket, with no network, account or
-- model. Reject every daemon except the one created by scripts/test-daemon.sh.
local api, uv = vim.api, vim.uv
local rpc = require('compos.rpc')
local edit = require('compos.app_edit')
local function eval(expr)
  local done, err, reply
  rpc.request(expr, function(e, data)
    assert(not done, 'Repeated callback')
    done, err, reply = true, e, data
  end)
  assert(
    vim.wait(15000, function()
      return done
    end, 5),
    'No response from test daemon'
  )
  assert(not err, err)
  return reply
end
local socket = assert(vim.env.COMPOS_NVIM_SOCKET)
local path = assert(uv.fs_realpath(socket))
local root = vim.fs.dirname(vim.fs.dirname(path))
assert(vim.env.COMPOS_TEST_DAEMON_PID and root:match('/compos%-nvim%-test%.[%w]+$'))
assert(vim.fs.dirname(root) == uv.fs_realpath('/tmp') and path == root .. '/state/sock')
assert(uv.fs_realpath(vim.env.HOME) == root .. '/user' and rpc.socket() == socket)
assert(uv.fs_realpath(eval('(compos-home)')) == root .. '/home', 'Disposable daemon only')

local desktop =
  '(list (frame-list) (current-buffer) (active-window) (window-list) (window-point (active-window)))'
local before = eval(desktop)
local scratch, original = '*nvim-edit-note*', 'one café\n日本語 β\nWithout final newline'
local file = root .. '/app note.txt'
local file_text = 'Saved file\nSecond line\n'
local function disk()
  return table.concat(vim.fn.readfile(file, 'b'), '\n')
end
assert(vim.fn.writefile(vim.split(file_text, '\n'), file, 'b') == 0 and disk() == file_text)
local note = rpc.str(scratch)
local function remote()
  return eval('(buffer-text ' .. note .. ')')
end
assert(eval([[(begin
  (define-command "nvim-test-edit-note" "Open an ordinary editable app note"
    (lambda ()
      (let ((b ]] .. note .. [[))
        (unless (buffer-known? b) (buffer-set-text! b ]] .. rpc.str(original) .. [[ #f))
        (switch-to-buffer! b)
        (goto-char! 0))))
  (define-command "nvim-test-edit-file" "Open a file on the disposable daemon"
    (lambda ()
      (visit ]] .. rpc.str(file) .. [[)
      ;; Keep the external disk write independent of the app buffer revision.
      (buffer-set-local! (current-buffer) 'auto-revert-exempt #t)
      (goto-char! 0)))
  #t)]]))
local live = require('compos.live')
vim.o.columns, vim.o.lines = 180, 46
vim.cmd('runtime plugin/compos.lua')
require('compos').setup({
  live = { graphics = false, layout = 'keep', refresh_ms = 60000 },
  inbox = false,
  question_notifications = false,
})
local origin = api.nvim_get_current_tabpage()
local source = api.nvim_get_current_buf()
api.nvim_buf_set_lines(source, 0, -1, false, { 'unsaved user text' })
local original_tick = api.nvim_buf_get_changedtick(source)
local function expect(label, predicate)
  local ok = vim.wait(12000, function()
    local st = live.status()
    return st.ready and not st.busy and predicate(st)
  end, 10)
  assert(ok, label .. ': ' .. vim.inspect(live.status()) .. ' / ' .. api.nvim_buf_get_name(0))
end
local function open(command, name, text)
  vim.cmd('ComposApp ' .. command)
  expect(command, function(st)
    local app = vim.b.compos_app
    return type(app) == 'table' and app.name == name and app.frame == st.frame and app.uid
  end)
  assert(vim.bo.buftype == 'acwrite' and vim.bo.modifiable and not vim.bo.readonly)
  assert(api.nvim_get_current_tabpage() ~= origin and vim.fn.maparg('i', 'n') == '')
  assert(not vim.bo.modified and not vim.bo.modeline and not vim.bo.swapfile)
  assert(edit.content(0) == text, vim.inspect(edit.content(0)))
  return api.nvim_get_current_buf(), vim.b.compos_app.uid
end
local function close()
  vim.cmd('ComposLiveClose')
  assert(
    vim.wait(5000, function()
      return not live.status().active and api.nvim_get_current_tabpage() == origin
    end, 10),
    'The app did not close'
  )
  assert(api.nvim_get_current_buf() == source and api.nvim_buf_get_changedtick(source) == original_tick)
  local deadline = uv.now() + 5000
  while not vim.deep_equal(eval(desktop), before) do
    assert(uv.now() < deadline, 'App changed the original Compos frame')
    vim.wait(30)
  end
end
local function keys(input)
  api.nvim_feedkeys(vim.keycode(input), 'mx', false)
end
local function refresh()
  vim.cmd('ComposRefresh')
  expect('Refresh', function()
    return true
  end)
end
local function conflict(expected)
  local ok, err = pcall(vim.cmd, 'write!')
  assert(not ok and tostring(err):find('Compos', 1, true), 'A stale edit was accepted: ' .. tostring(err))
  assert(vim.bo.modified and edit.content(0) == expected, 'A rejected write lost local text')
end
local function reload(text, uid)
  expect('Ready to reload', function()
    return true
  end)
  vim.cmd('ComposAppReload!')
  expect('Reload', function(st)
    return not st.conflict and not vim.bo.modified and edit.content(0) == text
  end)
  assert(vim.b.compos_app.uid == uid)
end

-- Keep Vim operators, registers, undo and exact end-of-file bytes. A remote
-- acknowledgement followed by an identical poll must not touch the undo tree.
local buf, uid = open('nvim-test-edit-note', scratch, original)
keys('gg0"qyiw')
assert(vim.fn.getreg('q') == 'one')
keys('gg0ciwtwo<Esc>')
local first = original:gsub('one', 'two')
assert(vim.bo.modified and edit.content(buf) == first and remote() == original)
vim.cmd('write')
assert(not vim.bo.modified and remote() == first)
local tick = api.nvim_buf_get_changedtick(buf)
refresh()
assert(api.nvim_buf_get_changedtick(buf) == tick)
keys('u')
assert(vim.bo.modified and edit.content(buf) == original and remote() == first)
keys('<C-r>')
assert(not vim.bo.modified and edit.content(buf) == first)
-- Two characters sharing a UTF-8 prefix exercise guarded byte deltas.
keys('gg$rë')
local second = first:gsub('é', 'ë')
assert(vim.bo.modified and edit.content(buf) == second)
vim.cmd('write')
assert(not vim.bo.modified and remote() == second)

-- Race an independent Scheme edit before the next poll. The version guard
-- must refuse even :write!, and only an explicit reload may drop the draft.
keys('gg0ciwlocal<Esc>')
local draft = edit.content(buf)
local incoming = second .. '\nChanged in Compos\n'
assert(eval('(begin (buffer-append! ' .. note .. ' ' .. rpc.str('\nChanged in Compos\n') .. ') #t)'))
conflict(draft)
assert(remote() == incoming)
vim.cmd('ComposRefresh')
expect('Remote conflict', function(st)
  return st.conflict
end)
assert(api.nvim_get_current_buf() == buf and vim.bo.modified and edit.content(buf) == draft)
vim.cmd('ComposAppDiff')
assert(vim.wait(5000, function()
  return vim.bo.filetype == 'diff'
end, 10))
local patch = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), '\n')
assert(not vim.bo.modifiable and not vim.bo.modeline)
assert(patch:find('-local cafë', 1, true) and patch:find('+Changed in Compos', 1, true), patch)
vim.cmd('quit')
expect('Back from diff', function(st)
  return st.conflict and api.nvim_get_current_buf() == buf
end)
vim.cmd('ComposAppReload')
vim.cmd('ComposLiveClose')
assert(live.status().active and vim.bo.modified and edit.content(buf) == draft)
reload(incoming, uid)
assert(vim.bo.endofline and remote() == incoming)

-- The daemon can revoke write access without changing the text version.
keys('gg0ciwnotallowed<Esc>')
assert(eval('(begin (buffer-set-read-only! ' .. note .. ' #t) #t)'))
conflict(edit.content(buf))
assert(remote() == incoming)
assert(eval('(begin (buffer-set-read-only! ' .. note .. ' #f) #t)'))
reload(incoming, uid)
close()

-- File-backed app buffers save through Compos. An external replacement on
-- disk blocks the remote edit too and cannot be overwritten by a force write.
local filebuf, fileuid = open('nvim-test-edit-file', file, file_text)
keys('gg0ciwUpdated<Esc>')
vim.cmd('write')
local updated = file_text:gsub('Saved', 'Updated')
local function daemon_file()
  return eval('(buffer-text ' .. rpc.str(file) .. ')')
end
assert(not vim.bo.modified and disk() == updated and daemon_file() == updated)
keys('gg0ciwPending<Esc>')
assert(vim.fn.writefile({ 'Other editor' }, file) == 0)
conflict(edit.content(filebuf))
assert(disk() == 'Other editor\n' and daemon_file() == updated)
reload(updated, fileuid)
assert(disk() == 'Other editor\n')
close()
print('Native Compos app: editing, undo, version conflict, reload, write revocation and file saves passed')

-- The second sample uses stock Scheme on both sides. Its photo is a local
-- asset, the map and reference are opt-in links, and notes are real text.
vim.cmd('ComposDemo notes')
expect('field notes', function()
  return #api.nvim_tabpage_list_wins(0) == 2 and vim.bo.buftype == 'acwrite'
end)
local note_id = vim.b.compos_app.uid
keys('gg0')
local first = api.nvim_get_current_line()
assert(first:find('Turquoise', 1, true))
keys('gg0yiw')
assert(vim.fn.getreg('"') == 'Turquoise')
keys('ciwAzure<Esc>')
assert(vim.bo.modified and api.nvim_get_current_line():find('Azure', 1, true))
vim.cmd('write')
keys('<C-w>h')
assert(vim.bo.readonly and not vim.bo.modifiable)
local reference = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), '\n')
assert(reference:find('Wikipedia', 1, true) and reference:find('Google Maps', 1, true), reference)
local opened = {}
local old_open = vim.ui.open
vim.ui.open = function(url)
  opened[#opened + 1] = url
end
local photo_win = api.nvim_get_current_win()
local function focused(win)
  local marks = vim.tbl_filter(function(m)
    return m.group == 'ComposAppFocus'
  end, vim.fn.getmatches(win or photo_win))
  if #marks == 0 then
    return ''
  end
  assert(#marks == 1 and not vim.wo.cursorline)
  local pos = marks[1].pos1
  return api.nvim_get_current_line():sub(pos[2], pos[2] + pos[3] - 1)
end
keys('gg]a')
assert(focused():find('Wikipedia', 1, true) and not focused():find('Maps', 1, true))
keys('<CR>]a')
assert(focused():find('Google Maps', 1, true) and not focused():find('Wikipedia', 1, true))
keys('<CR>')
vim.cmd('split')
assert(focused(0) == '' and focused() == '', 'A duplicate window inherited app focus')
vim.cmd('quit')
assert(focused():find('Google Maps', 1, true))
local photo = api.nvim_get_current_buf()
vim.cmd('enew')
assert(focused() == '' and not vim.wo.winbar:find('Compos', 1, true))
api.nvim_win_set_buf(photo_win, photo)
keys('gg]a')
assert(focused():find('Wikipedia', 1, true))
keys('<C-w>l')
assert(focused() == '', 'Link highlight survived leaving its split')
vim.ui.open = old_open
assert(
  #opened == 2 and opened[1] ~= opened[2] and opened[1]:match('^https://') and opened[2]:match('^https://'),
  vim.inspect(opened)
)
close()
vim.cmd('ComposDemo notes')
expect('reopened note', function()
  return vim.bo.buftype == 'acwrite'
end)
keys('gg0')
assert(vim.b.compos_app.uid == note_id and api.nvim_get_current_line():find('Azure', 1, true))
keys('gg0ciwTurquoise<Esc>')
vim.cmd('write')
assert(api.nvim_get_current_line() == first)
close()
print('Field notes sample preserved the editable scratch buffer, local photo and both web links')
