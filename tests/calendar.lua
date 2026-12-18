-- No signed-in calendar, network request or macOS prompt. Provider calls are fixtures.
local calendar = require('compos.calendar')
local rpc = require('compos.rpc')
local now = 1797588000 -- 18 Dec 2026, 10:00 UTC
local opts = { now = now, days = 1, self_emails = { 'owner@EXAMPLE.TEST' } }
local google = {
  id = 'primary',
  iCalUID = 'shared',
  summary = 'Design\nreview',
  description = 'PRIVATE note',
  start = { dateTime = '2026-12-18T15:30:00.000+05:30' },
  ['end'] = { dateTime = '2026-12-18T02:45:00-0800' },
  attendees = {
    { displayName = 'Owner', email = 'owner@example.test' },
    { displayName = 'Second account', self = true },
    { displayName = 'Room', resource = true },
    { email = 'declined@example.test', responseStatus = 'declined' },
    { displayName = 'Guest', email = 'guest@example.test' },
  },
  organizer = { email = 'GUEST@example.test' },
  conferenceData = {
    entryPoints = {
      { entryPointType = 'phone', uri = 'tel:123' },
      { entryPointType = 'video', uri = 'https://video.example.test/room' },
    },
  },
  htmlLink = 'https://calendar.example.test/entry',
}
local apple = {
  uid = 'shared',
  start = now + 4000,
  finish = now + 4100,
  title = 'Next occurrence',
  attendees = { { name = 'Other guest', email = 'guest2@example.test' }, { name = 'Me', self = true } },
  location = 'https://meet.example.test/call',
}
local native = {
  event_id = 'work|entry',
  summary = 'In progress',
  starts_at = os.date('%Y-%m-%d %H:%M', now - 300),
  ends_at = os.date('%Y-%m-%d %H:%M', now + 300),
  attendees = { 'vendor@example.test' },
  url = 'javascript:bad()',
}
local result = calendar.normalize({
  apple,
  google,
  native,
  google,
  { title = 'Ended', start = now - 100, finish = now },
  { title = 'Too late', start = now + 86400, finish = now + 90000 },
  { title = 'Cancelled', start = now, finish = now + 10, status = 'cancelled' },
  { title = 'Declined', start = now, finish = now + 10, attendees = { { self = true, declined = true } } },
  { title = 'Invalid', start = '2026-02-30', finish = now + 10 },
}, opts)
assert(#result == 3, vim.inspect(result))
assert(result[1].title == 'In progress' and result[1].start == now - 300 and not result[1].url)
assert(result[1].attendees[1].email == 'vendor@example.test' and not result[1].attendees[1].name)
assert(result[2].title == 'Design review' and result[2].start == now and result[2].finish == now + 2700)
assert(result[2].url == 'https://video.example.test/room')
assert(#result[2].attendees == 1 and result[2].attendees[1].name == 'Guest')
assert(not vim.inspect(result):find('PRIVATE'))
assert(result[3].id ~= result[2].id and result[3].url == 'https://meet.example.test/call')
assert(result[3].attendees[1].name == 'Other guest' and #result[3].attendees == 1)
local connector = calendar.normalize({
  events = {
    {
      id = 'remote',
      i_cal_uid = 'shared',
      summary = 'Invite',
      hangout_link = 'https://meet.example.test/new',
      attendees = {
        { display_name = 'Shared guest', email = 'shared@example.test' },
        { is_self = true, email = 'me@example.test' },
        { display_name = 'No', response_status = 'declined' },
      },
      start = '2026-12-18T10:00:00Z',
      ['end'] = '2026-12-18T10:30:00Z',
    },
    { start = now, finish = now + 90, my_response_status = 'declined' },
  },
}, opts)
assert(#connector == 1 and connector[1].id == result[2].id and connector[1].finish == now + 1800)
assert(connector[1].url == 'https://meet.example.test/new' and #connector[1].attendees == 1)
assert(connector[1].attendees[1].name == 'Shared guest')
local d = os.time({ year = 2026, month = 12, day = 18, hour = 0 })
local day = calendar.normalize({
  items = {
    {
      summary = 'All day',
      start = { date = '2026-12-18' },
      ['end'] = { date = '2026-12-19' },
      attendees = 4,
      url = 'https://example.test@substitute.invalid/here',
    },
  },
}, { now = d })
assert(#day == 1 and day[1].all_day and day[1].start == d and day[1].attendee_count == 4)
assert(#day[1].attendees == 0 and day[1].url == nil)
local dst = calendar.normalize(
  { { start = '2026-03-08T02:30:00Z', ['end'] = '2026-03-08T14:30:00+0100' } },
  { now = 1772928000 }
)
assert(
  #dst == 1
    and os.date('!%F %T', dst[1].start) == '2026-03-08 02:30:00'
    and dst[1].finish - dst[1].start == 39600
)

-- A display name shared by two guests is not an identity. Preserve both
-- choices, including after a private cache round trip.
local same = calendar.normalize({
  {
    id = 'namesakes',
    start = now,
    finish = now + 1500,
    attendees = {
      { name = 'Sam Example', organization = 'One' },
      { name = 'Sam Example', organization = 'Two' },
      { name = 'Taylor', email = 'first@example.org' },
      { name = 'Taylor', email = 'second@example.org' },
      { email = 'address-one@example.org' },
      { name = 'address-two@example.org', email = 'address-two@example.org' },
      { name = 'Avery', email = 'SHARED@example.org' },
      { name = 'Different guest', email = 'shared@example.org' },
      { displayName = 'imposter@example.org' },
      { email = 'invalid' },
      {},
    },
    organizer = { email = 'address-one@example.org' },
  },
}, opts)
local people = same[1].attendees
assert(#people == 8)
assert(people[1].organization == 'One' and people[2].organization == 'Two')
for _, i in ipairs({ 1, 2, 7, 8 }) do
  assert(people[i].ambiguous and people[i].ordinal == i)
end
assert(not people[3].ambiguous and not people[4].ambiguous and people[3].email ~= people[4].email)
assert(not people[5].name and not people[6].name and people[5].email ~= people[6].email)
assert(vim.deep_equal(calendar.normalize(vim.json.decode(vim.json.encode(same)), opts), same))

-- Malformed cache fields, empty provider envelopes and invalid row types must
-- never raise during the first render or become keys for a saved identity.
for _, v in ipairs({ true, 42, 'oops', vim.NIL, { items = 12 }, { events = 'bad' } }) do
  assert(#calendar.normalize(v, opts) == 0)
end
local cleaned = calendar.normalize({
  false,
  19,
  'bad',
  vim.NIL,
  {},
  { start = {}, finish = now + 10 },
  { start = now, finish = math.huge },
  {
    id = 5,
    title = 12,
    start = now,
    finish = now + 60,
    attendee_count = -22,
    attendees = {
      false,
      19,
      { name = true, email = 19 },
      { email = 'one@example.test', organization = 13 },
      { email = 'two@example.test', name = 'https://meet.example.org/secret' },
    },
    organizer = 7,
    url = 32,
    conferenceData = { entryPoints = { false, 35 } },
  },
}, { now = now, self_emails = { false, 12 } })
assert(#cleaned == 1 and cleaned[1].title == '(Untitled)' and type(cleaned[1].id) == 'string')
assert(cleaned[1].attendee_count == 2 and cleaned[1].attendees[1].name == nil)
assert(cleaned[1].attendees[2].name == nil and not cleaned[1].url)

local function call(fn, ...)
  local args = { ... }
  local finished, e, value, meta
  args[#args + 1] = function(err, v, m)
    assert(not finished, 'multiple callback')
    finished, e, value, meta = true, err, v, m
  end
  fn(unpack(args))
  assert(
    vim.wait(4000, function()
      return finished
    end),
    'calendar timeout'
  )
  return e, value, meta
end
local real_rpc = rpc.request
local original_select, original_open = vim.ui.select, vim.ui.open
local opened, selection = 0, nil
local consent_url = 'https://accounts.google.com/o/oauth2/v2/auth?state=example'
vim.ui.open = function(url)
  assert(url == consent_url)
  opened = opened + 1
  return {}
end
local candidate = {}
rpc.request = function(expr, cb)
  assert(selection == 2 or selection == 3, 'Cancelled consent reached Compos')
  local scopes = '"https://www.googleapis.com/auth/calendar.readonly"'
  if selection == 3 then
    scopes = scopes .. ' "https://www.googleapis.com/auth/calendar.events.owned"'
  end
  assert(expr:find("(google-oauth-start! src '(" .. scopes .. '))', 1, true))
  assert(not expr:find('gmail') and not expr:find('drive') and not expr:find('google%-http!'))
  cb(nil, candidate)
end
vim.ui.select = function(options, ui_opts, cb)
  assert(options[1] == 'Cancel' and options[2] == 'Read calendars only' and #options == 3)
  assert(options[3]:find('create, edit or delete events on calendars you own', 1, true))
  assert(ui_opts.prompt:find('email', 1, true))
  cb(options[selection], selection)
end
local function cancelled(i)
  selection = i
  local denied, started = call(calendar.google_connect)
  assert(not denied and not started and opened == 0)
end
cancelled() -- Dismiss the picker.
cancelled(1) -- Choose Cancel.
cancelled(4) -- Unexpected picker result.
local picker = vim.ui.select
vim.ui.select = function(options, _, cb)
  cb(options[2], 3) -- A mismatched index must never expand a read-only grant.
end
cancelled()
vim.ui.select = picker
selection = 2
for _, reply in ipairs({
  { reason = 'package' },
  { reason = 'client' },
  { reason = 'pending' },
  { url = 'https://other.example.org/o/oauth2/v2/auth?state=mock' },
}) do
  candidate = reply
  assert(call(calendar.google_connect) and opened == 0)
end
candidate = { url = consent_url }
-- Reconnecting after opting in must still respect an explicit read-only choice.
for n, i in ipairs({ 2, 3, 2 }) do
  selection = i
  local err, ok = call(calendar.google_connect)
  assert(not err and ok and opened == n)
end
vim.ui.select, vim.ui.open = original_select, original_open
local requests = {}
rpc.request = function(expr, cb)
  table.insert(requests, expr)
  assert(expr:find('"GET"', 1, true) and not expr:find('POST') and not expr:find('PATCH'))
  assert(not expr:find('Unsafe(', 1, true))
  if #requests == 1 then
    return cb(
      nil,
      { provider = 'google', account = 'selected', events = { apple }, next = 'Unsafe("input")' }
    )
  end
  assert(expr:find("'pageToken", 1, true))
  cb(nil, { provider = 'google', events = { google } })
end
local err, events, source =
  call(calendar.fetch, vim.tbl_extend('force', opts, { account = 'Unsafe("account")', provider = 'google' }))
assert(not err and #events == 2 and events[1].title == 'Design review' and source == 'google')
assert(#requests == 2)
for _, response in ipairs({
  { provider = 'compos', events = {} },
  { failed = true },
  { missing = true },
  { multiple = true },
  {
    provider = 'google',
    events = 'bad',
  },
}) do
  rpc.request = function(_, cb)
    cb(nil, response)
  end
  local problem, ev = call(calendar.fetch, { provider = 'google' })
  assert(problem and not ev, 'Calendar failure must not erase a previous snapshot')
end
rpc.request = function(_, cb)
  cb(nil, { provider = 'google', events = {} })
end
local empty_err, no_rows = call(calendar.fetch, { provider = 'google' })
assert(not empty_err and #no_rows == 0, 'Confirmed Google empty window must clear stale rows')
rpc.request = real_rpc

local function multi(fail)
  local n = 0
  rpc.request = function(_, cb)
    n = n + 1
    if n == 1 then
      local targets = {
        { id = 'one', email = 'me@here.test' },
        { id = 'two', email = 'me@other.test' },
      }
      return cb(nil, { multiple = true, targets = targets })
    end
    if n == 3 and fail then
      return cb('offline')
    end
    local guests = { { email = 'me@here.test' }, { email = 'me@other.test' }, { email = 'guest@there.test' } }
    local shared = { id = 'same', start = now, finish = now + 120, title = 'Shared', attendees = guests }
    return cb(nil, { provider = 'google', events = { shared } })
  end
  local err, ev = call(calendar.fetch, { provider = 'google', all_google = true, now = now })
  assert(n == 3)
  if fail then
    assert(err and not ev)
  else
    assert(not err and #ev == 1 and #ev[1].attendees == 1)
  end
end
multi(false)
multi(true)
rpc.request = real_rpc

-- Exercise the opt-in boundary. The script never starts in this test.
if vim.fn.has('mac') == 1 and vim.uv.fs_stat('/Library/Developer/CommandLineTools/usr/bin/swift') then
  local system, select = vim.system, vim.ui.select
  local commands = {}
  vim.system = function(cmd, _, cb)
    assert(cmd[2]:match('support/calendar%.swift$'))
    table.insert(commands, cmd[3])
    local data = cmd[3] == 'events' and { granted = true, events = { apple } }
      or { granted = cmd[3] == 'connect' }
    cb({ code = 0, stdout = vim.json.encode(data) })
  end
  local error_message, rows, p = call(calendar.fetch, { provider = 'eventkit', now = now })
  assert(not error_message and rows[1].title == apple.title and p == 'eventkit')
  vim.ui.select = function(choices, _, cb)
    assert(choices[1] == 'Cancel')
    cb(choices[1], 1)
  end
  local problem, choice = call(calendar.connect)
  assert(not problem and not choice and vim.deep_equal(commands, { 'events', 'status' }))
  vim.ui.select = function(choices, _, cb)
    cb(choices[2], 2)
  end
  problem, choice = call(calendar.connect)
  assert(
    not problem
      and choice == 'eventkit'
      and vim.deep_equal(commands, { 'events', 'status', 'status', 'connect' })
  )
  vim.system, vim.ui.select = system, select
end

-- Optionally run the actual Scheme read path against an isolated test daemon.
if vim.env.COMPOS_NVIM_SOCKET and vim.env.COMPOS_NVIM_SOCKET ~= '' then
  local err1, home = call(real_rpc, '(compos-home)')
  local path = not err1 and vim.uv.fs_realpath(home)
  assert(path and (path:match('^/private/tmp/') or path:match('^/tmp/')), 'test daemon only')
  rpc.request = function(expr, cb)
    local wrapped = [[(let ((calendar-events (lambda (from to)
                  '((event_id "cal|1" summary "Native" starts_at "2026-12-18 12:30" ends_at "2026-12-18 12:45" attendees ("guest@example.test")))))
                     (calendar-sources (lambda () '((work provider macos))))
                     (google-accounts (lambda () '((id "test-id"))))
                     (google-http! (lambda (id method url params body)
                         (unless (and (equal? method "GET") (not body) (equal? id "test-id")
                           (equal? url "https://www.googleapis.com/calendar/v3/calendars/primary/events")
                           (equal? (plist-get params 'singleEvents) "true")) (error "Expected events listing"))
                         '(ok #t data (items ((id "remote" summary "Google"
                           start (dateTime "2026-12-18T12:45:00Z") end (dateTime "2026-12-18T13:00:00Z")
                           attendees ((displayName "Google Guest" email "person@example.test")))))))))
                   ]] .. expr:gsub("%(boundp '[%w!%-]+%)", '#t') .. ')'
    return real_rpc(wrapped, cb)
  end
  for _, provider in ipairs({ 'compos', 'google' }) do
    local rpc_err, rows, p = call(calendar.fetch, { provider = provider, now = now - 86400, days = 4 })
    assert(not rpc_err and p == provider and #rows == 1, vim.inspect({ rpc_err, rows, p }))
    assert(rows[1].title == (provider == 'google' and 'Google' or 'Native'))
  end
  rpc.request = real_rpc
end
print('Calendar normalization, read-only fetch and opt-in tests passed')
