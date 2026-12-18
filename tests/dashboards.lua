-- Real board and draft buffers, with a synthetic invite, isolated storage,
-- no live calendar, no Exa request and no model turn.
local api, uv = vim.api, vim.uv
local base = assert(uv.fs_mkdtemp(vim.fn.tempname() .. '.XXXXXX'))
local work = assert(uv.fs_realpath(base))
vim.env.XDG_STATE_HOME = work .. '/data'
local calendar = require('compos.calendar')
local people = require('compos.people')
local meetings = require('compos.meetings')
local store = require('compos.meeting_store')
local tasks = require('compos.tasks')
local chats = require('compos.chats')
local c = require('compos')
local groups = {
  { id = 'grp:1', name = 'Deep Research', dir = work .. '/r' },
  { id = 'grp:2', name = 'Meetings', dir = work .. '/m' },
  { id = 'grp:3', name = 'Other', dir = work .. '/o' },
}
for _, g in ipairs(groups) do
  assert(vim.fn.mkdir(g.dir) == 1)
end
assert(vim.fn.mkdir(groups[1].dir .. '/Research') == 1)
local file = groups[1].dir .. '/Research/test.report.json'
local function fixture(summary)
  local r = {
    title = 'Testing',
    summary = summary,
    findings = { 'Sourced finding' },
    questions = { 'Uncertainty' },
    image = '../private.png',
    sources = {
      { title = 'Reference', url = 'https://example.org/a' },
      { url = 'file:///private' },
      { path = '../../private.png' },
    },
    bars = { { label = 'Samples', value = 2, total = 3 }, { label = 'Error', value = 3, total = 0 } },
  }
  assert(vim.fn.writefile({ vim.json.encode(r) }, file) == 0)
end
fixture('Initial report')
assert(vim.fn.writefile({ 'Incomplete' }, groups[1].dir .. '/Research/unfinished.report.json') == 0)
assert(vim.fn.writefile({ 'private' }, work .. '/private.png') == 0)
local m = groups[2]
local stamp = os.time()
local event = {
  id = 'test',
  title = 'Private event',
  start = stamp + 3600,
  finish = stamp + 7200,
  url = 'https://example.org/test-secret',
  attendees = { { email = 'guest@example.org', name = 'Sample Guest', organization = 'Sample Organization' } },
}
assert(
  not store.write(m, 'people', { [string.rep('a', 64)] = { name = 'Sample', links = { false } } }, 'new')
)
assert(not store.write(m, 'agenda', { events = {}, as_of = 'broken', source = 'invalid' }, 'new'))
local version, problem =
  store.write(m, 'agenda', { source = 'test', as_of = stamp, events = { event } }, 'new')
assert(version, problem)
assert(not store.write(m, 'agenda', {}, 'new'))
local prompt = require('compos.dashboard').prompt({
  kind = 'event',
  title = 'Contact hidden@private.invalid via https://private.invalid',
  guests = { { name = 'hidden@private.invalid' }, { name = 'https://private.invalid' } },
  links = {},
})
assert(not prompt:find('private.invalid', 1, true))
local sessions, sends, calendar_reads = 0, 0, 0
tasks.list = function(cb)
  cb(nil, groups)
end
tasks.list_tasks = function(_, cb)
  cb(nil, {})
end
chats.list = function(_, cb)
  cb(nil, {})
end
chats.send = function()
  sends = sends + 1
end
calendar.fetch = function(_, cb)
  calendar_reads = calendar_reads + 1
  cb('Not connected')
end
local search_cb
people.search = function(spec, cb)
  sessions = sessions + 1
  assert(
    vim.deep_equal(spec, { name = 'Sample Guest', organization = 'Sample Organization' }),
    vim.inspect(spec)
  )
  search_cb = cb
  return function() end
end
local session
local controller = require('compos.controller')
local new = controller.new
controller.new = function(opts)
  session = new(opts)
  return session
end
c.setup({ refresh_ms = 60000 })
controller.new = new
local function key(k)
  api.nvim_feedkeys(vim.keycode(k), 'mx', false)
end
local function body(p)
  return table.concat(api.nvim_buf_get_lines(session.buffers[p], 0, -1, false), '\n')
end
local function see(p, v)
  local s = body(p)
  assert(s:find(v, 1, true), v .. ' missing in ' .. s)
