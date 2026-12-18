-- One explicit lookup. Do not read the calendar, pull in meeting notes, or
-- infer links between two people from a name or a shared username.
local M = {}
local keyed = 'https://api.exa.ai/search'
local keyless = 'https://mcp.exa.ai/mcp'
local queries = {
  { kind = 'people', goal = 'LinkedIn or Exa professional profile', category = 'people' },
  { kind = 'github', goal = 'GitHub user profile', domains = { 'github.com' } },
  { kind = 'site', goal = 'portfolio personal website', category = 'personal site' },
  { kind = 'x', goal = 'X (Twitter) user profile', domains = { 'x.com', 'twitter.com' } },
}

function M.configured()
  return vim.fn.executable('curl') == 1
end

function M.provider()
  return (vim.env.EXA_API_KEY or '') ~= '' and 'Exa API' or 'Exa MCP'
end

-- Only short, single-line public names are eligible. A missing display name
-- must never silently substitute an invitation address.
local function term(v)
  if type(v) ~= 'string' or #v > 180 or v:find('[%c@:/\\<>%[%]{}]') or #v:gsub('%D', '') >= 7 then
    return nil
  end
  return vim.trim(v):gsub('%s+', ' ')
end

local function text(value, limit)
  if type(value) ~= 'string' then
    return ''
  end
  -- Bound work before running patterns over untrusted highlights.
  local s =
    vim.fn.strcharpart(value, 0, limit * 4):gsub('%c', ' '):gsub('https?://%S+', ''):gsub('%S+@%S+', '')
  s = s:gsub('%+?%d[%d%-%(%) ]+%d', function(number)
    return #number:gsub('%D', '') >= 7 and '' or number
  end)
  return vim.fn.strcharpart(vim.trim(s:gsub('%s+', ' ')), 0, limit)
end

local function words(s)
  return ' ' .. vim.trim(vim.fn.tolower(s):gsub('[%s%p]+', ' ')) .. ' '
end

local titles = { linkedin = 'LinkedIn', github = 'GitHub', x = 'X', website = 'Personal site' }
local reserved = vim.split(
  'about account explore features home i intent join login messages notifications orgs privacy search settings signup sponsors status topics trending users',
  ' '
)
local personal =
  vim.split('/ /about /about-me /about.html /bio /cv /home /index.html /portfolio /resume', ' ')
local social = vim.split('linkedin.com github.com x.com twitter.com', ' ')
local third_party = vim.split(
  'exa.ai sessionize.com youtube.com facebook.com instagram.com reddit.com medium.com t.co bit.ly',
  ' '
)
local private =
  vim.split('local internal localhost localdomain lan home test invalid sslip.io nip.io localtest.me', ' ')

-- Keep URL validation identical for manually supplied and indexed profiles.
-- Only the public canonical page survives; no URL is fetched during review.
local function destination(raw)
  if type(raw) ~= 'string' or #raw > 1500 or not require('compos.tasks').public_link(raw) then
    return
  end
  local host, path = raw:match('^https://([%w%.%-]+)([^?#]*)')
  if not host or (path ~= '' and path:sub(1, 1) ~= '/') then
    return
  end
  host = host:lower()
  if #host > 253 or not host:find('%.%a%a+$') then
    return
  end
  for label in vim.gsplit(host, '.', { plain = true }) do
    if label == '' or #label > 63 or label:find('^%-') or label:find('%-$') then
      return
    end
  end
  for _, suffix in ipairs(private) do
    if vim.endswith(host, '.' .. suffix) or host == suffix then
      return
    end
  end
  path = path:gsub('/$', '')
  if path:find('[%s%c@\\]') or path:find('..', 1, true) then
    return
  end
  local url = 'https://' .. host .. path
  host = host:gsub('^www%.', '')
  local handle = path:match('^/([%w_%-]+)$')
  if host == 'linkedin.com' or host:match('^%a%a%.linkedin%.com$') then
    local slug = path:match('^/in/([^/]+)$')
    local decoded = slug and vim.uri_decode(slug)
    if
      decoded
      and #slug <= 160
      and decoded:match('^[%w_.%-\128-\255]+$')
      and decoded:find('[%w\128-\255]')
      and not decoded:find('..', 1, true)
    then
      return url, 'linkedin'
    end
    return
  end
  if host == 'github.com' or host == 'x.com' or host == 'twitter.com' then
    if not handle or vim.tbl_contains(reserved, handle:lower()) then
      return
    end
    if host == 'github.com' then
      if
        #handle <= 39
        and not handle:find('_')
        and not handle:find('^%-')
        and not handle:find('%-$')
        and not handle:find('%-%-')
      then
        return url, 'github'
      end
    elseif #handle <= 15 and not handle:find('%-') then
      return url, 'x'
    end
    return
  end
  for _, domain in ipairs(social) do
    if vim.endswith(host, '.' .. domain) or ('.' .. host):find('.' .. domain .. '.', 1, true) then
      return
    end
  end
  for _, domain in ipairs(third_party) do
    if host == domain or vim.endswith(host, '.' .. domain) then
      if host == 'exa.ai' and not path:match('^/library/person/') then
        return
      end
      return url
    end
  end
  -- A speaker page or article can be useful evidence, but is not someone's
  -- personal site. Only a home or bio path may be offered as such.
  if vim.tbl_contains(personal, path == '' and '/' or path:lower()) or path:match('^/~[%w_%-]+$') then
    return url, nil, host
  end
  return url
