-- Read a bounded, user-requested window. Credentials stay in Compos or EventKit.
local rpc = require('compos.rpc')
local M = {}
local here = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')
local helper = vim.fs.joinpath(here, 'support/calendar.swift')

local function clean(value)
  if type(value) == 'string' then
    local s = vim.trim(value:gsub('[%c]', ' '))
    if s ~= '' then
      return s
    end
  end
end

local function https(value)
  local url = clean(value)
  local host = url and url:match('^https://([^/?#]+)')
  if host and host:match('^[%w.%-]+$') and not url:find('[%s\\]') then
    return url
  end
end

local function join_url(row)
  local conference = type(row.conferenceData) == 'table' and row.conferenceData or {}
  for _, p in ipairs(type(conference.entryPoints) == 'table' and conference.entryPoints or {}) do
    if type(p) == 'table' and p.entryPointType == 'video' and https(p.uri) then
      return https(p.uri)
    end
  end
  return https(row.hangoutLink)
    or https(row.hangout_link)
    or https(row.location)
    or https(row.url)
    or https(row.htmlLink)
    or https(row.display_url)
end

-- Calendar supplies local wall times. Google returns RFC3339 offsets or
-- date-only, exclusive all-day boundaries. EventKit supplies Unix seconds.
local function timestamp(value)
  if type(value) == 'table' then
    value = value.dateTime or value.date
  end
  if type(value) == 'number' and value >= 0 and value <= 253402300799 then
    return math.floor(value)
  end
  if type(value) ~= 'string' then
    return
  end
  local y, m, d, rest = value:match('^(%d%d%d%d)%-(%d%d)%-(%d%d)(.*)$')
  if not y then
    return
  end
  local day = { year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 }
  local noon = os.time(day)
  if not noon or os.date('%Y-%m-%d', noon) ~= value:sub(1, 10) then
    return
  end
  if rest == '' then
    day.hour, day.isdst = 0, nil
    return os.time(day)
  end
  local h, mins, tail = rest:match('^[T ](%d%d):(%d%d)(.*)$')
  if not h or tonumber(h) > 23 or tonumber(mins) > 59 then
    return
  end
  local sec = tail:match('^:(%d%d)')
  if sec then
    tail = tail:sub(4):gsub('^%.%d+', '')
  end
  sec = tonumber(sec) or 0
  if sec > 59 then
    return
  end
  if tail == '' then
    day.hour, day.min, day.sec, day.isdst = tonumber(h), tonumber(mins), sec, nil
    return os.time(day)
  end
  local function offset(zone)
    if zone == 'Z' then
      return 0
    end
    local sign, hr, min = zone:match('^([+-])(%d%d):?(%d%d)$')
    if sign and tonumber(hr) < 24 and tonumber(min) < 60 then
      return (tonumber(hr) * 60 + tonumber(min)) * (sign == '-' and -60 or 60)
    end
  end
  -- Anchor to local noon so a clock change cannot move a UTC occurrence.
  local here, there = offset(os.date('%z', noon)), offset(tail)
  if here and there then
    return noon + here - there + (tonumber(h) - 12) * 3600 + tonumber(mins) * 60 + sec
  end
end

local function mailbox(value)
  local email = clean(value)
  if email and email:match('^[^%s<>@:/]+@[^%s<>@:/]+$') then
    return email:lower()
  end
end

