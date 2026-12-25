-- Shared by the integration test and benchmark. Refuse a normal user socket
-- before the first RPC. Nothing here sends a message or starts a model.
local rpc = require('compos.rpc')
local M = {}
local socket = assert(vim.env.COMPOS_NVIM_SOCKET)
local root = assert(socket:match('^(/tmp/compos%-nvim%-test%.[%w]+)/state/sock$'))
assert(rpc.socket() == socket and vim.env.COMPOS_HOME == root .. '/home')

function M.call(fn, ...)
  local args, done, fail, result = { ... }
  args[#args + 1] = function(err, value)
    assert(not done, 'repeated reply')
    done, fail, result = true, err, value
  end
  fn(unpack(args))
  assert(
    vim.wait(15000, function()
      return done
    end, 2),
    'timeout'
  )
  assert(not fail, fail)
  return result
end

function M.eval(s)
  return M.call(rpc.request, s)
end

assert(vim.uv.fs_realpath(M.eval('(compos-home)')) == vim.uv.fs_realpath(root .. '/home'))
vim.o.columns, vim.o.lines = 180, 42
vim.cmd('runtime plugin/compos.lua')
M.group = M.call(require('compos.tasks').create, 'Workspace events', root .. '/home')

function M.load()
  local path = vim.fn.getcwd() .. '/lua/compos/support/workspace-events.scm'
  assert(M.eval('(begin (load ' .. rpc.str(path) .. ') #t)'))
end

function M.open(enabled, tab)
  local compos, controller = require('compos'), require('compos.controller')
  local new, session = controller.new
  controller.new = function(cfg)
    session = new(cfg)
    return session
  end
  compos.setup({ workspace_events = enabled, question_notifications = false, inbox = false })
  controller.new = new
  compos.open(M.group.id, tab)
  assert(
    vim.wait(15000, function()
      return session.online and not session.busy and not session.refreshing and not session.reading
    end, 5),
    vim.inspect(compos.status())
  )
  return session
end
return M