end

function M.manual(raw)
  if type(raw) == 'string' and #raw <= 1500 then
    local clean = vim.trim(raw)
    local tail = clean:match('[?#].*$') or ''
    for part in tail:gmatch('[^?#&;]+') do
      local field = part:match('^([%w_%-]+)=')
      if
        not field or not (field:match('^utm_') or vim.tbl_contains({ 'ref', 'trk', 's', 't', 'tab' }, field))
      then
        return nil, 'Paste a plain profile URL without the query or fragment.'
      end
    end
    local url, channel, home = destination(clean)
    if home then
      channel = 'website'
    end
    if channel then
      return { title = titles[channel], url = url }
    end
  end
  return nil, 'Enter a public HTTPS profile, personal homepage or About URL without credentials or secrets.'
end

local function attributed(host, requested, title, summary)
  -- Require some evidence of authorship beyond the search category. A
  -- conference bio mentioning the name in third person stays neutral.
  local normalized = words(requested)
  local slug = normalized:gsub(' ', '')
  if #slug >= 4 then
    for label in vim.gsplit(host, '.', { plain = true }) do
      if label:gsub('%-', '') == slug then
        return true
      end
    end
  end
  local intro = words(title .. ' ' .. summary)
  for _, phrase in ipairs({ ' i am', ' i m', ' my name is' }) do
    if intro:find(phrase .. normalized, 1, true) then
      return true
    end
  end
  return false
end

local function candidate(item, kind, requested)
  local url, channel, home = destination(item.url)
  if not url or ((kind == 'github' or kind == 'x') and not channel) then
    return
  end
  local entity
  for _, obj in ipairs(item.entities or {}) do
    if obj.type == 'person' and type(obj.properties) == 'table' then
      if entity then
        return
      end -- an aggregate listing, not one person's record
      entity = obj.properties
    end
  end
  local name = text(entity and entity.name, 120)
  local title = text(item.title, 160)
  local summary = text(type(item.highlights) == 'table' and item.highlights[1], 320)
  local evidence = name ~= '' and name or title .. ' ' .. summary
  if not words(evidence):find(words(requested), 1, true) then
    return
  end
  local result = { name = name ~= '' and name or requested, sources = { url } }
  if channel then
    result[channel] = url
  elseif kind == 'site' and home and attributed(home, requested, title, summary) then
    result.website = url
  end
  for _, job in ipairs(entity and entity.workHistory or {}) do
    if type(job.dates) == 'table' and (job.dates.to == vim.NIL or job.dates.to == 'Present') then
      local role = text(job.title, 100)
      local org = text(type(job.company) == 'table' and job.company.name, 100)
      if role ~= '' then
        result.role = role
      end
      if org ~= '' then
        result.organization = org
      end
      break
    end
  end
  result.bio = title ~= '' and title or summary
  if summary ~= '' and title ~= '' and not summary:find(title, 1, true) then
    result.bio = text(title .. ' · ' .. summary, 360)
  elseif summary ~= '' then
    result.bio = summary
  end
  return result
end

local function request(q, who, api)
  if api then
    return {
      query = who .. ' ' .. q.goal,
      category = q.category,
      includeDomains = q.domains,
      numResults = 5,
      contents = { highlights = true },
    }
  end
  local prompt = q.category and ('category:' .. q.category .. ' ' .. who) or who
  if q.kind ~= 'people' then
    prompt = prompt .. ' ' .. q.goal
  end
  if q.domains then
    prompt = prompt .. ' site:' .. table.concat(q.domains, ' OR site:')
  end
  return {
    jsonrpc = '2.0',
    id = 1,
    method = 'tools/call',
    params = {
      name = 'web_search_exa',
      arguments = {
        query = prompt,
        objective = 'Find public '
          .. q.goal
          .. ' pages for the exact name. Prefer professional background and current roles. Exclude contact details, aggregators, posts and repositories.',
        numResults = 5,
      },
    },
  }
end

