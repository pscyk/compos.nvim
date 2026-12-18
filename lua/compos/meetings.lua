local store = require('compos.meeting_store')
local calendar = require('compos.calendar')
local exa = require('compos.people')
local text = require('compos.view_text')
local M = {}

local function id(s)
  return vim.fn.sha256(s)
end

local function guest_id(guest, event)
  -- Bind to both fields. A reused address with a different display name
  -- cannot inherit a profile silently. Unnamed matches stay local to one invite.
  local who = (guest.name or ''):lower()
  local identity = guest.email and 'address/' .. guest.email:lower() or 'event/' .. event.id
  return id(identity .. '/' .. who .. '/' .. tostring(guest.ordinal or ''))
end

local function profile_rows(state)
  local rows = {}
  for key, profile in pairs(state.saved or {}) do
    if
      type(profile) == 'table'
      and type(profile.name) == 'string'
      and type(profile.links) == 'table'
      and #profile.links > 0
    then
      rows[#rows + 1] = {
        kind = 'person',
        id = 'person-' .. key,
        title = profile.name,
        profile = profile,
        links = profile.links,
        person = key,
      }
    end
  end
  table.sort(rows, function(a, b)
    return a.title:lower() < b.title:lower()
  end)
  state.people = rows
end

function M.load(s)
  local cache, rev = store.read(s.group, 'agenda')
  local saved, version = store.read(s.group, 'people')
  local state = {
    agenda = {},
    saved = saved or {},
    version = version,
    rev = rev,
    source = cache and cache.source,
    as_of = cache and cache.as_of,
    until_date = cache and cache.until_date,
  }
  if not cache or not saved then
    state.error = not cache and rev or version
  end
  if cache and type(cache.events) == 'table' then
    state.agenda = calendar.normalize(cache.events, s.config.calendar)
  end
  profile_rows(state)
  s.meetings = state
  return state
end

