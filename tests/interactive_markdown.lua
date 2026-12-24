-- Real Neovim panes, disposable Markdown and mocked chat/task writes.
local api, uv = vim.api, vim.uv
local root = assert(uv.fs_realpath(assert(uv.fs_mkdtemp(vim.fn.tempname() .. ' md-flow.XXXXXX'))))
local tasks, chats, state = require('compos.tasks'), require('compos.chats'), require('compos.state')
local context, layout = require('compos.md_context'), require('compos.layout')
local cache = require('compos.cache')
cache.db_path, cache.fallback_path, cache.socket_key = root .. '/test.db', root .. '/test.json', 'md-flow'
cache.reset_memory()
local renderer = vim.env.COMPOS_RENDER_MARKDOWN
if renderer then
  vim.opt.rtp:prepend(renderer)
  vim.cmd('runtime plugin/render-markdown.lua')
end
local path = root .. '/Dashboard/dashboard.md'
local lines = {
  '# Bench notes',
  '## Trials',
  '| Test | Success | Evidence |',
  '| --- | --- | --- |',
  '| Reach | 90% | [run](../log.md#L2) |',
  '| Grasp | 5% | blue |',
  '| Lift | 11% | green |',
  '',
  '## Follow-up',
  '- [ ] Rerun the last **two** seeds',
  '- [x] Freeze baseline',
  '- [ ] Check variance',
  '[Trials](#trials) and [Page](https://example.org/results)',
  '## Notes',
  'Do not include this unrelated note.',
  '```md',
  '- [ ] Fake check',
  '```',
}
vim.fn.mkdir(root .. '/Dashboard', 'p')
vim.fn.writefile(lines, path)
vim.fn.writefile(
  { '# Trial reference', 'First experiment notes', '- [ ] Repeat the measurement' },
  root .. '/log.md'
)
local group = { id = 'grp:test', name = 'Lab', dir = root }
local todo, sent, opened = {}, {}, {}
local agent = { id = 'chat:11:22', title = 'Lab assistant', state = 'done' }
tasks.list = function(cb)
  cb(nil, { group })
end
tasks.list_tasks = function(_, cb)
  cb(nil, vim.deepcopy(todo), {}, {})
