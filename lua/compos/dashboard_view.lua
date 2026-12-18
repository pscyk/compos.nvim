local text = require('compos.view_text')
local meetings = require('compos.meetings')
local M = {}
local function title(f, value, right, face)
  f:pair({ value, 'Accent' }, right and { right, face or 'Dim' })
  f:rule()
end

local function next_section(f, label, suffix)
  f:line()
  f:pair({ label, 'Section' }, suffix and { suffix, 'Muted' })
end

local function card(f, s, r, head, tail, icon, color)
  local on = s.selected and s.selected.kind == 'card' and s.selected.id == r.id
  f:pair(
    { head, on and 'Title' or nil },
    tail and { tail, color or 'Dim' },
    { kind = 'card', id = r.id, label = head },
    on,
    { icon .. ' ', color or 'Mint' }
  )
end

local function tip(f, lhs, rhs)
  f:line({ { lhs .. '  ', 'Mint' }, { rhs, 'Dim' } })
end

local function schedule(f, s)
  local m = s.meetings
  local status = m.loading and 'Reading calendar…' or m.source or 'No calendar'
  if m.as_of and not m.loading then
    status = status .. ' · ' .. os.date('%d %b %H:%M', m.as_of)
  end
  f:line({ { status, 'Dim' } })
  if m.sync_error and not m.loading then
    f:wrap(m.as_of and 'Saved snapshot · live updates unavailable' or m.sync_error, 'Warn')
    if m.as_of then
      f:line({ { ':ComposGoogleConnect  ', 'Mint' }, { 'Google Calendar', 'Dim' } })
    end
  end
  if m.error then
    f:wrap(m.error, 'Error')
  end
  local day
  for _, row in ipairs(s.rows) do
    local ev = row.event
    local d = os.date('%a %d %b', ev.start)
    if d ~= day then
      day = d
      next_section(f, d:upper(), os.date('%Z', ev.start))
    end
    local time = ev.all_day and 'All day' or os.date('%H:%M', ev.start)
    local active = ev.start <= os.time()
    card(f, s, row, row.title, active and 'Now' or nil, time, active and 'Mint' or 'Cyan')
    if #row.guests > 0 then
      local names = {}
      for _, g in ipairs(row.guests) do
        names[#names + 1] = g.name or 'Guest'
      end
      f:line({ { '       ' .. table.concat(names, ', '), 'Muted' } })
    elseif ev.location and not ev.location:match('^https?://') then
      f:line({ { '       ' .. ev.location, 'Muted' } })
    end
  end
end

local function people(f, s)
  local m = s.meetings
  if m.search then
    f:line({
      { m.search.name, 'Title' },
      { m.search.organization ~= '' and ' · ' .. m.search.organization or '', 'Dim' },
    })
    tip(f, 'Esc', 'Back to saved people')
    tip(f, 'A', 'Add a missing link')
    if m.warning then
      f:wrap(m.warning, 'Warn')
    end
    if m.waiting then
      f:line({ { 'Looking for public profiles…', 'Cyan' } })
    end
  else
    tip(f, 'p', 'Search with Exa    A  Add a link')
  end
  for _, row in ipairs(s.rows) do
    f:line()
    if row.kind == 'person' then
      card(f, s, row, row.title, tostring(#row.links) .. ' saved', '●', 'Mint')
      f:line({
        {
          '  ' .. (row.profile.organization ~= '' and row.profile.organization or row.links[1].title),
          'Dim',
        },
      })
    else
      local saved = meetings.contains(m.saved[row.person], row.link.url)
      card(
        f,
        s,
        row,
        row.link.title,
        saved and 'Saved' or 'Review',
        saved and '✓' or '○',
        saved and 'Mint' or 'Cyan'
      )
      f:line({ { '  ' .. row.link.url:gsub('^https://', ''), 'Dim' } })
      if row.summary and row.summary ~= '' then
        f:line({ { '  ' .. row.summary, 'Muted' } })
      end
    end
  end
end

function M.board(f, s)
  if s.tab == 'Meetings' then
    schedule(f, s)
  elseif s.tab == 'People' then
    people(f, s)
  else
    local n = 0
    for _, row in ipairs(s.chats) do
      if row.state == 'working' then
        n = n + 1
      end
    end
    f:pair({ 'RESEARCH LIBRARY', 'Section' }, { n .. ' working', 'Dim' })
    for _, r in ipairs(s.rows) do
      f:line()
      card(f, s, r, r.title, nil, r.image and '▧' or '▤', 'Cyan')
      local desc = (r.topic or 'Report') .. '  ·  ' .. #r.links .. ' links'
      f:pair({ '  ' .. desc, 'Dim' }, r.updated and { r.updated, 'Muted' })
    end
    if #s.invalid_reports > 0 then
      f:wrap('Incomplete report · ' .. s.invalid_reports[1], 'Warn')
    end
    f:line()
    tip(f, 'D', 'Start deep research')
  end
  if #s.rows == 0 then
    f:line()
    if s.filter ~= '' then
      tip(f, 'Esc', 'No matches. Clear the filter.')
    elseif s.tab == 'Research' then
      f:wrap('Add reports under Research/ or start a new question.', 'Dim')
    elseif s.tab == 'Meetings' and not s.meetings.loading then
      f:wrap('No upcoming meetings in this view.', 'Dim')
    elseif s.tab == 'People' and not s.meetings.waiting then
      f:wrap(
        s.meetings.search and 'No matching profiles found. Try a more specific name.'
          or 'No reviewed people yet.',
        'Dim'
      )
    end
  end
end

function M.figure(f, path, caption, group)
  if not path then
    return
  end
  if require('compos.files').resolve(group, path) ~= path then
    return f:wrap('Image moved outside the workspace.', 'Warn')
  end
  local media = require('compos.media')
  local ok, reason = media.check(path)
  if not ok then
    return f:wrap(reason, 'Warn')
  end
  ok, reason = media.available()
  if not ok then
    return f:wrap(reason, 'Warn')
  end
  f:line()
  local height = math.max(4, math.min(22, math.floor(f.height * 0.50), math.ceil(f.width * 0.35)))
  f.figure = { path = path, top = #f.lines + 1, height = height }
  for _ = 1, height do
    f:line()
  end
  if caption then
    f:wrap(caption, 'Dim')
  end
end

local function bar(f, b)
  local count = ('%g/%g'):format(b.value, b.total)
  local label = text.fit(b.label, math.max(3, math.min(20, math.floor(f.width * 0.31))))
  local width = math.min(42, f.width - math.max(12, text.width(label)) - #count - 4)
  if width < 5 then
    return f:pair({ label, 'Dim' }, { count, 'Mint' })
  end
  local value = math.floor(width * b.value / b.total + 0.5)
  f:line({
    { label .. string.rep(' ', math.max(0, 12 - text.width(label))) .. '  ', 'Dim' },
    { string.rep('━', value), 'Mint' },
    { string.rep('━', width - value), 'Rule' },
    { '  ' .. count, 'Title' },
  })
end

local function report(f, row, group)
  title(f, (row.topic or 'RESEARCH'):upper(), row.updated)
  f:wrap(row.title, 'Title')
  f:line()
  f:wrap(row.summary)
  if #row.bars > 0 then
    f:line()
    for _, b in ipairs(row.bars) do
      bar(f, b)
    end
  end
  M.figure(f, row.image, row.caption, group)
  for _, section in ipairs({ { 'FINDINGS', row.findings }, { 'OPEN QUESTIONS', row.questions } }) do
    if #section[2] > 0 then
      next_section(f, section[1])
      for _, item in ipairs(section[2]) do
        f:wrap(item, nil, '  • ')
      end
    end
  end
  if #row.links > 0 then
    next_section(f, 'SOURCES & ARTIFACTS', 'gx  open')
    for _, link in ipairs(row.links) do
      f:line({ { link.url and '  ↗  ' or '  ▤  ', 'Muted' }, { link.title, 'Link' } })
    end
  end
end

local function background(f, links)
  for _, link in ipairs(links) do
    f:line()
    f:pair({ link.title, 'Blue' }, link.reviewed and { os.date('%d %b %Y', link.reviewed), 'Muted' })
    if link.role or link.organization then
      f:wrap((link.role or '') .. (link.organization and ' · ' .. link.organization or ''), 'Title')
    end
    if link.bio and link.bio ~= '' then
      f:wrap(link.bio)
    end
    f:wrap(link.url, 'Link')
  end
end

local function event(f, row)
  local ev = row.event
  title(f, 'MEETING', os.date('%a %d %b %Y', ev.start))
  f:wrap(row.title, 'Title')
  f:line()
  f:line({
    {
      ev.all_day and 'All day' or os.date('%H:%M', ev.start) .. ' – ' .. os.date('%H:%M %Z', ev.finish),
      'Cyan',
    },
  })
  if ev.location and not ev.location:match('^https?://') then
    f:wrap(ev.location, 'Dim')
  end
  if ev.url then
    tip(f, 'gx', 'Open meeting or calendar link')
  end
  next_section(f, 'ATTENDEES', 'p  search  ·  A  add link')
  if #row.guests == 0 then
    f:wrap('No guest names on this invitation. Press p to search by name.', 'Dim')
  end
  for _, guest in ipairs(row.guests) do
    f:line()
    f:wrap(guest.name or guest.email or 'Attendee', 'Title')
    if guest.name and guest.email then
      f:wrap(guest.email, 'Muted')
    end
    if guest.profile then
      background(f, guest.profile.links)
    else
      f:wrap('No reviewed sources yet.', 'Dim')
    end
  end
  f:line()
  if #row.contacts > 0 then
    next_section(f, 'LOCAL PREP CONTACTS', 'Only on this device')
    for _, person in ipairs(row.contacts) do
      f:wrap(person.title, 'Title')
      background(f, person.links)
    end
    f:line()
  end
  tip(f, 'i', 'Draft a meeting brief')
end

function M.detail(f, s)
  local row = s.card
  if not row then
    if s.tab == 'Meetings' then
      title(f, 'CALENDAR')
      tip(f, 'r', 'Refresh upcoming meetings')
      f:wrap(
        'Run :ComposGoogleConnect for Google Calendar or :ComposCalendarConnect for Apple Calendar.',
        'Dim'
      )
    elseif s.tab == 'People' then
      title(f, 'PEOPLE')
      f:wrap('Search LinkedIn, GitHub, X and personal websites. Review each source before saving it.')
      f:line()
      tip(f, 'p', 'Search by name and organization')
      tip(f, 'A', 'Add a known link without searching')
    else
      title(f, 'DEEP RESEARCH')
      tip(f, 'D', 'Start with a question')
      f:wrap(
        'Review the draft before sending. Follow workers in Agents. Reports appear here when saved.',
        'Dim'
      )
    end
  elseif row.kind == 'report' then
    report(f, row, s.group)
  elseif row.kind == 'event' then
    event(f, row)
  else
    local saved = row.kind == 'person' or meetings.contains(s.meetings.saved[row.person], row.link.url)
    title(
      f,
      saved and 'REVIEWED SOURCES' or 'POSSIBLE MATCH',
      saved and 'Saved' or 'Unverified',
      saved and 'Mint' or 'Warn'
    )
    f:wrap(row.title, 'Title')
    if not saved then
      f:wrap(
        'Check the organization, role and cross-links before saving. Names alone can be ambiguous.',
        'Dim'
      )
    end
    background(f, row.links)
    f:line()
    tip(f, 'gx', 'Inspect a source')
    tip(f, 's', saved and 'Remove a saved source' or 'Review and save this source')
  end
end

return M
