-- Run both with a bare Neovim and with the installed renderer.
local api = vim.api
local renderer = vim.env.COMPOS_RENDER_MARKDOWN
if renderer then
  vim.opt.rtp:prepend(renderer)
  vim.cmd('runtime plugin/render-markdown.lua')
end
vim.o.columns, vim.o.lines = 184, 43
local root = assert(vim.uv.fs_mkdtemp(vim.fn.tempname() .. ' preview.XXXXXX'))
root = assert(vim.uv.fs_realpath(root))
local group = { id = 'grp:1', name = 'Preview', dir = root }
local name = 'a 100%{1+2}.MD'
local long = string.rep('a long paragraph with Unicode 研究 ', 5) .. 'complete ending'
local lines = {
  '# Heading',
  '',
  'A **strong** statement and [a link](https://example.org).',
  '',
  '- [x] checked',
  '',
  '| Name | State |',
  '| --- | --- |',
  '| One | Ready |',
  '',
  '```lua',
  'print("literal")',
  '```',
  '',
  long,
  '',
}
for i = 1, 50 do
  vim.list_extend(lines, { '## More ' .. i, '', 'more text', '' })
end
local function write(file, body)
  assert(vim.fn.writefile(body, root .. '/' .. file) == 0)
end
write(name, lines)
write('b.markdown', { '# Next heading', '', '### You', '', '### Assistant' })
write('c.txt', { 'plain body', '# literal' })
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
local edits = 0
api.nvim_create_autocmd('FileType', {
  pattern = 'markdown*',
  callback = function()
    edits = edits + 1
  end,
})
local s = require('compos.controller').new({ refresh_ms = 60000, chat_ms = 60000 })
s:open(group.id, 'Files')
local function press(keys)
  api.nvim_feedkeys(vim.keycode(keys), 'mx', false)
end
local function contents()
  return table.concat(api.nvim_buf_get_lines(s.buffers.detail, 0, -1, false), '\n')
end
local w, md = s.wins.detail, s.buffers.detail
assert(s.file.name == name)
assert(api.nvim_get_current_win() == s.wins.board)
assert(vim.bo[md].buftype == 'nofile' and not vim.bo[md].modifiable and not vim.bo[md].modeline)
assert(edits == 0 and vim.fn.bufnr(root .. '/' .. name) == -1)
local function rendered(row)
  local ns = api.nvim_get_namespaces()['render-markdown.nvim']
  return vim.wait(1400, function()
    return ns and #api.nvim_buf_get_extmarks(md, ns, { row, 0 }, { row, -1 }, {}) > 0
  end, 15)
end
if renderer then
  assert(vim.bo[md].filetype == 'markdown.compos', vim.bo[md].filetype)
  assert(vim.wo[w].wrap and vim.wo[w].linebreak)
  assert(contents() == table.concat(lines, '\n'))
  assert(rendered(0), 'Heading has no Markdown decorations')
  assert(rendered(4) and rendered(7), 'Checklist and table must render')
  assert(vim.wo[w].conceallevel > 0 and vim.wo[w].concealcursor:find('n'))
  local bar = api.nvim_eval_statusline(vim.wo[w].winbar, { winid = w, use_winbar = true, maxwidth = 500 })
  assert(bar.str:find(name, 1, true), bar.str)
  api.nvim_set_current_win(w)
  press('G')
  assert(vim.fn.line('w0') > 1)
  api.nvim_exec_autocmds('WinScrolled', { pattern = tostring(w) })
  assert(rendered(#lines - 4), 'Newly visible headings must render after scrolling')
  local tick = api.nvim_buf_get_changedtick(md)
  s:render()
  assert(api.nvim_buf_get_changedtick(md) == tick)
  assert(api.nvim_win_get_cursor(w)[1] == #lines)
  press('q')
else
  local text = contents()
  assert(text:find('Heading') and not text:find('# Heading', 1, true))
  assert(text:find('strong') and not text:find('**strong**', 1, true))
  assert(text:find('complete ending') and text:find('literal'))
end
assert(api.nvim_get_current_win() == s.wins.board)
press('j')
assert(s.buffers.detail == md and contents():find('Next heading') and not contents():find('complete ending'))
assert(contents():find('You') and contents():find('Assistant'))
assert(api.nvim_win_get_cursor(w)[1] == 1)
press('j')
local plain = s.buffers.detail
assert(vim.bo[plain].filetype == 'compos' and not vim.wo[w].wrap and vim.wo[w].conceallevel == 0)
assert(vim.wo[w].winbar == '' and contents():find('1  plain body'))
press('kk')
assert(s.buffers.detail == md and s.wins.detail == w and edits == 0)
if renderer then
  assert(rendered(0) and vim.wo[w].wrap)
end
press('<CR>')
assert(api.nvim_buf_get_name(0) == root .. '/' .. name and vim.bo.modifiable)
vim.cmd.quit()
assert(api.nvim_get_current_win() == s.wins.board and s.buffers.detail == md)
press(']t')
assert(s.buffers.detail == plain and not vim.wo[w].wrap and vim.wo[w].winbar == '')
press('[t')
assert(s.tab == 'Files' and s.buffers.detail == md)
-- On narrow layouts there is no detail split until the user asks for it.
local layout = require('compos.layout')
vim.o.columns = 85
s.show_detail = false
layout.resize(s)
assert(not layout.valid(s, 'detail'))
press('<Tab>')
assert(api.nvim_get_current_win() == s.wins.detail and s.buffers.detail == md)
assert(contents():find('Heading'))
press('q')
assert(api.nvim_get_current_win() == s.wins.board and not layout.valid(s, 'detail'))
s:detach()
layout.cleanup(s)
assert(vim.fn.delete(root, 'rf') == 0)
print('Markdown preview passed' .. (renderer and ' with render-markdown.nvim' or ' with built-in rendering'))