end
tasks.create_task = function(gid, opts, cb)
  assert(gid == group.id and opts.project == 'tasks' and not opts.source)
  todo[#todo + 1] = vim.tbl_extend('force', opts, { id = 't-260101-123456-734', state = 'todo' })
  cb(nil, todo[#todo])
end
chats.list = function(_, cb)
  cb(nil, { agent })
end
chats.read = function(_, _, cb)
  cb(nil, vim.tbl_extend('force', agent, { text = 'Hi' }))
end
chats.send = function(gid, id, body, opts, cb)
  assert(gid == group.id and not opts.application and not opts.task_id)
  sent[#sent + 1] = { id = id, body = body }
  cb(nil, { id = agent.id, title = 'Answer' })
end
state.load = function()
  return { groups = {} }
end
state.save = function()
  return true
end
require('compos.rpc').request = function(expr, cb)
  assert(expr:find('buffer%-modified'))
  cb(nil, false)
end
vim.ui.open = function(url)
  opened[#opened + 1] = url
  return true
end
local function press(k)
  api.nvim_feedkeys(vim.keycode(k), 'mx', false)
  vim.cmd('stopinsert')
end
local function input(value)
  vim.ui.input = function(_, cb)
    cb(value)
  end
end
local function inspect(doc)
  local list = api.nvim_buf_get_extmarks(
    doc.buf,
    api.nvim_get_namespaces()['compos.markdown.cursor'],
    0,
    -1,
    { details = true }
  )
  local rows = {}
  for _, mark in ipairs(list) do
    for _, row in ipairs(mark[4].virt_lines or {}) do
      for _, span in ipairs(row) do
        rows[#rows + 1] = span[1]
      end
    end
  end
  return table.concat(rows, ' ')
end
local function disk(n)
  return vim.fn.readfile(path)[n]
end
local function body(b)
  return table.concat(api.nvim_buf_get_lines(b, 0, -1, false), '\n')
end
local session, new = nil, require('compos.controller').new
require('compos.controller').new = function(opts)
  session = new(opts)
  return session
end
local compos = require('compos')
vim.o.columns, vim.o.lines = 218, 55
compos.setup({ refresh_ms = 60000, chat_ms = 60000, inbox = false })
compos.open(group.id, 'Overview')
local s = session
local function point(source, col)
  local doc = assert(s.md_doc, 'Expected a Markdown surface')
  assert(context.goto_row(doc, assert(doc.first[source], 'No row for line ' .. source), col or 0))
  require('compos.actions').on_cursor(s, doc.pane)
  return context.at(doc)
end
assert(s.md_doc and s.md_doc.pane == 'board' and s.md_doc.total == 3)
point(10)
assert(vim.wo[s.wins.board].statusline:find('check'))
press('<CR>')
assert(disk(10):find('%[x%]'), s.error)
press('u')
assert(disk(10) == lines[10])
press('<C-r>')
assert(disk(10):find('%[x%]'))
press('u')
press(']x')
assert(context.at(s.md_doc).source == 12)
press('[x')
assert(context.at(s.md_doc).source == 10)
-- Old code treated filtered fenced examples as actions.
s.filter = 'Fake check'
s:draw('board')
assert(point(17).kind == 'code')
press('<Esc>')
local row = point(5)
assert(row.cells and #row.cells == 3, vim.inspect(row))
press('K')
assert(
  inspect(s.md_doc):find('First experiment notes') and not inspect(s.md_doc):find('Trial reference'),
  inspect(s.md_doc)
)
press('K')
press('gf')
assert(api.nvim_buf_get_name(0) == root .. '/log.md' and api.nvim_win_get_cursor(0)[1] == 2)
vim.cmd.quit()
assert(api.nvim_get_current_win() == s.wins.board)
assert(inspect(s.md_doc) == '')
point(5, row.cells[2].first)
press('gs')
assert(s.md_doc.first[6] < s.md_doc.first[7] and s.md_doc.first[7] < s.md_doc.first[5])
assert(context.at(s.md_doc).source == 5 and disk(5) == lines[5])
input('Grasp')
press('gS')
assert(s.md_doc.first[6] and not s.md_doc.first[5])
local visible = context.capture(s.md_doc, s.md_doc.first[3], s.md_doc.first[3])
assert(visible.text:find('Grasp') and not visible.text:find('Reach') and not visible.text:find('Lift'))
local focused = point(6)
point(6, focused.cells[2].first)
input('14%')
press('<CR>')
assert(disk(6) == lines[6] and inspect(s.md_doc):find('14%%'), inspect(s.md_doc))
press('ga')
assert(disk(6) == '| Grasp | 14% | blue |', s.error)
press('u')
assert(disk(6) == lines[6])
press('<Esc>')
assert(not s.md_table and s.md_doc.first[5])
point(10)
input('- [ ] Replacement')
press('g=')
assert(s.md_doc.patch and disk(10) == lines[10])
press('<Esc>')
assert(s.md_doc.patch)
press('gX')
assert(not s.md_doc.patch and disk(10) == lines[10])
-- A save from another editor blocks the patch and retains the proposal.
input('Do not overwrite')
press('g=')
vim.fn.writefile({ 'other editor' }, path, 'a')
s:refresh_dashboard(true)
s:draw('board')
assert(s.md_doc.patch and s.md_doc.patch.conflict)
press('ga')
assert(disk(10) == lines[10] and s.error)
press('gy')
assert(vim.fn.getreg('"') == 'Do not overwrite')
press('gX')
press('<Esc>')
assert(not s.md_doc.patch)

local linked = point(13)
assert(linked.hits and #linked.hits == 2)
point(13, linked.hits[2].first)
press('gx')
assert(#opened == 1 and opened[1] == 'https://example.org/results')
point(13, linked.hits[1].first)
press('<CR>')
assert(context.at(s.md_doc).source == 2)
-- A motion or Visual selection must leave other operators and native text objects alone.
local oldfunc = vim.go.operatorfunc
vim.go.operatorfunc = 'v:lua.PreviousOp'
local function word()
  local row = s.md_doc.first[10]
  local line = api.nvim_buf_get_lines(s.buffers.board, row - 1, row, false)[1]
  point(10, assert(line:find('Rerun', 1, true)) - 1)
end
local function ask_selection(keys)
  press(keys)
  assert(
    vim.wait(900, function()
      return s.composing
    end, 5),
    keys .. ' ' .. vim.v.errmsg
  )
  vim.cmd('stopinsert')
  assert(vim.go.operatorfunc == 'v:lua.PreviousOp')
  return body(s.buffers.composer)
end
word()
local q = ask_selection('g!iw')
assert(q:find('> Rerun', 1, true) and not q:find('last two', 1, true), q)
press('q')
word()
local p = ask_selection('g!ip')
assert(p:find('Freeze baseline', 1, true) and not p:find('unrelated note', 1, true), p)
press('q')
word()
local vi = ask_selection('viwg!')
assert(vi == q, vi)
press('q')
word()
press('ma')
assert(vim.fn.line("'a") == s.md_doc.first[10])
press('g!<Esc>')
assert(
  vim.wait(500, function()
    return vim.go.operatorfunc == 'v:lua.PreviousOp'
  end, 5),
  vim.go.operatorfunc
)
assert(not s.composing and #sent == 0)
vim.go.operatorfunc = oldfunc

-- Quote two rows, with their header and no surrounding data.
point(5)
press('Vjg!')
assert(vim.wait(750, function()
  return s.composing
end, 5))
vim.cmd('stopinsert')
local draft = s.buffers.composer
assert(s.composing and s.compose.markdown and #sent == 0)
local quote = body(draft)
assert(
  quote:find('Success') and quote:find('Grasp') and quote:find('Reach') and not quote:find('Lift'),
  quote
)
assert(not quote:find('unrelated'))
press('<C-s>')
assert(#sent == 0 and s.composing)
api.nvim_buf_set_lines(draft, -2, -1, false, { 'Compare both variants.' })
press('q')
assert(not s.composing)
point(6)
press('i')
assert(not body(draft):find('Compare both'))
press('q')
point(5)
press('Vjg!')
assert(vim.wait(750, function()
  return s.composing
end, 5))
vim.cmd('stopinsert')
assert(body(draft):find('Compare both variants'))
press('<C-s>')
assert(#sent == 1 and not sent[1].id and s.tab == 'Overview')
assert(sent[1].body:find('Compare both variants') and not sent[1].body:find('unrelated'))
point(12)
input('Estimate variance')
press('g+')
assert(#todo == 1 and todo[1].notes:find('dashboard.md:12') and s.tab == 'Overview')
assert(s.md_doc.task_map[12])
press('K')
assert(inspect(s.md_doc):find('Estimate variance'))
press('K')
press('e')
assert(api.nvim_buf_get_name(0) == path and api.nvim_win_get_cursor(0)[1] == 12)
vim.cmd.quit()
assert(api.nvim_get_current_win() == s.wins.board)
s:change_tab('Agents')
assert(not s.md_doc and vim.fn.maparg('ga', 'n') == '' and vim.fn.maparg('g!', 'x') == '')
assert(vim.fn.maparg('c', 'n', false, true).callback and vim.fn.maparg('m', 'n', false, true).callback)
do
  s:change_tab('Files', { id = root .. '/log.md', kind = 'file' })
  assert(layout.focus(s, 'detail'))
  assert(s.md_doc and s.md_doc.pane == 'detail')
  point(3)
  press('<CR>')
  assert(vim.fn.readfile(root .. '/log.md')[3]:find('%[x%]'))
  press('u')
  assert(vim.fn.readfile(root .. '/log.md')[3]:find('%[ %]'))
  point(2)
  press('i')
  assert(
    body(s.buffers.composer):find('First experiment notes')
      and not body(s.buffers.composer):find('Repeat the measurement')
  )
  press('q')
  assert(api.nvim_get_current_win() == s.wins.detail)
  assert(vim.fn.maparg('d', 'n', false, true).callback == nil)
  assert(vim.fn.maparg('m', 'n', false, true).callback == nil)
end
compos.close()
assert(vim.fn.delete(root, 'rf') == 0)
print('Markdown actions passed in Overview' .. (renderer and ' and Files' or ''))