end
local function menu(choices, fn)
  local input, select = vim.ui.input, vim.ui.select
  local function pick()
    assert(#choices > 0, 'Unexpected prompt')
    return table.remove(choices, 1)
  end
  vim.ui.input = function(opts, cb)
    local v = pick()
    cb(v == true and opts.default or v)
  end
  vim.ui.select = function(items, _, cb)
    local i = pick()
    cb(items[i], i)
  end
  fn()
  vim.ui.input, vim.ui.select = input, select
  assert(#choices == 0, 'Missing prompt')
end
local function verify_layout()
  local b = api.nvim_create_buf(false, true)
  for _, width in ipairs({ 5, 12, 28, 42, 70, 99, 128 }) do
    for _, pane in ipairs({ 'board', 'detail' }) do
      require('compos.view').render(b, pane, session, width, 21)
      for _, line in ipairs(api.nvim_buf_get_lines(b, 0, -1, false)) do
        assert(vim.fn.strdisplaywidth(line) <= width, ('overflow at %s: %s'):format(width, line))
      end
    end
  end
  api.nvim_buf_delete(b, { force = true })
end
local function leave_draft()
  vim.cmd.stopinsert()
  key('q')
end
local function profile(cb)
  cb(nil, {
    {
      name = 'Sample Guest',
      github = 'https://github.com/example',
      bio = 'A source description',
      sources = { 'https://github.com/example' },
    },
    {
      name = 'Sample Guest',
      website = 'https://example.org',
      bio = 'Second source',
      sources = { 'https://example.org' },
    },
  })
end
vim.o.columns, vim.o.lines = 175, 46
c.research()
assert(session.tab == 'Research' and calendar_reads == 0)
see('board', 'Testing')
see('board', 'Incomplete report')
see('detail', 'Initial report')
see('detail', '2/3')
verify_layout()
assert(#session.card.links == 1 and not session.card.image)
fixture('Updated at source')
session:refresh(true)
see('detail', 'Updated at source')
menu({ 'How do I verify this claim?' }, function()
  key('D')
end)
see('composer', 'How do I verify this claim?')
see('composer', 'orchestrate!')
leave_draft()
key('i')
see('composer', 'Research/test.report.json')
leave_draft()
assert(sends == 0)
c.meetings()
assert(calendar_reads == 1 and sessions == 0)
see('board', 'Private event')
see('detail', 'Sample Guest')
verify_layout()
key('i')
see('composer', 'Sample Guest')
assert(not body('composer'):find('Private event'))
assert(not body('composer'):find('example.org'))
leave_draft()
menu({ 1, true, true, 1 }, function()
  key('p')
end)
assert(sessions == 0)
menu({ 1, true, true, 2 }, function()
  key('p')
end)
assert(sessions == 1 and session.tab == 'People')
profile(search_cb)
see('board', 'GitHub')
see('board', 'Personal site')
see('detail', 'Unverified')
verify_layout()
menu({ 2 }, function()
  key('s')
end)
see('detail', 'Saved')
key('j')
menu({ 2 }, function()
  key('s')
end)
key('<Esc>')
assert(#session.rows == 1 and #session.card.links == 2)
key('[t')
see('detail', 'A source description')
see('detail', 'https://example.org')
key('i')
assert(not body('composer'):find('guest@'))
see('composer', 'https://github.com/example')
see('composer', 'https://example.org')
leave_draft()
c.close()
c.meetings('People')
see('board', 'Sample Guest')
menu({ 1, 2 }, function()
  key('s')
end)
assert(#session.card.links == 1)
menu({ 1, true, true, 'https://x.com/sample_guest' }, function()
  key('A')
end)
assert(sessions == 1 and session.card.link.title == 'X')
verify_layout()
menu({ 2 }, function()
  key('s')
end)
key('<Esc>')
assert(#session.card.links == 2)
menu({ 1, true, true, 2 }, function()
  key('p')
end)
c.open('Other')
profile(search_cb)
assert(
  session.tab == 'Open'
    and not session.card
    and not session.meetings
    and not body('detail'):find('Sample Guest')
)
assert(not vim.tbl_contains(session.tabs, 'People') and not vim.tbl_contains(session.tabs, 'Research'))
assert(sessions == 2 and sends == 0)
-- A recurring event may have no attendees. A manually linked source is prep
-- only for the selected occurrence. No guest is added to the calendar.
c.meetings()
local first =
  { id = 'm1', title = 'Conversation', start = stamp + 3600, finish = stamp + 4200, attendees = {} }
local second = vim.tbl_extend('force', first, { id = 'm2', start = stamp + 7200, finish = stamp + 8300 })
session.meetings.agenda = { first, second }
session:render()
menu({ 'Test Speaker', 'Example', 'https://example.org/about' }, function()
  key('A')
end)
menu({ 2 }, function()
  key('s')
end)
key('[t')
see('detail', 'LOCAL PREP CONTACTS')
see('detail', 'Test Speaker')
assert(#session.card.guests == 0 and #session.card.contacts == 1)
key('i')
see('composer', 'attendance unknown')
leave_draft()
key('j')
assert(#session.card.contacts == 0 and #first.attendees == 0 and sessions == 2 and sends == 0)
c.close()
assert(vim.fn.delete(work, 'rf') == 0)
print('Dashboard navigation, private storage, scoped drafts and reviewed sources passed')
