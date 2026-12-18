-- In-place expansion, selection and async decoration in an isolated repository.
local api, uv = vim.api, vim.uv
local snacks = vim.env.COMPOS_SNACKS
if snacks then
  vim.opt.rtp:prepend(snacks)
  vim.opt.rtp:prepend(vim.fs.joinpath(vim.fs.dirname(snacks), 'nvim-web-devicons'))
  require('snacks').setup({ explorer = { enabled = true, replace_netrw = false } })
end
local root = assert(uv.fs_mkdtemp(vim.fn.tempname() .. ' repo.XXXXXX'))
root = assert(uv.fs_realpath(root))
local function git(...)
  local result = vim.system({ 'git', '-C', root, ... }):wait()
  assert(result.code == 0, result.stderr)
end
local function write(name, value)
  assert(vim.fn.writefile({ value }, root .. '/' .. name) == 0)
end
git('init', '--quiet')
vim.fn.mkdir(root .. '/programs/game/src', 'p')
vim.fn.mkdir(root .. '/migrations')
write('programs/game/src/show.rs', 'initial')
git('add', '--', 'programs/game/src/show.rs')
write('programs/game/src/show.rs', 'changed')
write('programs/game/src/mod.rs', 'untouched')
write('programs/game/Cargo.toml', 'example')
write('.private', 'hidden')
write('README.md', 'first')
assert(uv.fs_symlink(root, root .. '/loop'))
local group = { id = 'grp:1', name = 'Tree fixture', dir = root }
local tasks = require('compos.tasks')
tasks.list = function(cb)
  cb(nil, { group })
end
tasks.list_tasks = function(_, cb)
  cb(nil, {})
end
require('compos.chats').list = function(_, cb)
  cb(nil, {})
end
require('compos.rpc').request = function(expr, cb)
  assert(expr:find('buffer%-modified'))
  cb(nil, false)
end
local state = require('compos.state')
state.load = function()
  return { groups = {} }
end
state.save = function()
  return true
end
local s = require('compos.controller').new({ refresh_ms = 60000, chat_ms = 60000 })
s:open(group.id, 'Files')
local board = s.wins.board
local function press(keys)
  assert(api.nvim_get_current_win() == board)
  api.nvim_feedkeys(vim.keycode(keys), 'mx', false)
end
local function lines()
  return table.concat(api.nvim_buf_get_lines(s.buffers.board, 0, -1, false), '\n')
end
assert(#s.rows == 3 and s.file.name == 'migrations' and not s.file.open)
assert(lines():find('2 hidden items') and not lines():find('show.rs'))
press('j')
local closed_icon = s.file.icon
press('<CR>')
assert(s.file.name == 'programs' and s.file.open and s.file.icon ~= closed_icon)
press('l')
assert(s.file.name == 'game')
press('ll')
assert(s.file.name == 'src')
press('lj')
assert(s.file.name == 'mod.rs' and s.file.text:find('untouched'))
assert(lines():find('├') and lines():find('└') and lines():find('│'))
if snacks then
  assert(
    vim.wait(3500, function()
      return s.file.badge == '?'
    end),
    lines()
  )
  assert(s.file.icon == vim.trim(Snacks.util.icon('mod.rs', 'file')))
  if pcall(require, 'nvim-web-devicons') then
    assert(s.file.icon_hl == 'DevIconRs', vim.inspect(s.file))
  end
  if vim.env.COMPOS_TREE_PREVIEW then
    print(lines())
  end
end
press('R')
assert(s.file.name == 'mod.rs')
press('l')
assert(api.nvim_buf_get_name(0) == root .. '/programs/game/src/mod.rs')
vim.cmd.quit()
assert(api.nvim_get_current_win() == board and s.file.name == 'mod.rs')
s.filter = 'show.rs'
s:render()
assert(#s.rows == 4 and s.rows[1].name == 'programs' and s.rows[4].name == 'show.rs')
assert(not lines():find('├'))
press('<Esc>')
press('jjj')
assert(s.file.name == 'mod.rs', s.file.name)
press('h')
assert(s.file.name == 'src' and s.file.open)
press('h')
assert(s.file.name == 'src' and not s.file.open and not lines():find('show.rs'))
press('H')
assert(lines():find('.private', 1, true) and s.file.name == 'src')
press('H')
assert(not lines():find('.private', 1, true) and s.file.name == 'src')
press('l')
assert(lines():find('show.rs'))
press(']t')
assert(s.tab == 'Closed')
press('hl')
assert(s.tab == 'Closed')
press('[t')
assert(s.tab == 'Files' and lines():find('show.rs'))
s:detach()
require('compos.layout').cleanup(s)
assert(vim.fn.delete(root, 'rf') == 0)
print('Files tree navigation passed')