-- Hosted MCP currently returns SSE containing a text block of Title + URL
-- records. A JSON response is valid too. Treat all page text as untrusted.
local function decode(body, api)
  if api then
    return assert(vim.json.decode(body).results)
  end
  local json = body:match('data: *({[^\r\n]+})') or body
  local msg = vim.json.decode(json).result
  assert(msg and not msg.isError and type(msg.content) == 'table')
  local results = {}
  for _, part in ipairs(msg.content) do
    if part.type == 'text' then
      local data = '\n' .. part.text:gsub('\r\n', '\n')
      for record in vim.gsplit(data, '\nTitle: ', { plain = true }) do
        local title, url, content = record:match('^(.-)\nURL: ([^\n]+)\n?(.*)$')
        if url then
          results[#results + 1] =
            { title = title, url = url, highlights = { content:match('Highlights:\n(.*)') or '' } }
        end
      end
    end
  end
  return results
end

-- curl config via stdin keeps both the credential and attendee out of argv.
local function quote(value)
  return '"' .. value:gsub('\\', '\\\\'):gsub('"', '\\"') .. '"'
end

local function response(r, api, kind, name)
  if r.code ~= 0 then
    return nil, r.code == 28 and 'Exa timed out.' or 'Could not reach Exa.'
  end
  local body, status = r.stdout:match('^(.*)\n(%d%d%d)%s*$')
  if
    status == '429'
    or (not api and body and body:find('"isError"%s*:%s*true') and body:lower():find('rate limit'))
  then
    return nil, 'Exa rate limit reached.', true
  end
  if status == '401' or status == '403' then
    return nil, 'Exa denied this search.', true
  end
  if status == '402' then
    return nil, 'Exa requires credits for this search.', true
  end
  if status ~= '200' then
    return nil, 'Exa search failed.'
  end
  local out = {}
  local rows = decode(body, api)
  assert(vim.islist(rows))
  for _, row in ipairs(rows) do
    local ok, match = pcall(candidate, row, kind, name)
    if ok and match then
      out[#out + 1] = match
    end
    if #out == 5 then
      break
    end
  end
  return out
end

function M.search(spec, callback)
  spec = type(spec) == 'table' and spec or {}
  local name = term(spec.name)
  local org = term(spec.organization or '')
  local key = vim.env.EXA_API_KEY or ''
  local api = key ~= ''
  local canceled, jobs, pending, results = false, {}, #queries, {}
  local function cancel()
    canceled = true
    for _, job in pairs(jobs) do
      pcall(job.kill, job, 15)
    end
  end
  local problem
  if not name or name == '' or words(name) == '  ' or not org then
    problem = 'Enter only a public name and optional organization.'
  elseif api and (key:find('[%c%s"\\]') or #key > 512) then
    problem = 'Check EXA_API_KEY.'
  elseif not M.configured() then
    problem = 'Install curl to use Exa search.'
  end
  if problem then
    vim.schedule(function()
      if not canceled then
        callback(problem)
      end
    end)
    return cancel
  end
  local who = name .. (org ~= '' and ' at ' .. org or '')
  local args = {
    'curl',
    '-q',
    '--silent',
    '--proto',
    '=https',
    '--connect-timeout',
    '5',
    '--max-time',
    '15',
    '--max-filesize',
    '1048576',
    '--header',
    'Content-Type: application/json',
    '--header',
    'Accept: application/json, text/event-stream',
    '--config',
    '-',
    '--write-out',
    '\n%{http_code}',
    api and keyed or keyless,
  }
  local header = api and 'header = ' .. quote('x-api-key: ' .. key) .. '\n' or ''
  local warning, blocked, started = nil, false, 0
  local function start(i, q)
    if canceled or blocked then
      return
    end
    started = started + 1
    local input = header .. 'data-binary = ' .. quote(vim.json.encode(request(q, who, api))) .. '\n'
    local finish = vim.schedule_wrap(function(r)
      if canceled then
        return
      end
      jobs[i] = nil
      local ok, matches, err, halt = pcall(response, r, api, q.kind, name)
      if not ok then
        matches, err = nil, 'Unexpected Exa reply.'
      end
      warning = warning or err
      results[i] = matches or {}
      pending = pending - 1
      -- Don't start additional work after an explicit provider refusal.
      if halt and not blocked then
        blocked = true
        pending = pending - (#queries - started)
      end
      if pending ~= 0 then
        return
      end
      local seen, all = {}, {}
      for _, group in ipairs(results) do
        for _, match in ipairs(group) do
          local url = match.sources[1]
          if not seen[url] then
            seen[url] = match
            all[#all + 1] = match
          elseif match.website then
            -- A generic People result can also be the exact same site URL.
            seen[url].website = url
          end
        end
      end
      if #all == 0 and warning then
        return callback(warning)
      end
      callback(nil, all, warning)
    end)
    local ok, job =
      pcall(vim.system, args, { stdin = input, clear_env = true, env = {}, text = true }, finish)
    if ok then
      jobs[i] = job
    else
      finish({ code = 1 })
    end
  end
  -- Space requests to avoid bursts. Each delayed dispatch checks
  -- cancellation and provider health again before sending anything.
  start(1, queries[1])
  for i = 2, #queries do
    vim.defer_fn(function()
      start(i, queries[i])
    end, (i - 1) * 1000)
  end
  return cancel
end

return M
