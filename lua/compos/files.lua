-- Files stay on disk. The client opens real buffers, never a copy in a chat.
local uv = vim.uv
local M = {}
local function within(root, path)
  return root and path and (root == '/' or path == root or vim.startswith(path, root .. '/'))
end

function M.resolve(group, path)
  local dir = group and group.dir
  if not dir or dir == '' then
    return nil, 'This workspace has no working folder'
  end
  local root = uv.fs_realpath(dir)
  local target = path and uv.fs_realpath(path) or (not path and root)
  if not within(root, target) then
    return nil, 'File missing or outside the workspace'
  end
  return target, root
end

function M.children(dir, show_hidden)
  local handle = uv.fs_scandir(dir)
  if not handle then
    return {}, 0, 'Cannot read workspace folder'
  end
  local out, hidden = {}, 0
  while true do
    local name, kind = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    if not show_hidden and name:sub(1, 1) == '.' then
      hidden = hidden + 1
    elseif not name:find('[%c]') and (kind == 'file' or kind == 'directory') then
      local full = vim.fs.joinpath(dir, name)
      out[#out + 1] = { id = full, path = full, name = name, dir = kind == 'directory' }
    end
  end
  table.sort(out, function(a, b)
    if a.dir ~= b.dir then
      return a.dir
    end
    return a.name:lower() < b.name:lower()
  end)
  return out, hidden
end

function M.preview(group, file)
  if file.dir then
    return file.open and 'Press Enter to collapse this folder.' or 'Press Enter to expand this folder.'
  end
  local target, err = M.resolve(group, file.path)
  if not target then
    return err
  end
  local stat = uv.fs_stat(target)
  if not stat or stat.type ~= 'file' then
    return 'No preview'
  end
  local fd = uv.fs_open(target, 'r', 0)
  if not fd then
    return 'File unavailable'
  end
  local limit = 32768
  local data = uv.fs_read(fd, limit, 0)
  uv.fs_close(fd)
  if not data or data:find('\0', 1, true) then
    return 'Binary file. No text preview.'
  end
  if stat.size > limit then
    data = (data:match('^(.*)\n') or data:sub(1, -5)) .. '\n… Preview truncated'
  end
  return data:gsub('\r\n', '\n'):gsub('[%z\1-\8\11-\31]', ' ')
end

function M.edit(group, file, cb, destination)
  local target, err = M.resolve(group, file.path)
  if not target or target ~= file.path or (uv.fs_stat(target) or {}).type ~= 'file' then
    return cb(not target and err or 'File changed. Refresh the list.')
  end
  local rpc = require('compos.rpc')
  local function dirty_expr(path)
    return '(let ((p ' .. rpc.str(path) .. ')) (and (buffer-known? p) (buffer-modified? p)))'
  end
  local code = dirty_expr(target)
  if destination then
    code = '(or ' .. code .. ' ' .. dirty_expr(destination) .. ')'
  end
  rpc.request(code, function(e, dirty)
    if e then
      return cb(e)
    end
    if dirty then
      return cb('Compos has unsaved edits here. Save them before continuing.')
    end
    if target ~= M.resolve(group, target) then
      return cb('File moved. Refresh the list.')
    end
    cb(nil, target)
  end)
end

-- Keep atypical filenames literal and leave all dashboard panes attached.
function M.tabedit(path, session, opts)
  local conflicts = session and session.group and require('compos.file_conflicts')
  local opening = conflicts and conflicts.opening(path)
  local cmd = { cmd = 'tabedit', args = { path }, magic = { bar = false, file = false } }
  -- By default :q selects the tab to the right, or the previous one at
  -- the end. Insert before a non-final board so it wins over a sibling.
  -- With 'left' or 'uselast', standard :tabedit placement already works.
  local board = vim.fn.tabpagenr()
  if vim.o.tabclose == '' and board < vim.fn.tabpagenr('$') then
    cmd.range = { board - 1 }
  end
  vim.api.nvim_cmd(cmd, {})
  if conflicts then
    conflicts.attach(vim.api.nvim_get_current_buf(), path, session, opening, opts)
  end
  if
    session
    and session.config
    and session.config.inline
    and session.config.inline.enabled
    and session.group
    and vim.api.nvim_buf_get_name(0) == path
  then
    require('compos.inline').attach(vim.api.nvim_get_current_buf(), session.config, session.group.id)
  end
end

return M