function M.events(s)
  local m, items = s.meetings, {}
  for _, ev in ipairs(m.agenda) do
    if ev.finish > os.time() then
      local card = {
        kind = 'event',
        id = 'event-' .. id(ev.id),
        title = ev.title,
        event = ev,
        guests = {},
        contacts = {},
        links = {},
      }
      if ev.url then
        card.links[1] = { title = 'Meeting or calendar link', url = ev.url }
      end
      for _, a in ipairs(ev.attendees) do
        local key = guest_id(a, ev)
        local p = not a.ambiguous and m.saved[key] or nil
        local guest = {
          id = not a.ambiguous and key or nil,
          ambiguous = a.ambiguous,
          ordinal = a.ordinal,
          name = a.name or (p and p.name),
          email = a.email,
          organization = a.organization or (p and p.organization),
          profile = p,
        }
        table.insert(card.guests, guest)
        if p then
          for _, link in ipairs(p.links or {}) do
            table.insert(card.links, { title = p.name .. ' · ' .. link.title, url = link.url })
          end
        end
      end
      for _, person in ipairs(m.people) do
        if person.profile.meeting == card.id then
          table.insert(card.contacts, person)
          for _, link in ipairs(person.links) do
            table.insert(card.links, { title = person.title .. ' · ' .. link.title, url = link.url })
          end
        end
      end
      items[#items + 1] = card
    end
  end
  return items
end

local function active(s, m)
  return s.meetings == m and s:active() and not s.resolving
end

function M.refresh(s)
  local m = s.meetings
  if not m or m.loading then
    return
  end
  m.loading = true
  calendar.fetch(s.config.calendar, function(err, events, source)
    m.loading = false
    if not active(s, m) then
      return
    end
    if err then
      m.sync_error = err
    else
      local now = os.time()
      local rev, problem =
        store.write(s.group, 'agenda', { events = events, source = source, as_of = now }, m.rev)
      m.sync_error = problem
      if rev then
        m.rev, m.agenda, m.as_of, m.source, m.until_date = rev, events, now, source, nil
      end
    end
    s:render()
  end)
end

function M.connect(s)
  if not s.meetings then
    return s:message('Open Meetings before connecting a calendar.', true)
  end
  local m = s.meetings
  calendar.connect(function(err, provider)
    if not active(s, m) then
      return
    end
    if err then
      return s:message(err, true)
    end
    if provider then
      s.config.calendar = vim.tbl_extend('force', s.config.calendar or {}, { provider = provider })
      M.stop(m)
      M.load(s)
      M.refresh(s)
      s:render()
    end
  end)
end

local function destination(match)
  if match.linkedin then
    return 'LinkedIn'
  end
  if match.github then
    return 'GitHub'
  end
  if match.x then
    return 'X'
  end
  if match.website then
    return 'Personal site'
  end
  return 'Source'
end

function M.stop(m)
  if m and m.cancel then
    m.cancel()
  end
  if m then
    m.cancel, m.search, m.results, m.waiting, m.warning, m.target, m.prep = nil, nil, nil, nil, nil, nil, nil
  end
end

local function search(s, m, spec, key, prep)
  M.stop(m)
  m.prep = prep
  m.search, m.results, m.waiting, m.target = spec, {}, true, key
  s:change_tab('People')
  m.cancel = exa.search(spec, function(err, matches, warning)
    if s.meetings ~= m or m.search ~= spec then
      return
    end
    m.waiting, m.cancel, m.warning = false, nil, err or warning
    for _, match in ipairs(matches or {}) do
      local url = match.sources[1]
      local link = {
        title = destination(match),
        url = url,
        bio = match.bio,
        role = match.role,
        organization = match.organization,
      }
      m.results[#m.results + 1] = {
        kind = 'match',
        id = 'match-' .. id(key .. url),
        title = match.name,
        person = key,
        links = { link },
        link = link,
        summary = match.bio,
      }
    end
    if active(s, m) and s.tab == 'People' then
      s:render()
    end
  end)
end

-- Never pass an entire event or email to a search provider. The confirmation
-- displays the exact two public search terms even if they came from an invite.
function M.lookup(s, manual)
  local m, card, tab = s.meetings, s.card, s.tab
  if not m or m.waiting then
    return
  end
  local function valid()
    return active(s, m) and tab == s.tab and (card and card.id) == (s.card and s.card.id)
  end
  local function enter(person)
    if not valid() or not person then
      return
    end
    local prep = person.prep
    if card and card.kind == 'event' and not person.id then
      prep = card.id
    end
    local default = person.name or ''
    if default:find('[%c@:/]') then
      default = ''
    end
    vim.ui.input({ prompt = 'Public name', default = default }, function(name)
      if not valid() or not name or vim.trim(name) == '' then
        return
      end
      name = vim.trim(name)
      vim.ui.input({ prompt = 'Organization (optional)', default = person.organization or '' }, function(org)
        if not valid() or org == nil then
          return
        end
        org = vim.trim(org)
        local spec = { name = name, organization = org }
        if name:find('[%c@:/]') or org:find('[%c@:/]') or #name > 180 or #org > 180 then
          return s:message('Use a public name and organization without contact details.', true)
        end
        if manual then
          return vim.ui.input({ prompt = 'Exact public HTTPS profile or personal site' }, function(raw)
            if not raw or not valid() then
              return
            end
            local link, reason = exa.manual(vim.trim(raw))
            if not link then
              return s:message(reason, true)
            end
            M.stop(m)
            m.search = spec
            m.prep = prep
            m.target = person.id or id('manual/' .. vim.uv.hrtime() .. name)
            m.results = {
              {
                kind = 'match',
                id = 'match-' .. id(name .. link.url),
                person = m.target,
                title = name,
                link = link,
                links = { link },
              },
            }
            s:change_tab('People')
            s:message('Check this link and press s to save it.')
          end)
        end
        local title = exa.provider()
          .. (exa.provider() == 'Exa API' and ' (up to 4 paid calls)' or '')
          .. ' · '
          .. name
          .. (org ~= '' and ' at ' .. org or '')
        vim.ui.select({ 'Cancel', 'Search public profiles' }, { prompt = text.clean(title) }, function(_, i)
          if not valid() or i ~= 2 then
            return
          end
          local key = person.id or id('manual/' .. vim.uv.hrtime() .. name)
          search(s, m, spec, key, prep)
        end)
      end)
    end)
  end
  local choices = {}
  if card and card.kind == 'event' then
    for _, guest in ipairs(card.guests) do
      choices[#choices + 1] = guest
    end
    for _, contact in ipairs(card.contacts) do
      choices[#choices + 1] =
        { id = contact.person, name = contact.title, organization = contact.profile.organization }
    end
  elseif card and card.kind == 'person' then
    choices[1] = { id = card.person, name = card.title, organization = card.profile.organization }
  elseif m.search then
    choices[1] = { id = m.target, name = m.search.name, organization = m.search.organization, prep = m.prep }
  end
  if #choices == 0 then
    return enter({})
  end
  choices[#choices + 1] = {}
  vim.ui.select(choices, {
    prompt = 'Research a person',
    format_item = function(p)
      if p.ambiguous then
        return text.clean((p.name or 'Guest') .. ' · guest ' .. p.ordinal .. ' · save separately')
      end
      if not p.id then
        return manual and 'Add another person' or 'Search someone else'
      end
      return text.clean((p.name or 'Attendee') .. (p.email and ' · ' .. p.email or ''))
    end,
  }, enter)
end

local function contains(p, url)
  for i, l in ipairs(p and p.links or {}) do
    if l.url == url then
      return i
    end
  end
end
M.contains = contains

-- The user reviews one source at a time. Never overwrite a saved profile when
-- the network returns another namesake.
function M.review(s)
  local m, card = s.meetings, s.card
  if not card or (card.kind ~= 'match' and card.kind ~= 'person') then
    return
  end
  local function choose(link)
    if not link or not active(s, m) or s.card ~= card then
      return
    end
    local profile = m.saved[card.person]
    local index = contains(profile, link.url)
    local label = index and 'Remove this source' or 'Confirm identity and save link'
    local who = (profile and profile.name or m.search.name)
    local choices = { 'Cancel', label }
    if m.prep and not profile then
      choices = { 'Cancel', 'Save for this meeting locally', 'Save only to People' }
    end
    vim.ui.select(choices, { prompt = text.clean(who .. ' · ' .. link.url) }, function(_, n)
      if (n ~= 2 and not (n == 3 and choices[3])) or not active(s, m) or s.card ~= card then
        return
      end
      local saved = vim.deepcopy(m.saved)
      local p = saved[card.person] or { name = who, organization = m.search.organization, links = {} }
      if not profile and n == 2 then
        p.meeting = m.prep
      end
      if index then
        table.remove(p.links, index)
      else
        table.insert(p.links, vim.tbl_extend('force', link, { reviewed = os.time() }))
      end
      saved[card.person] = #p.links > 0 and p or nil
      local version, problem = store.write(s.group, 'people', saved, m.version)
      if not version then
        return s:message(problem, true)
      end
      m.version, m.saved = version, saved
      profile_rows(m)
      s:message(index and 'Removed this source.' or 'Source saved. Press Esc to see saved people.')
    end)
  end
  if #card.links == 1 then
    return choose(card.links[1])
  end
  vim.ui.select(card.links, {
    prompt = 'Remove a saved source',
    format_item = function(link)
      return link.title .. ' · ' .. link.url
    end,
  }, choose)
end
return M
