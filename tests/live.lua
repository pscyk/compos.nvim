-- No network, subprocesses or real user daemon. Exercise the compositor
-- lifecycle against delayed transport messages in an actual Neovim editor.
local api = vim.api
local runtime = require('compos.live_runtime')
local rpc = require('compos.rpc')
local transport = require('compos.live_transport')
local live = require('compos.live')
local original = api.nvim_get_current_buf()
local tabline = '%#Title#custom'
vim.o.tabline = tabline
api.nvim_buf_set_lines(original, 0, -1, false, { 'keep me unsaved' })
local tick = api.nvim_buf_get_changedtick(original)
local connect, receive, ended, messages, closed
local function after()
  vim.wait(110, function()
    return false
  end, 5)
end
local function last()
  return messages[#messages]
end
local function frame(n, title, override)
  local s = live.status()
  local view = vim
    .iter(messages)
    :filter(function(m)
      return m.type == 'view' or m.type == 'init'
    end)
    :totable()
  local v = view[#view]
  receive(vim.tbl_extend('force', {
    type = 'frame',
    id = 'f-test',
    title = title,
    text = title,
    seq = n,
    epoch = s.epoch,
    online = true,
    busy = false,
    prompt = false,
    width = v.width,
    height = v.height,
  }, override or {}))
end
rpc.request = function(expr, cb)
  assert(expr == '(editor-url)', expr)
  connect = function()
    cb(nil, 'http://localhost:4004')
  end
end
runtime.argv = function()
  return { 'test' }
end
transport.open = function(_, on_reply, on_end)
  receive, ended, messages, closed = on_reply, on_end, {}, false
  return {
    send = function(m)
      assert(not closed)
      messages[#messages + 1] = m
      return true
    end,
    close = function()
      closed = true
    end,
  }
end

vim.cmd('runtime plugin/compos.lua')
require('compos').setup({ live = { graphics = false } })
vim.cmd('ComposPackages')
local tab, win, buf = api.nvim_get_current_tabpage(), api.nvim_get_current_win(), api.nvim_get_current_buf()
assert(vim.o.tabline == tabline and vim.bo.filetype == 'compos-live')
assert(not vim.bo.modifiable and not vim.bo.buflisted)
assert(vim.fn.maparg('j', 'n', false, true).buffer == 1)
connect()
assert(last().type == 'init' and last().name == 'packages' and last().graphics == false)
assert(last().layout == 'halves')
frame(1, 'packages')
assert(live.status().ready and api.nvim_get_current_line() == 'packages')
assert(vim.wo.winbar:find(' NAV ', 1, true) and vim.wo.winbar:find('i  app keys', 1, true))
api.nvim_feedkeys(vim.keycode('i<Esc>'), 'mx', false)
assert(not live.status().captured and vim.wo.winbar:find(' NAV ', 1, true))
frame(1, 'stale')
frame(2, 'old size', { width = last().width + 30 })
assert(api.nvim_get_current_line() == 'packages')
api.nvim_feedkeys('j', 'mx', false)
assert(last().key == 'ArrowDown')
vim.cmd('ComposApp custom-user-app')
assert(last().name == 'custom-user-app' and not live.status().ready)
local req = last().request
frame(4, 'stale action')
assert(api.nvim_get_current_line() == 'packages')
frame(5, '50% %{bad()}', { request = req })
assert(live.status().title == '50% %{bad()}' and vim.wo.winbar:find('%%{bad()}', 1, true))
local prior = live.status().epoch
vim.cmd('tabprevious')
assert(last().type == 'hide' and not live.status().visible)
assert(api.nvim_get_current_buf() == original and vim.bo.modified)
frame(6, 'inactive', { request = req, epoch = prior })
assert(api.nvim_buf_get_lines(buf, 0, 1, false)[1] == '50% %{bad()}')
assert(vim.fn.maparg('j', 'n') == '')
vim.cmd('ComposApps')
after()
assert(api.nvim_get_current_tabpage() == tab and api.nvim_get_current_win() == win)
assert(last().type == 'view' and last().epoch > prior)
frame(7, 'shown', { request = req })
assert(last().name == 'app-registry' and last().type == 'command')
req = last().request
frame(8, 'App registry', { request = req })
assert(live.status().ready and api.nvim_get_current_line() == 'App registry')
-- The picker can refocus the frame one turn before the chosen command.
vim.cmd('tabprevious')
vim.cmd('tabnext')
after()
assert(last().type == 'view' and live.status().visible and not live.status().ready)
vim.cmd('ComposApp from-picker')
frame(9, 'App registry', { request = req })
assert(last().type == 'command' and last().name == 'from-picker')
req = last().request
frame(10, 'Picker target', { request = req })

-- A stale command cannot fire after an intervening disconnect.
vim.cmd('tabprevious')
vim.cmd('ComposApp should-not-run')
after()
assert(last().type == 'view')
receive({ type = 'connection', online = false, epoch = live.status().epoch })
local n = #messages
api.nvim_feedkeys('j', 'mx', false)
assert(not live.status().ready and #messages == n)
receive({ type = 'connection', online = true, epoch = live.status().epoch })
frame(11, 'Picker target', { request = req })
assert(live.status().ready and n == #messages and last().type == 'view')
vim.cmd('quit')
after()
assert(closed and not live.status().active and api.nvim_get_current_buf() == original)
frame(11, 'after disposal')
assert(api.nvim_buf_get_changedtick(original) == tick and vim.o.tabline == tabline)
vim.cmd('ComposApp')
vim.cmd('ComposLiveClose')
connect()
assert(not live.status().active and closed)
vim.cmd('ComposApp')
connect()
ended('Browser stopped')
assert(live.status().error == 'Browser stopped' and not live.status().ready)
api.nvim_feedkeys('q', 'mx', false)
assert(not live.status().active and api.nvim_get_current_buf() == original)
assert(api.nvim_buf_get_changedtick(original) == tick and #api.nvim_list_tabpages() == 1)
print('Live frame isolation, navigation, reconnect and cleanup passed')
