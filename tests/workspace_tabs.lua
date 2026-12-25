-- Run in normal headless startup (tests/run.sh) to exercise native mouse
-- dispatch, local winbars and actual split focus. All server calls are mocked.
local api = vim.api
local compos, tabs = require('compos'), require('compos.workspace_tabs')
local layout, controller = require('compos.layout'), require('compos.controller')
local state = require('compos.state')
local tasks, chats = require('compos.tasks'), require('compos.chats')
local groups = {}
for i = 1, 73 do
  groups[i] = { id = 'grp:' .. i, name = 'Lab ' .. i, dir = '' }
end
groups[1].name, groups[2].name = 'Research', 'Research'
groups[3].name = 'Phuket'
groups[3].dir = assert(vim.uv.fs_realpath('examples/phuket'))
local work = vim.fn.tempname()
assert(vim.fn.mkdir(work .. '/Dashboard', 'p') == 1)
groups[4].dir = assert(vim.uv.fs_realpath(work))
local markdown = { '# Project', '## Plan', 'First paragraph.', 'Selected paragraph.' }
local dashboard = work .. '/Dashboard/dashboard.md'
assert(vim.fn.writefile(markdown, dashboard) == 0)
groups[37].name = '日本語 é 100%{1+1}'
groups[73].name = ('Long%%name '):rep(20)
local requests = {
  { id = 'q', group = groups[1].id, kind = 'review', title = 'Review' },
  { id = 'b', group = groups[2].id, kind = 'blocked', title = 'Blocked' },
  { id = 'z', group = groups[50].id, kind = 'question', title = 'Answer' },
}

local function evaluate(bar, width, win)
  return api.nvim_eval_statusline(bar, { use_winbar = true, maxwidth = width, winid = win }).str
end
local model = { groups = groups, wins = { board = 0 }, inbox_rows = requests }
for _, index in ipairs({ 1, 37, 73 }) do
  model.group = groups[index]
  for _, width in ipairs({ 1, 4, 9, 12, 22, 26, 35, 60, 96, 288 }) do
    local bar = tabs.header(model, width)
    local rendered = evaluate(bar:gsub('%%=', ''), 1000, 0)
    local cells = vim.fn.strdisplaywidth(vim.trim(rendered))
    assert(cells <= width, ('%d > %d: %s'):format(cells, width, rendered))
    assert(vim.tbl_contains(model.workspace_bar.hits, model.group.id))
    assert(bar == tabs.header(model, width), 'Unchanged refresh generated new mouse regions')
    if width >= 26 then
      assert(rendered:find('more', 1, true) and rendered:find('gw', 1, true), rendered)
    end
    if index == 37 and width >= 60 then
      assert(rendered:find(groups[37].name, 1, true), rendered)
    end
  end
end

require('compos.rpc').request = function()
  error('Unexpected daemon request')
end
state.load = function()
  return { groups = {} }
end
state.save = function()
  return true
end
require('compos.media').sync = function() end
tasks.list = function(cb)
  cb(nil, groups)
end
local pending, slow
tasks.list_tasks = function(gid, cb)
  local function reply()
    cb(nil, {
      { id = 't1', project = 'tasks', title = gid .. ' first', state = 'todo' },
      { id = 't2', project = 'tasks', title = gid .. ' second', state = 'todo' },
    }, {}, requests)
  end
  if slow then
    pending = reply
  else
    reply()
  end
end
chats.list = function(_, cb)
  cb(nil, {})
end
local s, new = nil, controller.new
controller.new = function(cfg)
  s = new(cfg)
  return s
end
vim.o.mouse, vim.o.showtabline, vim.o.tabline = 'a', 2, 'my own tabline'
vim.o.columns, vim.o.lines = 204, 46
local original = api.nvim_get_current_tabpage()
local function setup(enabled)
  compos.setup({
    workspace_tabs = enabled,
    refresh_ms = 60000,
    chat_ms = 60000,
    inbox = true,
    question_notifications = false,
  })
  compos.open(groups[1].id, 'Open')
end
local function keys(input)
  api.nvim_feedkeys(vim.keycode(input), 'mx', false)
end
local function header()
  local w = s.wins.board
  return evaluate(vim.wo[w].winbar, api.nvim_win_get_width(w), w)
end
local function click(label)
  vim.cmd.redraw()
  local bar = header()
  local start = assert(bar:find(label, 1, true), bar)
  local row, col = unpack(api.nvim_win_get_position(s.wins.board))
  col = col + vim.fn.strdisplaywidth(bar:sub(1, start - 1))
  for _, action in ipairs({ 'press', 'release' }) do
    api.nvim_input_mouse('left', action, '', 0, row, col)
    local event = vim.fn.getchar(0)
    if type(event) == 'string' then
      api.nvim_feedkeys(event, 'mx', false)
    end
  end
