-- 'operatorfunc' is global. Share its lifecycle between preview and file
-- operators and restore the user's value on completion, cancellation or Escape.
local api = vim.api
local M = {}
local pending
local name = "v:lua.require'compos.operator'.finish"

local function reset(request)
  if request and request == pending then
    pending = nil
    if vim.go.operatorfunc == name then
      vim.go.operatorfunc = request.old
    end
    pcall(api.nvim_del_autocmd, request.autocmd)
  end
end

function M.finish(kind)
  local request = pending
  reset(request)
  if
    request
    and request.win == api.nvim_get_current_win()
    and request.buf == api.nvim_get_current_buf()
    and request.tick == api.nvim_buf_get_changedtick(request.buf)
  then
    request.callback(kind)
  end
end

function M.begin(callback)
  reset(pending)
  local request = {
    win = api.nvim_get_current_win(),
    buf = api.nvim_get_current_buf(),
    tick = api.nvim_buf_get_changedtick(0),
    old = vim.go.operatorfunc,
    callback = callback,
  }
  pending = request
  vim.go.operatorfunc = name
  request.autocmd = api.nvim_create_autocmd('ModeChanged', {
    pattern = 'no*:*',
    callback = function()
      if not vim.startswith(vim.v.event.new_mode or '', 'no') then
        vim.schedule(function()
          reset(request)
        end)
      end
    end,
  })
  return 'g@'
end

return M
