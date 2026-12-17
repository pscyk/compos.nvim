-- nvim --headless -u NONE -i NONE -n -l tests/view.lua
vim.opt.runtimepath:prepend(vim.uv.cwd())
local view = require('compos.view')
local api = vim.api
local b = api.nvim_create_buf(false, true)
local oldwin, oldbuf = api.nvim_get_current_win(), api.nvim_get_current_buf()
local group = { id = 'g', name = 'Workspace · 工作台', dir = '/tmp/demo' }
local tasks = {
  {
    id = '1',
    title = 'Backend · 東京',
    project = 'applications',
    state = 'todo',
    source = 'https://example.org',
  },
  {
    id = '2',
    title = 'Check listing',
    project = 'applications',
    state = 'done',
    notes = 'No application submitted.',
  },
  { id = '3', title = 'Practice\nrole', project = 'applications', state = 'done', applied = true },
  { id = '4', title = 'ábcd / 研究職', project = 'applications', state = 'blocked', parent = '2' },
}
local chats = {
  { id = 'child', title = 'Progress', parent = 'parent', state = 'working' },
  { id = 'parent', title = 'Agent', state = 'idle' },
  { id = 'a', parent = 'b', title = 'Cycle A', state = 'stopped' },
  { id = 'b', parent = 'a', title = 'Cycle B', state = 'archived' },
  { id = 'lost', parent = 'missing', title = 'Orphan', state = 'blocked' },
}
local s = {
  group = group,
  groups = { group },
  selected = { kind = 'task', id = '2' },
  chats = chats,
  tabs = { 'Projects', 'Pending', 'Applied', 'Review', 'Tasks', 'Agents', 'Files', 'Closed', 'All' },
  tab = 'Pending',
  rows = tasks,
  task = tasks[2],
  online = true,
}
local function render(pane, w)
  local entries, hits = view.render(b, pane, s, w, 30)
  local lines = api.nvim_buf_get_lines(b, 0, -1, false)
  for _, line in ipairs(lines) do
    assert(vim.fn.strdisplaywidth(line) <= w, ('%d: %s'):format(w, line))
  end
  for _, e in ipairs(entries) do
    assert(lines[e.line] and e.id and e.kind)
  end
  assert(not vim.bo[b].modifiable and not vim.bo[b].modified, 'The view must stay read-only')
  assert(api.nvim_get_current_win() == oldwin and api.nvim_get_current_buf() == oldbuf, 'Lost focus')
  return entries, hits, lines
