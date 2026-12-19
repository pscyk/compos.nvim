local text = require('compos.view_text')
local meetings = require('compos.meetings')
local research = require('compos.research')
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

function M.reserve_figure(f, path, caption, group, slot, png, max_height)
  if png then
    if type(png) ~= 'string' or #png > 16 * 1024 * 1024 or not vim.startswith(png, '\137PNG\r\n\26\n') then
      f:wrap('Invalid figure image.', 'Warn')
      return false
    end
  else
    if not path then
      return false
    end
    if require('compos.files').resolve(group, path) ~= path then
      f:wrap('Image moved outside the workspace.', 'Warn')
      return false
    end
    local ok, reason = require('compos.media').check(path)
    if not ok then
      f:wrap(reason, 'Warn')
      return false
    end
  end
  local ok, reason = require('compos.media').available()
  if not ok then
    f:wrap(reason, 'Warn')
    return false
  end
  f:line()
  local height = max_height and math.max(4, math.min(math.max(4, f.height - 2), math.floor(max_height)))
    or math.max(4, math.min(22, math.floor(f.height * 0.50), math.ceil(f.width * 0.35)))
  local desc = {
    slot = slot or 'primary',
    path = path,
    top = #f.lines + 1,
    height = height,
    png = png,
  }
  f.figures = f.figures or {}
  f.figures[#f.figures + 1] = desc
  if not f.figure then
    f.figure = desc
  end
  for _ = 1, height do
    f:line()
  end
  if caption then
    f:wrap(caption, 'Dim')
  end
  return true
end

function M.figure(f, path, caption, group)
  M.reserve_figure(f, path, caption, group, 'primary', nil)
end

function M.confidence_bar(f, label, value, total, face)
  value = type(value) == 'number' and value == value and value or 0
  total = type(total) == 'number' and total == total and total > 0 and total or 1
  local ratio = math.max(0, math.min(1, value / total))
  local right = total == 1 and ('%d%%'):format(math.floor(ratio * 100 + 0.5))
    or ('%g/%g'):format(value, total)
  local lbl = text.fit(text.clean(label or ''), math.max(3, math.min(20, math.floor(f.width * 0.31))))
  local lbl_pad = math.max(12, text.width(lbl))
  local width = math.min(42, f.width - lbl_pad - #right - 4)
  local ink = face or (ratio >= 0.75 and 'ConfHigh' or ratio >= 0.45 and 'ConfMid' or 'ConfLow')
  if width < 5 then
    return f:pair({ lbl, 'Dim' }, { right, ink })
  end
  local fill_ch = '━'
  local empty_ch = '░'
  local cell = text.width(fill_ch)
  local cells = math.max(1, math.floor(width / math.max(1, cell)))
  local n = math.floor(cells * ratio + 0.5)
  f:line({
    { lbl .. string.rep(' ', math.max(0, 12 - text.width(lbl))) .. '  ', 'Dim' },
    { string.rep(fill_ch, n), ink },
    { string.rep(empty_ch, cells - n), 'Rule' },
    { '  ' .. right, 'Title' },
  })
end

local function bar(f, b)
  M.confidence_bar(f, b.label, b.value, b.total, 'Mint')
end

local claim_glyph = {
  verified = { '✓', 'ConfHigh' },
  disputed = { '✗', 'ConfLow' },
  unverified = { '?', 'ConfMid' },
}

local cell_glyph = {
  yes = { '✓', 'ConfHigh' },
  no = { '✗', 'ConfLow' },
  partial = { '~', 'ConfMid' },
  unknown = { '?', 'Muted' },
}

local function report_claims(f, row)
  if type(row.claims) ~= 'table' or #row.claims == 0 then
    return
  end
  next_section(f, 'CLAIMS', 'K dossier · X red-team')
  local ordered = vim.list_slice(row.claims, 1)
  local rank = { disputed = 1, unverified = 2, verified = 3 }
  table.sort(ordered, function(a, b)
    local x, y = rank[a.status] or 2, rank[b.status] or 2
    if x ~= y then
      return x < y
    end
    return tostring(a.id or '') < tostring(b.id or '')
  end)
  for _, c in ipairs(ordered) do
    local g = claim_glyph[c.status] or claim_glyph.unverified
    local srcs = ''
    if type(c.sources) == 'table' and #c.sources > 0 then
      local refs = {}
      for _, ref in ipairs(c.sources) do
        refs[#refs + 1] = tostring(ref)
      end
      srcs = ' [' .. table.concat(refs, ',') .. ']'
    end
    local entry_id = 'claim:' .. tostring(row.id) .. '#' .. tostring(c.id)
    local status_text = c.status == 'disputed' and ' DISPUTED ' or (c.status or 'unverified'):upper()
    local badge_hl = c.status == 'disputed' and 'ConflictBadge' or g[2]
    f:pair(
      { c.text, c.status == 'disputed' and 'Title' or nil },
      { status_text, badge_hl },
      { kind = 'claim', id = entry_id, report = row.id, label = c.text },
      false,
      { '  ' .. g[1] .. ' ', g[2] }
    )
    if type(c.confidence) == 'number' then
      local conf_face = c.status == 'disputed' and 'ConfLow'
        or (c.confidence >= 0.75 and 'ConfHigh' or c.confidence >= 0.45 and 'ConfMid' or 'ConfLow')
      M.confidence_bar(f, '  conf' .. srcs, c.confidence, 1, conf_face)
    elseif srcs ~= '' then
      f:line({ { '    ' .. vim.trim(srcs), 'Muted' } })
    end
    if c.counter and c.counter ~= '' then
      f:wrap('✗ Counter: ' .. c.counter, 'ConflictBg', '    ')
    end
  end
end

local function report_entities(f, row)
  if type(row.entities) ~= 'table' or #row.entities == 0 then
    return
  end
  next_section(f, 'ENTITIES', #row.entities .. ' indexed')
  for _, e in ipairs(row.entities) do
    local tag = ' ' .. (e.kind or 'topic'):upper() .. ' '
    local meta = {}
    if e.role and e.role ~= '' then
      meta[#meta + 1] = e.role
    end
    if e.org and e.org ~= '' then
      meta[#meta + 1] = e.org
    end
    f:pair(
      { e.name, 'Cyan' },
      #meta > 0 and { table.concat(meta, ' · '), 'Dim' } or nil,
      { kind = 'entity', id = require('compos.intel').entity_id(e.kind, e.name), label = e.name },
      false,
      { '  ' .. tag .. ' ', 'EntityTag' }
    )
    if e.summary and e.summary ~= '' then
      f:wrap(e.summary, 'Dim', '    ')
    end
  end
end

local function report_timeline(f, row)
  if type(row.timeline) ~= 'table' or #row.timeline == 0 then
    return
  end
  next_section(f, 'TIMELINE')
  for _, t in ipairs(row.timeline) do
    f:pair({ '  ' .. (t.date or ''), 'Cyan' }, t.source and { t.source, 'Muted' } or nil)
    f:wrap(t.event or '', nil, '    ')
  end
end

function M.matrix_diff(f, diff, indent)
  if type(diff) ~= 'table' then
    return
  end
  indent = indent or '  '
  local usable = math.max(8, f.width - text.width(indent))
  if usable >= 36 then
    local col = math.floor((usable - 3) / 2)
    local lt = text.fit(text.clean(diff.left_title or 'Source A'), col)
    local rt = text.fit(text.clean(diff.right_title or 'Source B'), col)
    f:line({
      indent,
      { lt .. string.rep(' ', math.max(0, col - text.width(lt))), 'DiffAdd' },
      { ' │ ', 'Rule' },
      { rt, 'DiffDel' },
    })
    local lq = text.clean(diff.left_quote or '')
    local rq = text.clean(diff.right_quote or '')
    local function chunk(s, w)
      local out, cur = {}, ''
      for word in s:gmatch('%S+') do
        if cur ~= '' and text.width(cur .. ' ' .. word) > w then
          out[#out + 1] = cur
          cur = word
        else
          cur = cur == '' and word or (cur .. ' ' .. word)
        end
      end
      if cur ~= '' then
        out[#out + 1] = cur
      end
      return out
    end
    local lc, rc = chunk(lq, col), chunk(rq, col)
    for i = 1, math.max(#lc, #rc) do
      local l, r = lc[i] or '', rc[i] or ''
      f:line({
        indent,
        { text.fit(l, col) .. string.rep(' ', math.max(0, col - text.width(text.fit(l, col)))), 'Dim' },
        { ' │ ', 'Rule' },
        { text.fit(r, col), 'Dim' },
      })
    end
  else
    f:wrap((diff.left_title or 'Source A') .. ': ' .. (diff.left_quote or ''), 'Mint', indent)
    f:wrap((diff.right_title or 'Source B') .. ': ' .. (diff.right_quote or ''), 'Error', indent)
  end
end

local function report_matrix(f, row, s)
  local m = row.matrix
  if type(m) ~= 'table' or type(m.sources) ~= 'table' or type(m.rows) ~= 'table' or #m.rows == 0 then
    return
  end
  next_section(f, 'EVIDENCE MATRIX', #m.sources .. ' sources')
  local legend = {}
  for i, src in ipairs(m.sources) do
    legend[#legend + 1] = ('S%d %s'):format(i, text.clean(src))
  end
  f:wrap(table.concat(legend, ' · '), 'Muted', '  ')
  local col_w = 3
  local cells_w = #m.sources * col_w
  local claim_w = math.max(8, f.width - cells_w - 2)
  local hdr =
    { { text.fit('Claim', claim_w) .. string.rep(' ', math.max(0, claim_w - text.width('Claim'))), 'Muted' } }
  for i = 1, #m.sources do
    local sname = text.fit('S' .. i, col_w - 1)
    hdr[#hdr + 1] = { ' ' .. sname .. string.rep(' ', math.max(0, col_w - 1 - text.width(sname))), 'Cyan' }
  end
  f:line(hdr)
  local expanded = s and s.matrix_diff_id
  for i, mr in ipairs(m.rows) do
    local mid = 'matrix:' .. tostring(row.id) .. '#' .. i
    local label = text.fit(text.clean(mr.claim), claim_w)
    local runs = {
      {
        label .. string.rep(' ', math.max(0, claim_w - text.width(label))),
        mr.diff and 'Title' or nil,
      },
    }
    for j = 1, #m.sources do
      local g = cell_glyph[mr.cells and mr.cells[j]] or cell_glyph.unknown
      runs[#runs + 1] = { '  ' .. g[1], g[2] }
    end
    f:line(
      runs,
      { kind = 'matrix_row', id = mid, report = row.id, has_diff = mr.diff ~= nil, label = mr.claim }
    )
    if mr.diff and expanded == mid then
      M.matrix_diff(f, mr.diff, '    ')
    end
  end
end

local function report(f, row, group, s)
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
  local figs = research.figures(row)
  if #figs > 0 then
    local idx = ((s and s.figure_idx or 1) - 1) % #figs + 1
    local fig = figs[idx]
    if #figs > 1 then
      f:line()
      f:pair({ ('FIGURE %d/%d'):format(idx, #figs), 'Section' }, { '[f/]f cycle · P pin', 'Muted' })
    end
    M.reserve_figure(f, fig.path, fig.caption, group, 'primary', nil)
  end
  report_claims(f, row)
  for _, section in ipairs({ { 'FINDINGS', row.findings }, { 'OPEN QUESTIONS', row.questions } }) do
    if #section[2] > 0 then
      next_section(f, section[1])
      for _, item in ipairs(section[2]) do
        f:wrap(item, nil, '  • ')
      end
    end
  end
  report_entities(f, row)
  report_timeline(f, row)
  report_matrix(f, row, s)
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
    report(f, row, s.group, s)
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
