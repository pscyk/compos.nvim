-- A second editor's real unsaved text in a throwaway Compos process.
local api, uv, fn = vim.api, vim.uv, vim.fn
local files = require('compos.files')
local rpc = require('compos.rpc')
local sock = assert(vim.env.COMPOS_NVIM_SOCKET, 'Use scripts/test-daemon.sh')
local socket = assert(uv.fs_realpath(sock))
local root = vim.fs.dirname(vim.fs.dirname(socket))
assert(root:match('/compos%-nvim%-test%.[%w]+$') and vim.fs.dirname(root) == uv.fs_realpath('/tmp'))
assert(socket == root .. '/state/sock' and uv.fs_realpath(rpc.socket()) == socket)
assert(uv.fs_realpath(vim.env.HOME) == root .. '/user')
local function eval(code)
  local done, problem, result
  rpc.request(code, function(e, v)
    done, problem, result = true, e, v
  end)
  assert(
    vim.wait(8000, function()
      return done
    end, 5),
    'Timed out'
  )
  assert(not problem, problem)
  return result
end
assert(uv.fs_realpath(eval('(compos-home)')) == root .. '/home', 'Disposable daemon only')
local frame = '(list (current-buffer) (active-window) (window-list))'
local before = eval(frame)
local path = root .. '/user/report 100% β.md'
local p = rpc.str(path)
assert(fn.writefile({ 'first version' }, path) == 0)
local session = { group = { dir = root .. '/user', id = 'grp:safe' }, config = { refresh_ms = 60000 } }
files.tabedit(path, session)
local buf, win = api.nvim_get_current_buf(), api.nvim_get_current_win()
local function edit(line)
  api.nvim_buf_set_lines(buf, 0, -1, true, { line })
end
local function disk()
  return assert(fn.readfile(path)[1])
end
edit('saved from Neovim')
vim.cmd('silent write')
assert(disk() == 'saved from Neovim' and not vim.bo[buf].modified)
assert(eval('(let ((p ' .. p .. [[))
  (buffer-create p)
  (buffer-append! p "unsaved by Compos")
  (buffer-modified? p))]]))
edit('unsaved by Neovim')
-- A daemon change after open must be caught even before the next idle poll.
local ok, err = pcall(vim.cmd, 'silent! write!')
assert(not ok and tostring(err):find('Compos has unsaved edits', 1, true), tostring(err))
assert(vim.bo[buf].modified and disk() == 'saved from Neovim')
assert(api.nvim_get_current_win() == win and api.nvim_get_current_buf() == buf)
assert(
  eval('(buffer-modified? ' .. p .. ')')
    and eval('(buffer-text ' .. p .. ')'):find('unsaved by Compos', 1, true)
)
vim.cmd('ComposConflict diff')
assert(vim.wait(3000, function()
  return api.nvim_get_current_buf() ~= buf
end, 5))
local diff = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), '\n')
for _, fragment in ipairs({ '-unsaved by Neovim', '+saved from Neovim', '+unsaved by Compos' }) do
  assert(diff:find(fragment, 1, true), diff)
end
assert(not vim.bo.modifiable and not vim.bo.modeline and not vim.bo.swapfile)
api.nvim_feedkeys('q', 'mx', false)
assert(api.nvim_get_current_buf() == buf and api.nvim_get_current_win() == win)
assert(eval('(buffer-modified? ' .. p .. ')') and disk() == 'saved from Neovim')
assert(eval('(begin (buffer-mark-saved! ' .. p .. ') (buffer-kill! ' .. p .. ') #t)'))
vim.cmd('silent write')
assert(disk() == 'unsaved by Neovim' and not vim.bo[buf].modified)
-- A new Explore draft must check the real daemon before making Dashboard.
local project = assert(uv.fs_mkdtemp(root .. '/draft.XXXXXXXX'))
local plan = project .. '/Dashboard/explore.md'
local draft = rpc.str(plan)
local workspace = { dir = project, id = 'grp:new', name = 'Draft' }
require('compos.explore').edit({ group = workspace, config = session.config })
assert(api.nvim_buf_get_name(0) == plan and vim.bo.modified)
assert(eval('(let ((p ' .. draft .. [[))
  (buffer-create p)
  (buffer-append! p "desktop draft")
  (buffer-modified? p))]]))
api.nvim_feedkeys(vim.keycode(':silent! write!<CR>'), 'tx', false)
assert(vim.bo.modified and not uv.fs_lstat(project .. '/Dashboard'))
assert(
  eval('(buffer-modified? ' .. draft .. ')') and eval('(buffer-text ' .. draft .. ')') == 'desktop draft'
)
assert(eval('(begin (buffer-mark-saved! ' .. draft .. ') (buffer-kill! ' .. draft .. ') #t)'))
vim.v.errmsg = ''
vim.cmd('silent write')
assert(fn.readfile(plan)[1] == '# Draft' and not vim.bo.modified)
vim.cmd('quit')
assert(api.nvim_get_current_buf() == buf and api.nvim_get_current_win() == win)
assert(vim.deep_equal(before, eval(frame)), 'The desktop selection moved')
print('Live disposable daemon conflict, safe diff, protected write, and recovery passed')