end
for _, ambi in ipairs({ 'single', 'double' }) do
  vim.o.ambiwidth = ambi
  for _, w in ipairs({ 1, 2, 3, 4, 6, 9, 12, 15, 24, 30, 40, 47, 52, 74, 91, 152, 273 }) do
    local rail = render('rail', w)
    assert(#rail == #chats + 1 and rail[2].id == 'parent' and rail[3].id == 'child')
    for _, tab in ipairs(s.tabs) do
      s.tab = tab
      if tab == 'Projects' then
        s.rows = s.groups
      elseif tab == 'Agents' then
        s.rows = chats
      elseif tab == 'Files' then
        s.rows = { { name = '样本', id = 'f', dir = false } }
      else
        s.rows = tasks
      end
      local items, hits, lines = render('board', w)
      assert(#items == #s.rows and #hits > 0)
      local active = false
      for _, target in ipairs(hits) do
        local line = lines[target.line]
        assert(target.first >= 0 and target.first < target.last and target.last <= #line)
        if target.id == tab then
          active = true
        end
      end
      assert(active, 'Selected tab must always have a visible target')
    end
    render('detail', w)
  end
end
vim.o.ambiwidth = 'single'
s.tab = 'All'
s.jobs = true
s.counts = { Pending = 2, Applied = 1, Review = 1 }
local entries, _, lines = render('board', 80)
assert(lines[1]:find('2 pending') and lines[1]:find('1 applied'))
assert(lines[entries[2].line]:find('done') and not lines[entries[2].line]:find('applied'))
assert(lines[entries[3].line]:find('applied'))
local before = api.nvim_buf_get_changedtick(b)
render('board', 80)
s.selected.id = '4'
render('board', 80)
assert(before == api.nvim_buf_get_changedtick(b), 'Selection-only refresh rewrote the buffer')
local ns = api.nvim_get_namespaces()['compos.view']
local kept = api.nvim_buf_get_extmarks(b, ns, 0, -1, { details = true })
s.notice = 'Saved'
render('board', 80)
s.notice = nil
render('board', 80)
local marks = api.nvim_buf_get_extmarks(b, ns, 0, -1, { details = true })
assert(#kept == #marks, 'Partial refresh dropped or leaked extmarks')
for i, m in ipairs(marks) do
  assert(m[2] == kept[i][2] and m[3] == kept[i][3] and m[4].hl_group == kept[i][4].hl_group)
end
s.selected.id = '2'
local _, _, detail = render('detail', 45)
assert(table.concat(detail, ' '):find('unconfirmed'))
s.task = nil
s.file =
  { id = 'f', name = '测试.lua', text = 'x\0y\r\n🙂 café́\n\n# Section\n' .. string.rep('h', 100) }
render('detail', 15)
s.file = nil
s.chat = {
  title = 'Agent',
  state = 'working',
  model = 'gpt-6.3-astra',
  effort = 'medium',
  text = '>>> you: hello\n\nstream\n▸ mcp\nturn 9.5s\n',
  truncated = true,
}
local _, _, reply = render('detail', 42)
assert(table.concat(reply, ' '):find('stream'))
assert(require('compos.chatbar').footer(s, 80):find('medium'))
s.chat.text = s.chat.text .. 'next chunk'
local _, _, more = render('detail', 42)
assert(more[#more]:find('next chunk'))
-- The assistant's markdown is rendered in the mixed chat pane. The same
-- syntax in authored text and fenced examples remains literal.
s.chat = {
  title = 'Chat',
  state = 'done',
  text = 'rendered transcript',
  parts = {
    { 'user', 'Keep **examples** intact.', false, 0 },
    { 'tool', 'Read', 'a', 'done', 56 },
    { 'tool', 'Search', 'b', 'done', 37 },
    { 'tool', 'Check', 'c', 'running' },
    { 'prose', '## Results\n**Verified** in ', 70 },
    {
      'prose',
      '`Search.md`\n\n| Role | Fit |\n|:---|---:|\n| [研究職 · Data](https://example.org/jobs/1) | Remote |\n\n```json\n{"content":"literal"}\n```\n[unsafe](file:///tmp/local)',
      95,
    },
  },
}
for _, w in ipairs({ 1, 12, 23, 42, 72 }) do
  local _, _, chat = render('detail', w)
  if w >= 42 then
    local shown = table.concat(chat, '\n')
    assert(shown:find('Keep **examples** intact.', 1, true))
    assert(shown:find('2 tool calls') and shown:find('running'))
    assert(shown:find('Verified in Search.md') and not shown:find('**Verified**', 1, true))
    assert(
      shown:find('研究職 · Data ↗ example.org')
        and shown:find('Remote')
        and not shown:find('| Fit |', 1, true)
    )
    assert(shown:find('{"content":"literal"}', 1, true))
    assert(shown:find('file:///tmp/local', 1, true))
  end
  if w >= 12 then
    local links = 0
    for _, m in ipairs(api.nvim_buf_get_extmarks(b, ns, 0, -1, { details = true })) do
      if m[4].url then
        assert(m[4].url == 'https://example.org/jobs/1')
        links = links + 1
      end
    end
    assert(links > 0)
  end
end

s.rows = {}
s.filter = 'abc'
s.notice = 'No matches'
assert(#render('board', 20) == 0)
api.nvim_buf_delete(b, { force = true })
print('View tests passed')