end
setup()
assert(vim.o.tabline == 'my own tabline' and vim.o.showtabline == 2)
assert(header():find('1·Research !1', 1, true) and header():find('2·Research ×1', 1, true), header())
assert(header():find('more !1', 1, true), header())
keys('j')
assert(s.task.id == 't2')
assert(layout.focus(s, 'detail'))
click('2·Research')
assert(
  vim.wait(500, function()
    return s.group == groups[2]
  end, 5),
  vim.inspect(vim.fn.getmousepos())
)
assert(s.task.id == 't1' and not s.zoom)
keys('[w')
assert(s.group == groups[1] and s.task.id == 't2')
assert(api.nvim_get_current_win() == s.wins.detail)
keys('z')
assert(s.zoom == 'detail')
keys(']w')
assert(s.group == groups[2] and not s.zoom and layout.valid(s, 'board'))
keys('[w')
assert(s.group == groups[1] and s.zoom == 'detail' and not layout.valid(s, 'board'))
keys('z')
assert(not s.zoom)
assert(layout.focus(s, 'detail'))
keys('2]w')
assert(
  s.group == groups[3] and s.tab == 'Explore' and header():find('Phuket'),
  vim.inspect({ s.group, s.tab, header() })
)
keys('jjj')
assert(s.explore.index == 4)
keys(']f')
assert(s.explore.photo == 2)
local item = s.selected.id
keys(']w')
assert(s.group == groups[4] and not s.zoom)
keys('gO')
assert(s.tab == 'Overview' and header():find('Lab 4', 1, true))
local md = require('compos.md_context')
assert(md.goto_row(s.md_doc, s.md_doc.first[4], 3))
keys('[w')
assert(s.tab == 'Explore' and s.selected.id == item and s.explore.photo == 2)
table.insert(markdown, 3, 'New paragraph before the selection.')
assert(vim.fn.writefile(markdown, dashboard) == 0)
keys(']w')
assert(s.tab == 'Overview' and md.at(s.md_doc).source == 5)
assert(api.nvim_win_get_cursor(s.wins.board)[2] == 3)

-- An outstanding refresh must never erase a workspace's selected row.
slow = true
assert(layout.focus(s, 'detail'))
keys('3[w')
assert(pending and s.busy and s.group == groups[1])
slow = false
keys(']w')
pending()
assert(s.group == groups[2] and not s.busy)
keys('[w')
assert(s.task.id == 't2')

-- Preserve a stale picker and a queued native click across group switches.
local pick
vim.ui.select = function(items, opts, cb)
  assert(#items == 73 and opts.format_item(items[1]) ~= opts.format_item(items[2]))
  pick = cb
end
click('more')
assert(
  vim.wait(500, function()
    return pick
  end, 5),
  'Overflow did not open gw'
)
local id
for k, v in pairs(s.workspace_bar.hits) do
  if v == groups[3].id then
    id = k
  end
end
tabs.click(s, assert(id))
keys('[w')
assert(s.group == groups[73])
pick(groups[2])
vim.wait(40)
assert(s.group == groups[73])
keys(']w')
assert(s.group == groups[1])
keys('gw')
pick(groups[37])
assert(s.group == groups[37] and header():find('%{1+1}', 1, true))
-- Finishing a named switch while another tab is in front must not steal
-- focus or carry zoom into the destination.
assert(layout.focus(s, 'detail'))
keys('z')
assert(s.zoom == 'detail')
local connect, original_list = nil, tasks.list
tasks.list = function(cb)
  connect = cb
end
compos.open(groups[38].id)
api.nvim_set_current_tabpage(original)
connect(nil, groups)
tasks.list = original_list
assert(api.nvim_get_current_tabpage() == original)
api.nvim_set_current_tabpage(s.page)
assert(vim.wait(500, function()
  return not s.zoom and layout.valid(s, 'board')
end))
assert(s.group == groups[38])
keys('[w')
assert(s.group == groups[37] and s.zoom == 'detail')
keys('z')

local function narrow()
  vim.o.columns = 61
  layout.resize(s)
  s:render()
end
narrow()
assert(s.narrow and not layout.valid(s, 'rail') and header():find('more'))
keys(']w')
assert(s.group == groups[38])
compos.close()
setup(false)
assert(vim.wo[s.wins.board].winbar == '' and not s.workspace_bar)
keys(']w')
assert(s.group == groups[2])
compos.close()
controller.new = new
vim.fn.delete(work, 'rf')
assert(vim.o.tabline == 'my own tabline' and vim.fn.maparg(']w', 'n') == '')
print('Workspace tabs, attention, mouse, focus restoration and narrow navigation passed')
