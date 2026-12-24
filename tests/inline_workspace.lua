-- Public Neovim commands, Files and Agents over a real disposable daemon.
local api, uv = vim.api, vim.uv
local compos = require('compos')
local rpc = require('compos.rpc')
local chats = require('compos.chats')
local tasks = require('compos.tasks')

local function call(fn, ...)
  local args, done, err, data = { ... }
  args[#args + 1] = function(e, result)
    assert(not done, 'Repeated callback')
    done, err, data = true, e, result
  end
  fn(unpack(args))
  assert(
    vim.wait(15000, function()
      return done
    end, 10),
    'Compos timed out'
  )
  assert(not err, err)
  return data
end

local socket = assert(vim.env.COMPOS_NVIM_SOCKET, 'Use scripts/test-daemon.sh')
local resolved = assert(uv.fs_realpath(socket))
local root = vim.fs.dirname(vim.fs.dirname(resolved))
assert(root:match('/compos%-nvim%-test%.[%w]+$') and vim.fs.dirname(root) == uv.fs_realpath('/tmp'))
assert(resolved == root .. '/state/sock' and rpc.socket() == socket and uv.fs_lstat(socket).type == 'socket')
assert(uv.fs_realpath(vim.env.HOME) == root .. '/user')
assert(uv.fs_realpath(call(rpc.request, '(compos-home)')) == root .. '/home', 'Disposable daemon only')
local frame = '(list (current-buffer) (active-window) (window-list))'
local before = call(rpc.request, frame)
local work = assert(uv.fs_mkdtemp(root .. '/editor.XXXXXX'))
local group = call(tasks.create, 'Editor ' .. vim.fs.basename(work), work)
local stub = 'offline-' .. vim.fs.basename(work)
-- Keep summaries, compaction and both turns offline.
assert(call(rpc.request, [[(begin
  (set! chat-compact-percent 0)
  (set-symbol-value! 'chat-summary-turn! (lambda (b) #t))
  (let ((g ]] .. rpc.str(group.id) .. [[) (stub ]] .. rpc.str(stub) .. [[))
    (define-connector! stub '(backend "stub" script
      (((type chunk text "Use cotton for both trials."))
       ((type chunk text "Keep the camera fixed.")))))
    (write-file! (group-config-file g)
      (group-config--defaults-text (list 'cwd (group-cwd g) 'llm (list 'connector stub))))
    (group-config-load! g)
    (and (equal? (plist-get (llm-chat-bundle g) 'connector) stub)
         (equal? (plist-get (connector-config stub) 'backend) "stub"))))]]))

local path = work .. '/notes.md'
local disk = { 'Unselected first line', 'Old on disk', 'Unselected final line' }
local live = { disk[1], 'Unsaved trial 20 · denim', disk[3] }
assert(vim.fn.writefile(disk, path) == 0)
vim.o.columns, vim.o.lines = 180, 44
vim.cmd('runtime plugin/compos.lua')
compos.setup({
  refresh_ms = 60000,
  chat_ms = 60000,
  inbox = false,
  question_notifications = false,
  inline = { poll_ms = 100 },
})

local function board_ready(predicate)
  local ok = vim.wait(15000, function()
    local s = compos.status()
    return s.error or (s.active and s.online and not s.busy and s.group == group.name and predicate(s))
  end, 10)
  local s = compos.status()
  assert(ok and not s.error, vim.inspect(s))
end

compos.open(group.id, 'Files')
board_ready(function(s)
  return s.tab == 'Files' and s.counts.Files == 1 and s.selected and s.selected.id == path
end)
local board = api.nvim_get_current_tabpage()
assert(vim.b.compos_pane == 'board')
assert(vim.fn.maparg('<CR>', 'n', false, true).callback)()
assert(
  vim.wait(10000, function()
    return api.nvim_buf_get_name(0) == path
  end, 10),
  vim.inspect(compos.status())
)
local source, buf = api.nvim_get_current_tabpage(), api.nvim_get_current_buf()
assert(source ~= board and vim.bo[buf].buftype == '' and vim.bo[buf].modifiable)
assert(vim.fn.maparg('g!', 'n') == '<Plug>(ComposInlineAsk)', 'Files did not attach inline actions')
api.nvim_buf_set_lines(buf, 1, 2, false, { live[2] })
api.nvim_win_set_cursor(0, { 2, 3 })
local tick = api.nvim_buf_get_changedtick(buf)
local function expect(turn, answer)
  local done = vim.wait(15000, function()
    local s = compos.inline_status(buf)
    return s and (s.state == 'failed' or (s.state == 'complete' and s.turn == turn))
  end, 10)
  local s = compos.inline_status(buf)
  assert(done and s.state == 'complete' and s.text == answer, vim.inspect(s))
  assert(s.gid == group.id and s.row == 1 and not s.stale)
  assert(api.nvim_get_current_buf() == buf and vim.deep_equal(api.nvim_win_get_cursor(0), { 2, 3 }))
  assert(vim.bo[buf].modified and api.nvim_buf_get_changedtick(buf) == tick)
  assert(vim.deep_equal(api.nvim_buf_get_lines(buf, 0, -1, false), live))
  local ns = api.nvim_get_namespaces()['compos.inline.view']
  local marks = api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
  assert(#marks == 1 and marks[1][2] == 1 and vim.inspect(marks[1][4].virt_lines):find(answer, 1, true))
  return assert(s.id)
end

vim.cmd('ComposInline Which fabric should we test?')
local id = expect(1, 'Use cotton for both trials.')
local initial = call(chats.read, group.id, id)
assert(initial.connector == stub and initial.text:find(live[2], 1, true), initial.text)
for _, line in ipairs(disk) do
  assert(not initial.text:find(line, 1, true), 'The agent received unrelated or on-disk content')
end
vim.cmd('ComposReply follow What else should stay constant?')
local answer = 'Keep the camera fixed.'
assert(expect(2, answer) == id)
assert(#call(chats.list, group.id) == 1)
-- A newer chat in the same workspace must not become the target.
local other = call(rpc.request, '(chat-stable-id! (group-chat-make! ' .. rpc.str(group.id) .. '))')
assert(other and other ~= id)

vim.cmd('ComposReply chat')
board_ready(function(s)
  return s.tab == 'Agents'
    and s.counts.Agents == 2
    and s.selected
    and s.selected.kind == 'chat'
    and s.selected.id == id
    and s.active_chat_id == id
end)
assert(api.nvim_get_current_tabpage() == board and vim.b.compos_pane == 'detail')
assert(
  vim.wait(10000, function()
    return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find(answer, 1, true)
  end, 10),
  'Agents did not display the inline conversation'
)
vim.cmd('ComposClose')
assert(api.nvim_get_current_tabpage() == source and api.nvim_get_current_buf() == buf)
assert(compos.inline_status(buf).id == id)
vim.cmd('ComposReply insert')
assert(vim.deep_equal(api.nvim_buf_get_lines(buf, 0, -1, false), { live[1], live[2], answer, live[3] }))
assert(not compos.inline_status(buf))
vim.cmd('silent undo')
assert(vim.deep_equal(api.nvim_buf_get_lines(buf, 0, -1, false), live) and vim.bo[buf].modified)
assert(vim.deep_equal(vim.fn.readfile(path), disk))
assert(call(chats.read, group.id, id).turns == 2)
assert(vim.deep_equal(before, call(rpc.request, frame)), 'The native Compos desktop frame changed')
print('Inline Files, unsaved text, native follow-up, Agents round trip and one-step undo passed')