local function guests(row, self)
  local addresses, names, excluded, result = {}, {}, {}, {}
  local function add(value, organizer)
    -- Compos may only supply an email string. Never derive a person's
    -- display name from it or use an unverified display name as an address.
    local a = type(value) == 'string' and { email = value } or value
    if type(a) ~= 'table' then
      return
    end
    local email = mailbox(a.email)
    local declined = a.declined == true or a.responseStatus == 'declined' or a.response_status == 'declined'
    if a.self == true or a.is_self == true or (email and self[email]) then
      if email then
        excluded[email] = true
      end
      return declined
    end
    if declined or a.resource == true or (email and excluded[email]) then
      if email then
        excluded[email] = true
      end
      return
    end
    local name = clean(a.name) or clean(a.displayName) or clean(a.display_name)
    if name and (name:find('@', 1, true) or name:find('://', 1, true)) then
      name = nil
    end
    if not name and not email then
      return
    end

    -- The organizer is often also a guest. Only a matching mailbox can
    -- identify that duplicate, and conflicting names stay unresolved.
    local previous = email and addresses[email]
    if organizer and previous and (not name or not previous.name or previous.name == name) then
      return
    end
    local guest = { name = name, email = email, organization = clean(a.organization) }
    if a.ambiguous == true then
      guest.ambiguous = true
    end
    if email then
      if previous then
        previous.ambiguous, guest.ambiguous = true, true
      end
      addresses[email] = guest
    end
    if name then
      local key = vim.fn.tolower(name)
      local same = names[key]
      if same then
        if not same.email then
          same.ambiguous = true
        end
        if not email then
          guest.ambiguous = true
        end
      end
      names[key] = guest
    end
    result[#result + 1] = guest
  end
  if type(row.attendees) == 'table' then
    for _, who in ipairs(row.attendees) do
      if add(who) then
        return nil
      end
    end
  end
  add(row.organizer, true)
  -- Ordinals identify a choice on this invitation only. They are never
  -- evidence that a later guest with the same label is the same person.
  for i, guest in ipairs(result) do
    if guest.ambiguous then
      guest.ordinal = i
    end
  end
  return result
end

local function window(opts)
  local now = math.floor(tonumber(opts.now) or os.time())
  return now, now + math.max(1, math.min(90, math.floor(tonumber(opts.days) or 14))) * 86400
end

function M.normalize(rows, opts)
  opts = opts or {}
  local now, stop = window(opts)
  local self, events, seen = {}, {}, {}
  if type(rows) ~= 'table' then
    return events
  end
  local list = rows.items or rows.events or rows
  if type(list) ~= 'table' then
    return events
  end
  if type(opts.self_emails) == 'table' then
    for _, value in ipairs(opts.self_emails) do
      local email = mailbox(value)
      if email then
        self[email] = true
      end
    end
  end
  for _, r in ipairs(list) do
    if
      type(r) == 'table'
      and r.status ~= 'cancelled'
      and r.status ~= 'canceled'
      and r.my_response_status ~= 'declined'
    then
      local start, finish =
        timestamp(clean(r.start_date) or r.start or r.starts_at),
        timestamp(clean(r.end_date) or r.finish or r['end'] or r.ends_at)
      if start and finish and start < stop and finish > now and finish > start then
        local attendees = guests(r, self)
        local title = clean(r.title) or clean(r.summary) or '(Untitled)'
        local uid = clean(r.iCalUID) or clean(r.i_cal_uid) or clean(r.uid)
        local id = uid and (uid .. '/' .. start)
          or clean(r.id)
          or clean(r.event_id)
          or vim.fn.sha256(title .. '/' .. start)
        if attendees and not seen[id] then
          seen[id] = true
          local all_day = r.all_day == true
            or clean(r.start_date) ~= nil
            or (type(r.start) == 'table' and clean(r.start.date) ~= nil)
          local count = type(r.attendees) == 'number' and r.attendees or r.attendee_count
          if type(count) ~= 'number' or count < #attendees or count > 1000000 or count % 1 ~= 0 then
            count = #attendees
          end
          events[#events + 1] = {
            id = id,
            title = title,
            start = start,
            finish = finish,
            all_day = all_day,
            location = clean(r.location),
            attendees = attendees,
            attendee_count = count,
            url = join_url(r),
          }
        end
      end
    end
  end
  table.sort(events, function(a, b)
    if a.start == b.start then
      return a.id < b.id
    end
    return a.start < b.start
  end)
  return events
end

local function apple(args, cb)
  if
    vim.fn.has('mac') ~= 1
    or vim.fn.executable('/usr/bin/swift') ~= 1
    or not (
      vim.uv.fs_stat('/Library/Developer/CommandLineTools/usr/bin/swift')
      or vim.uv.fs_stat(
        '/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift'
      )
    )
  then
    return cb('Apple Calendar needs macOS and the Swift command line tools.')
  end
  local cmd = vim.list_extend({ '/usr/bin/swift', helper }, args)
  local ok = pcall(
    vim.system,
    cmd,
    { text = true, timeout = args[1] == 'connect' and 120000 or 30000 },
    vim.schedule_wrap(function(out)
      local decoded, data = pcall(vim.json.decode, out.stdout or '', { luanil = { object = true } })
      if out.code ~= 0 or not decoded or type(data) ~= 'table' then
        return cb(
          'Cannot read Apple Calendar. Check the terminal’s Calendar access and Swift installation.'
        )
      end
      cb(nil, data)
    end)
  )
  if not ok then
    cb('Cannot start the Apple Calendar helper.')
  end
end

-- This is the only permission path. Never call it on startup or refresh.
function M.connect(cb)
  apple({ 'status' }, function(err, status)
    if err then
      return cb(err)
    end
    if status.granted then
      return cb(nil, 'eventkit')
    end
    vim.ui.select({ 'Cancel', 'Request Calendar access' }, {
      prompt = 'macOS grants full calendar access to this terminal. Compos only reads events.',
    }, function(_, choice)
      if choice ~= 2 then
        return cb(nil, nil)
      end
      apple({ 'connect' }, function(problem, result)
        if problem then
          return cb(problem)
        end
        if result.granted then
          return cb(nil, 'eventkit')
        end
        cb(
          'Enable Calendar access for this terminal in System Settings → Privacy & Security → Calendars.'
        )
      end)
    end)
  end)
end

-- OAuth runs in Compos. Neovim receives a short-lived consent URL only.
-- Never reuse OAuth client keys from another program or launch on startup.
local start_google = [[
(cond
  ((not (and (boundp 'google-oauth-start!) (boundp 'google--client)
             (boundp 'google-oauth-status))) (list 'reason "package"))
  ((equal? (plist-get (google-oauth-status) 'state) "waiting") (list 'reason "pending"))
  (else
    (let ((src (google--client)))
      (if (and (string? src) (not (file-exists? (expand-path src))))
          (list 'reason "client")
          (let ((r (google-oauth-start! src '("https://www.googleapis.com/auth/calendar.readonly"%s))))
            (if (plist-get r 'ok) (list 'url (plist-get r 'url)) (list 'reason "client")))))))]]

function M.google_connect(cb)
  local options = {
    'Cancel',
    'Read calendars only',
    'Read calendars and create, edit or delete events on calendars you own',
  }
  vim.ui.select(options, {
    prompt = 'Choose Google Calendar access for Compos (includes your account email)',
  }, function(choice, i)
    if (i ~= 2 and i ~= 3) or choice ~= options[i] then
      return cb(nil, nil)
    end
    local extra = i == 3 and ' "https://www.googleapis.com/auth/calendar.events.owned"' or ''
    rpc.request(start_google:format(extra), function(err, result)
      if err or type(result) ~= 'table' then
        return cb('Unable to start Google consent in Compos.')
      end
      if result.reason == 'client' then
        return cb(
          'Place your Google Desktop OAuth client at ~/.compos/google-client.json, then run :ComposGoogleConnect again.'
        )
      end
      if result.reason == 'pending' then
        return cb('A Google consent page is already pending.')
      end
      if result.reason == 'package' then
        return cb('Install compos-google on the daemon first.')
      end
      if
        type(result.url) ~= 'string'
        or not result.url:match('^https://accounts%.google%.com/o/oauth2/v2/auth%?')
      then
        return cb('Compos did not provide a Google consent page.')
      end
      local ok, job, problem = pcall(vim.ui.open, result.url)
      if not ok or not job or problem then
        return cb('Could not open the Google consent page in this browser.')
      end
      cb(nil, true)
    end)
  end)
end

-- Use the configured native sources when present. Otherwise a connected
-- Google account can supply guest display names and conference entry points.
local function request(provider, account, now, stop, token)
  return string.format(
    [[(let* ((provider %s) (account %s)
    (native (and (not (equal? provider "google")) (not account)
                 (boundp 'calendar-events) (boundp 'calendar-sources) (pair? (calendar-sources))
                 (or (equal? provider "compos")
                     (not (every (lambda (src) (plist-get (cdr src) 'meetings-primary))
                                 (calendar-sources)))))))
    (cond
      (native
        (list 'provider "compos" 'events
          (map (lambda (e) (list 'event_id (plist-get e 'event_id) 'uid (plist-get e 'uid)
            'summary (plist-get e 'summary) 'status (plist-get e 'status)
            'location (plist-get e 'location) 'all_day (plist-get e 'all_day)
            'starts_at (plist-get e 'starts_at) 'ends_at (plist-get e 'ends_at)
            'organizer (plist-get e 'organizer) 'attendees (plist-get e 'attendees)
            'url (plist-get e 'url)))
            (calendar-events %s %s))))
      ((or (equal? provider "compos") (not (boundp 'google-http!)) (not (boundp 'google-accounts)))
        (list 'missing #t))
      (else
        (let ((choices (filter (lambda (a) (or (not account)
                     (equal? (plist-get a 'id) account) (equal? (plist-get a 'email) account)))
                     (google-accounts))))
          (cond
            ((null? choices) (list 'missing #t))
            ((pair? (cdr choices))
             (list 'multiple #t 'targets (map (lambda (a) (list 'id (plist-get a 'id)
                                                                'email (plist-get a 'email))) choices)))
            (else
              (let* ((id (plist-get (car choices) 'id))
                     (reply (google-http! id "GET"
                       "https://www.googleapis.com/calendar/v3/calendars/primary/events"
                       (append (list 'timeMin %s 'timeMax %s 'singleEvents "true" 'orderBy "startTime"
                         'maxResults "250" 'fields "nextPageToken,items(id,iCalUID,summary,status,location,start,end,attendees(displayName,email,self,resource,responseStatus),organizer(displayName,email,self),hangoutLink,htmlLink,conferenceData(entryPoints(entryPointType,uri)))") %s) #f))
                     (data (plist-get reply 'data)))
                (if (and (plist-get reply 'ok) data)
                    (list 'provider "google" 'events (or (plist-get data 'items) '())
                      'next (plist-get data 'nextPageToken) 'account id)
                    (list 'failed #t))))))))) ]],
    rpc.str(provider),
    account and rpc.str(account) or '#f',
    rpc.str(os.date('%Y-%m-%d', now)),
    rpc.str(os.date('%Y-%m-%d', stop)),
    rpc.str(os.date('!%Y-%m-%dT%H:%M:%SZ', now)),
    rpc.str(os.date('!%Y-%m-%dT%H:%M:%SZ', stop)),
    token and "(list 'pageToken " .. rpc.str(token) .. ')' or "'()"
  )
end

function M.fetch(opts, cb)
  opts = opts or {}
  local provider = opts.provider or 'auto'
  local now, stop = window(opts)
  local function done(rows, source)
    local ok, events = pcall(M.normalize, rows, opts)
    if not ok then
      return cb('Invalid events from ' .. source .. '.')
    end
    cb(nil, events, source)
  end
  local function eventkit()
    apple({ 'events', tostring(now), tostring(stop) }, function(err, result)
      if err then
        return cb(err)
      end
      if not result.granted then
        return cb('No Calendar access. Connect Apple Calendar or configure Compos Calendar.')
      end
      if result.empty then
        return cb('Apple Calendar has no calendars configured.')
      end
      done(result.events, 'eventkit')
    end)
  end
  if provider == 'eventkit' then
    return eventkit()
  end
  if not vim.tbl_contains({ 'auto', 'compos', 'google' }, provider) then
    return cb('Unknown calendar source.')
  end
  local rows = {}
  local function page(account, token, n)
    rpc.request(request(provider, account, now, stop, token), function(err, result)
      if err or type(result) ~= 'table' then
        return cb('Cannot reach Compos Calendar. Check the daemon and source.')
      end
      if result.missing then
        if provider == 'auto' and not account and vim.fn.has('mac') == 1 then
          return eventkit()
        end
        return cb('No matching calendar. Configure Compos Calendar or connect Google in Compos.')
      end
      if result.multiple then
        if account or not opts.all_google or type(result.targets) ~= 'table' or #result.targets < 2 then
          return cb('Select a Compos Google account in calendar settings.')
        end
        -- Only explicitly opted-in accounts contribute. Never replace a
        -- complete agenda with one account when another request failed.
        local emails = vim.deepcopy(opts.self_emails or {})
        for _, a in ipairs(result.targets) do
          if type(a) ~= 'table' or type(a.id) ~= 'string' or a.id == '' then
            return cb('Invalid calendar account.')
          end
          if mailbox(a.email) then
            table.insert(emails, a.email)
          end
        end
        local function next_account(i)
          local a = result.targets[i]
          if not a then
            return cb(
              nil,
              M.normalize(rows, vim.tbl_extend('force', opts, { self_emails = emails })),
              'google'
            )
          end
          local single = vim.tbl_extend(
            'force',
            opts,
            { provider = 'google', account = a.id, all_google = false, self_emails = emails }
          )
          M.fetch(single, function(problem, batch)
            if problem then
              return cb(problem)
            end
            vim.list_extend(rows, batch)
            next_account(i + 1)
          end)
        end
        return next_account(1)
      end
      if result.failed then
        return cb('Google Calendar request failed. Check Calendar read access in Compos.')
      end
      if
        type(result.events) ~= 'table'
        or not vim.islist(result.events)
        or (result.provider ~= 'compos' and result.provider ~= 'google')
      then
        return cb('Invalid calendar reply.')
      end
      -- Compos Calendar returns an empty list for both an unanswered
      -- source and an empty range. Do not erase a known agenda on that signal.
      if result.provider == 'compos' and #result.events == 0 then
        return cb('Compos returned no events. Check the calendar source. The saved agenda is unchanged.')
      end
      vim.list_extend(rows, result.events)
      if result.next and result.next ~= '' then
        if type(result.next) ~= 'string' or type(result.account) ~= 'string' then
          return cb('Invalid calendar continuation.')
        end
        if n >= 10 then
          return cb('Too many events. Choose a shorter date range.')
        end
        return page(result.account, result.next, n + 1)
      end
      done(rows, result.provider)
    end, { timeout_ms = 60000 })
  end
  page(opts.account, nil, 1)
end

return M
