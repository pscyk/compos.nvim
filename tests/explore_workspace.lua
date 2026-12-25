-- Public Explore commands over a private Compos daemon. Both chats use a verified offline stub.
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
local work = assert(uv.fs_mkdtemp(root .. '/explore.XXXXXX'))
local group = call(tasks.create, 'Explore test ' .. vim.fs.basename(work), work)
local stub = 'offline-' .. vim.fs.basename(work)
-- Keep summaries, compaction and both turns offline.
assert(call(rpc.request, [[(begin
  (set! chat-compact-percent 0)
  (set-symbol-value! 'chat-summary-turn! (lambda (b) #t))
  (let ((g ]] .. rpc.str(group.id) .. [[) (stub ]] .. rpc.str(stub) .. [[))
    (define-connector! stub '(backend "stub" script
      (((type chunk text "Take the shaded path."))
       ((type chunk text "The bay is nearby.")))))
    (write-file! (group-config-file g)
      (group-config--defaults-text (list 'cwd (group-cwd g) 'llm (list 'connector stub))))
    (group-config-load! g)
    (and (equal? (plist-get (llm-chat-bundle g) 'connector) stub)
         (equal? (plist-get (connector-config stub) 'backend) "stub"))))]]))

local directory = work .. '/Dashboard'
local path = directory .. '/explore.md'
local function pane(name)
  for _, window in ipairs(api.nvim_tabpage_list_wins(0)) do
    if vim.b[api.nvim_win_get_buf(window)].compos_pane == name then
      return window
    end
  end
end
local function content(name)
  local window = assert(pane(name), 'No ' .. name .. ' pane')
  return table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(window), 0, -1, false), '\n')
end
local function press(name, key)
  local window = assert(pane(name), 'No ' .. name .. ' pane')
  api.nvim_set_current_win(window)
  assert(vim.fn.maparg(key, 'n', false, true).callback, 'Missing ' .. key .. ' in ' .. name)
  api.nvim_feedkeys(vim.keycode(key), 'mx', false)
end
local function ready(predicate)
  local ok = vim.wait(12000, function()
    local s = compos.status()
    return s.error or s.active and s.online and not s.busy and s.group == group.name and predicate(s)
  end, 10)
  local s = compos.status()
  assert(ok and not s.error, vim.inspect(s))
end
local function selection(index, photo, text)
  local s = compos.status()
  assert(s.tab == 'Explore' and s.explore.index == index and s.explore.photo == photo, vim.inspect(s))
  assert(content('board'):find(text, 1, true), content('board'))
end
vim.o.columns, vim.o.lines = 200, 48
vim.cmd('runtime plugin/compos.lua')
compos.setup({
  refresh_ms = 1000,
  chat_ms = 300,
  inbox = false,
  question_notifications = false,
  inline = { poll_ms = 100 },
})

-- No collection exists yet. A plan is a draft, with no implicit dispatch or file creation.
compos.open(group.id, 'Open')
ready(function(s)
  return s.tab == 'Open'
end)
vim.cmd('ComposExplore Plan a day trip')
assert(compos.status().tab == 'Explore' and content('composer'):find('Plan a day trip', 1, true))
assert(not uv.fs_stat(path) and #call(chats.list, group.id) == 0)
press('composer', 'q')

assert(uv.fs_mkdir(directory, 448))
for _, photo in ipairs({ 'longtails.jpg', 'shopfronts.jpg' }) do
  assert(uv.fs_copyfile('examples/phuket/Dashboard/images/' .. photo, directory .. '/' .. photo))
end
local first = { '## Harbour', '', 'A quiet pier.', '' }
local second = {
  '## Old Town',
  '',
  '**Day two** Walk',
  '',
  '![Boats](longtails.jpg)',
  '![Stores](shopfronts.jpg)',
  '',
  '[Field guide](https://example.org/guide)',
  '',
  'Meet at the square.',
  '',
}
local function collection(a, b)
  return vim.list_extend(vim.list_extend({ '# A short trip', '' }, a), b)
end
local initial = collection(first, second)
assert(vim.fn.writefile(initial, path) == 0)
compos.open(group.id, 'Explore')
ready(function(s)
  return s.explore and s.explore.path == path and s.counts.Explore == 2
end)
local board = api.nvim_get_current_tabpage()
assert(pane('rail') and pane('board') and pane('detail'))
assert(content('rail'):find('Old Town', 1, true))
selection(1, 1, 'Harbour')
press('rail', 'j')
selection(2, 1, 'Old Town')
press('rail', 'k')
selection(1, 1, 'Harbour')
press('rail', 'j')
local selected = assert(compos.status().selected).id
press('rail', '<CR>')
assert(api.nvim_get_current_win() == pane('board'))
press('board', ']f')
selection(2, 2, 'Stores')
press('board', '[f')
selection(2, 1, 'Boats')
press('board', ']f')
selection(2, 2, 'Stores')

-- Route the real picker through local stubs. No browser starts.
local opened, picked
vim.ui.open = function(target)
  opened = target
  return {}
end
vim.ui.select = function(items, opts, cb)
  assert(#items == 1 and opts.prompt:find('Old Town', 1, true))
  assert(opts.format_item(items[1]):find('Field guide', 1, true))
  picked = true
  cb(items[1], 1)
end
press('board', 'gx')
assert(picked and opened == 'https://example.org/guide')
opened = nil
local resources = vim.split(content('board'), '\n')
local row = assert(vim.iter(ipairs(resources)):find(function(_, line)
  return line:find('Field guide', 1, true)
end))
api.nvim_win_set_cursor(pane('board'), { row, 0 })
press('board', '<CR>')
assert(opened == 'https://example.org/guide')

press('board', 'i')
local draft = content('composer')
local source_line = vim.fn.index(initial, '## Old Town') + 1
assert(draft:find('Selected item: Old Town (line ' .. source_line .. ')', 1, true), draft)
assert(draft:find('Visible photo: Stores (shopfronts.jpg)', 1, true), draft)
assert(not draft:find('Harbour', 1, true))
press('composer', '<C-s>')
assert(compos.status().error and #call(chats.list, group.id) == 0, 'An unchanged draft was sent')
local question = 'Which route has shade?'
local composer = api.nvim_win_get_buf(pane('composer'))
api.nvim_buf_set_lines(composer, -2, -1, false, { 'Request: ' .. question })
-- A disk edit after the draft was prepared invalidates its displayed photo.
local revised = vim.deepcopy(initial)
revised[vim.fn.index(initial, second[6]) + 1] = '![Market](shopfronts.jpg)'
assert(vim.fn.writefile(revised, path) == 0)
press('composer', '<C-s>')
assert((compos.status().error or ''):find('changed', 1, true), 'Stale photo context accepted')
assert(content('composer'):find(question, 1, true) and #call(chats.list, group.id) == 0)
assert(vim.fn.writefile(initial, path) == 0)
press('composer', '<C-s>')
ready(function(s)
  return s.tab == 'Explore'
    and s.counts.Agents == 1
    and not pane('composer')
    and content('detail'):find('Take the shaded path.', 1, true)
end)
selection(2, 2, 'Stores')
-- A streamed chunk can precede turn completion. Verify the settled chat
-- and the exact selected ID before testing connector identity.
local chosen = assert(compos.status().active_chat_id)
local reply
for _ = 1, 100 do
  reply = call(chats.read, group.id, chosen)
  if reply.turns == 1 and reply.state ~= 'working' then
    break
  end
  vim.wait(20)
end
assert(reply.id == chosen and reply.turns == 1 and reply.state ~= 'working', vim.inspect(reply))
local sent = call(chats.list, group.id)
assert(
  #sent == 1 and sent[1].id == chosen and sent[1].connector == stub and reply.connector == stub,
  vim.inspect({ expected = stub, actual = sent, selected = chosen })
)
assert(
  reply.turns == 1
    and reply.text:find(question, 1, true)
    and reply.text:find('Stores (shopfronts.jpg)', 1, true),
  reply.text
)

-- Simulate an agent moving an item and its photo. No manual refresh.
second[5], second[6] = second[6], second[5]
second[10] = 'Meet at the museum.'
local changed = collection(second, first)
assert(vim.fn.writefile(changed, path) == 0)
ready(function(s)
  return s.explore
    and s.explore.index == 1
    and s.explore.photo == 1
    and content('board'):find('Meet at the museum.', 1, true)
end)
assert(compos.status().selected.id == selected)
selection(1, 1, 'Stores')

local layout = vim.fn.winlayout()
press('board', 'e')
assert(
  vim.wait(7000, function()
    return api.nvim_buf_get_name(0) == path
  end, 10),
  vim.inspect(compos.status())
)
assert(vim.bo.modifiable and vim.bo.buftype == '' and api.nvim_get_current_tabpage() ~= board)
assert(api.nvim_win_get_cursor(0)[1] == vim.fn.index(changed, '## Old Town') + 1)
assert(vim.fn.exists(':ComposReply') == 2 and vim.fn.maparg('g!', 'n') == '<Plug>(ComposInlineAsk)')
vim.cmd('ComposInline Give this stop a short description')
assert(
  vim.wait(12000, function()
    local status = compos.inline_status()
    return status and status.state == 'complete' and status.text == 'Take the shaded path.'
  end, 10),
  vim.inspect(compos.inline_status())
)
local inline = compos.inline_status()
assert(inline.gid == group.id and inline.id ~= sent[1].id)
assert(call(chats.read, group.id, inline.id).connector == stub)
vim.cmd('ComposReply dismiss')
assert(not vim.bo.modified and vim.deep_equal(vim.fn.readfile(path), changed))
local offset = vim.fn.index(changed, 'Meet at the museum.')
assert(offset >= 0)
api.nvim_buf_set_lines(0, offset, offset + 1, false, { 'Meet by the steps.' })
vim.cmd('silent write')
vim.cmd('quit')
ready(function(s)
  return s.tab == 'Explore'
    and s.selected
    and s.selected.id == selected
    and content('board'):find('Meet by the steps.', 1, true)
end)
assert(api.nvim_get_current_tabpage() == board and vim.deep_equal(vim.fn.winlayout(), layout))
selection(1, 1, 'Stores')
compos.close()
assert(vim.deep_equal(call(rpc.request, frame), before), 'Explore changed the desktop')
print('Explore draft, item and photo navigation, links, agent, refresh and editor round trip passed')
