-- Integration with a disposable Compos daemon. No prompt is dispatched.
-- COMPOS_NVIM_SOCKET=... nvim --headless -u NONE -i NONE -n --cmd 'set rtp^=.' -l tests/dashboard.lua
local api, uv = vim.api, vim.uv
local rpc = require('compos.rpc')
local tasks = require('compos.tasks')
local compos = require('compos')
local socket = assert(vim.env.COMPOS_NVIM_SOCKET, 'Set a disposable COMPOS_NVIM_SOCKET')
assert(rpc.socket() == socket and uv.fs_realpath(socket), 'Invalid test socket')

local function call(fn, ...)
  local args, done, failure, result = { ... }
  table.insert(args, function(err, value)
    assert(not done, 'Repeated callback')
    done, failure, result = true, err, value
  end)
  fn(unpack(args))
  assert(
    vim.wait(15000, function()
      return done
    end, 5),
    'Compos timed out'
  )
  assert(not failure, failure)
  return result
end

local home = uv.fs_realpath(call(rpc.request, '(compos-home)'))
assert(
  home
    and (
      home:match('^/private/tmp/')
      or home:match('^/tmp/')
      or vim.startswith(home, uv.fs_realpath(uv.os_tmpdir()) .. '/')
    ),
  'Refusing a non-temporary Compos home'
)
local tmp = assert(uv.fs_mkdtemp(vim.fs.joinpath(uv.os_tmpdir(), 'compos-dashboard.XXXXXX')))
local root = assert(uv.fs_realpath(tmp))
vim.env.XDG_STATE_HOME = root .. '/.state'
assert(vim.startswith(vim.fn.stdpath('state'), root .. '/'), 'Navigation state must be isolated')
local chats = require('compos.chats')
chats.send = function()
  error('Dashboard test must never dispatch a prompt')
end
chats.assign = chats.send
local frame = '(list (current-buffer) (active-window) (window-list))'
local before = call(rpc.request, frame)
local group = call(tasks.create, 'Dashboard Spec ' .. vim.fs.basename(root), root)
local path = root .. '/Notes ± # | %.md'
assert(vim.fn.writefile({ 'Original' }, path) == 0)

vim.cmd('runtime plugin/compos.lua')
vim.o.columns, vim.o.lines = 185, 42
local config = { refresh_ms = 30000, chat_ms = 10000 }
compos.setup(config)
local original = api.nvim_get_current_tabpage()

local function pane(name)
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    if vim.b[api.nvim_win_get_buf(w)].compos_pane == name then
      return w
    end
  end
end

local function content(name)
  local win = assert(pane(name), 'Missing pane ' .. name)
  local buf = api.nvim_win_get_buf(win)
  return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
end

-- Drive the installed buffer mappings, supplying only answers to UI prompts.
local function press(name, key, ...)
  local win = assert(pane(name), 'Missing pane ' .. name)
  api.nvim_set_current_win(win)
  local answers = { ... }
  vim.ui.input = function(opts, cb)
    assert(#answers > 0, 'Unexpected prompt ' .. opts.prompt)
    cb(table.remove(answers, 1))
  end
  local map = vim.fn.maparg(key, 'n', false, true)
  assert(map.callback, 'Missing key ' .. key .. ' in ' .. name)
  map.callback()
  assert(#answers == 0, 'Unused input for ' .. key)
end

local function expect(label, predicate)
  local ok = vim.wait(15000, function()
    local status = compos.status()
    return status.error or (not status.busy and predicate(status))
  end, 5)
  local status = compos.status()
  assert(ok and not status.error, label .. ' ' .. vim.inspect(status))
  return status
end

vim.cmd('Compos ' .. group.name)
expect('Open workspace', function(s)
  return s.active and s.online and s.group == group.name
end)
press('board', 'c', 'First task')
expect('Create task', function(s)
  return s.counts.Open == 1 and content('detail'):find('First task', 1, true)
end)
press('board', 'R', 'Edited task')
expect('Rename task', function()
  return content('detail'):find('Edited task', 1, true)
end)
press('board', 'N', 'Note from the dashboard')
expect('Append note', function()
  return content('detail'):find('Note from the dashboard', 1, true)
end)

local url = 'https://jobs.ashbyhq.com/example/' .. vim.fs.basename(root)
press('board', 'a', url, 'Sample role')
local job = expect('Track role', function(s)
  return s.tab == 'Pending' and s.counts.Pending == 1
end).selected
assert(job and job.kind == 'task' and content('detail'):find('Sample role', 1, true))
press('board', 'f')
local draft = content('composer')
assert(draft:find('Do not submit', 1, true) and draft:find(url, 1, true))
press('composer', 'q')
assert(not pane('composer'))
press('board', 'd', 'Receipt ABC')
expect('Confirm submission', function(s)
  return s.tab == 'Applied' and s.counts.Applied == 1
end)

-- Recreate the client to prove the selection came back from disk.
vim.cmd('ComposClose')
assert(api.nvim_get_current_tabpage() == original)
compos.setup(config)
vim.cmd('Compos')
expect('Restore workspace and role', function(s)
  return s.group == group.name and s.tab == 'Applied' and vim.deep_equal(s.selected, job)
end)

for _ = 1, 9 do
  if compos.status().tab == 'Files' then
    break
  end
  press('board', ']t')
end
assert(compos.status().tab == 'Files' and content('detail'):find('Original', 1, true))
local page, board, splits = api.nvim_get_current_tabpage(), pane('board'), vim.fn.winlayout()
-- Leave a previous editor open on the right, as happens after gT.
vim.cmd.tabnew()
local unrelated = api.nvim_get_current_tabpage()
api.nvim_set_current_tabpage(page)
press('board', '<CR>')
expect('Open native file', function()
  return api.nvim_buf_get_name(0) == path
end)
assert(vim.bo.buftype == '' and vim.bo.modifiable)
api.nvim_buf_set_lines(0, 0, -1, false, { 'Edited in Neovim' })
vim.cmd('silent write')
vim.cmd('quit')
assert(api.nvim_get_current_tabpage() == page and api.nvim_get_current_win() == board)
assert(vim.deep_equal(vim.fn.winlayout(), splits))
assert(api.nvim_tabpage_is_valid(unrelated))
api.nvim_set_current_tabpage(unrelated)
vim.cmd('tabclose')
vim.cmd('ComposRefresh')
expect('Refresh preview', function(s)
  return s.active and content('detail'):find('Edited in Neovim', 1, true)
end)
assert(vim.fn.readfile(path)[1] == 'Edited in Neovim')
vim.cmd('ComposClose')
assert(api.nvim_get_current_tabpage() == original)
assert(vim.deep_equal(before, call(rpc.request, frame)), 'Compos desktop changed')
print('compos.nvim dashboard integration passed')
