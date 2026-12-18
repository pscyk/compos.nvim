-- Offline fixtures. Capture the subprocess boundary before any query.
local people = require('compos.people')
local old_system, old_key = vim.system, vim.env.EXA_API_KEY
local calls, responses, scheduled = {}, {}, {}
local old_defer = vim.defer_fn
vim.defer_fn = function(fn, delay)
  scheduled[#scheduled + 1] = { fn = fn, delay = delay }
end
local function dispatch()
  local pending = scheduled
  scheduled = {}
  for i, t in ipairs(pending) do
    assert(t.delay == i * 1000)
    t.fn()
  end
end
local function reset()
  calls, responses, scheduled = {}, {}, {}
end
vim.system = function(args, options, callback)
  local call = { argv = args, options = options, callback = callback }
  calls[#calls + 1] = call
  return {
    kill = function(_, signal)
      call.signal = signal
    end,
  }
end
local function done(err, rows, warning)
  responses[#responses + 1] = { err = err, rows = rows, warning = warning }
end
local function reply(i, body, status, code)
  calls[i].callback({ stdout = body .. '\n' .. tostring(status or 200), code = code or 0 })
end
local function expect_one()
  assert(
    vim.wait(1000, function()
      return #responses == 1
    end, 5),
    vim.inspect(responses)
  )
  return responses[1]
end
local function mcp(content, sse)
  local data =
    vim.json.encode({ jsonrpc = '2.0', id = 1, result = { content = { { type = 'text', text = content } } } })
  return sse and ('event: message\r\ndata: ' .. data .. '\r\n\r\n') or data
end
local function payload(call)
  local quoted = assert(call.options.stdin:match('data%-binary = (.-)\n$'))
  return vim.json.decode(vim.json.decode(quoted))
end
local who = {
  name = 'Ada Fictional',
  organization = 'Red Planet Ltd',
  email = 'not-shared@example.invalid',
  title = 'sensitive agenda',
  location = 'private place',
  private_notes = 'business confidential',
}
vim.env.EXA_API_KEY = nil
assert(people.configured() and people.provider() == 'Exa MCP')
people.search(who, done)
assert(#calls == 1 and #scheduled == 3)
dispatch()
assert(#calls == 4)
for i, call in ipairs(calls) do
  assert(call.argv[1] == 'curl' and call.argv[2] == '-q')
  assert(call.argv[#call.argv] == 'https://mcp.exa.ai/mcp')
  assert(not vim.inspect(call.argv):find(who.name))
  assert(call.options.clear_env and vim.tbl_isempty(call.options.env))
  for _, private in ipairs({ who.email, who.title, who.location, who.private_notes }) do
    assert(not call.options.stdin:find(private, 1, true))
  end
  local value = payload(call)
  assert(value.params.name == 'web_search_exa')
  local args = value.params.arguments
  assert(args.objective and args.query:find('Ada Fictional at Red Planet Ltd', 1, true))
  if i == 1 then
    assert(args.query:find('^category:people '))
  elseif i == 2 then
    assert(args.query:find('site:github.com', 1, true))
  elseif i == 3 then
    assert(args.query:find('^category:personal site '))
  elseif i == 4 then
    assert(args.query:find('site:x.com', 1, true))
  end
end
-- Complete out of order. Preserve independent records even if identical
-- names appear twice. Multi-line titles are common in real SSE results.
reply(
  3,
  mcp(
    [[
Title: Ada Fictional | Work
URL: https://adafictional.example.org/?tracking=remove
Highlights:
Research projects.
Title: Unrelated person
URL: https://other.example.org
Highlights:
Some other portfolio.
Title: Ada Fictional
URL: https://privateuser@example.org
Title: Ada Fictional
URL: https://127.0.0.1/location
Title: Ada Fictional
URL: https://demo.localhost/
Title: Ada Fictional
URL: https://example.net:8000/
Title: Ada Fictional
URL: javascript:alert(1)
]],
    false
  )
)
reply(
  1,
  mcp(
    [[
Title: Ada Fictional
   Senior Engineer at Red Planet Ltd | LinkedIn
URL: https://www.linkedin.com/in/ada-fictional/
Published: N/A
Author: N/A
Highlights:
Previously worked on compilers. Contact me at no@example.org or +1 000 000 0000.
Title: Ada Fictional • Finance
URL: https://www.linkedin.com/in/different
Highlights:
Different career.
Title: Ada Fictional
URL: https://www.linkedin.com/in/ada-fictional#duplicates
]],
    true
  )
)
reply(
  2,
  mcp(
    [[
Title: Ada Fictional
URL: https://github.com/fictional
Highlights:
Open source development.
Title: Ada Fictional
URL: https://x.com/fictional
Title: Ada Fictional
URL: https://x.com/fictional/status/123
Title: Ada Fictional
URL: https://github.com/fictional/repo
Title: Ada Fictional
URL: https://github.com/settings
Title: Ada Fictional
URL: https://github.com.bad.example.org/fictional
]],
    true
  )
)
reply(
  4,
  mcp(
    [[
Title: Ada Fictional
URL: https://x.com/fictional
]],
    true
  )
)
local result = expect_one()
assert(not result.err and not result.warning, vim.inspect(result))
local rows = result.rows
assert(#rows == 5, vim.inspect(rows))
assert(rows[1].linkedin == 'https://www.linkedin.com/in/ada-fictional' and not rows[1].github)
assert(rows[1].bio:find('compilers') and not rows[1].bio:find('@') and not rows[1].bio:find('000'))
assert(rows[2].linkedin == 'https://www.linkedin.com/in/different')
assert(rows[3].github == 'https://github.com/fictional' and not rows[3].x)
assert(rows[4].x == 'https://x.com/fictional')
assert(rows[5].website == 'https://adafictional.example.org')
for _, match in ipairs(rows) do
  assert(#match.sources == 1)
  assert(match.sources[1] == (match.linkedin or match.github or match.x or match.website))
  assert(match.organization == nil) -- the query alone cannot confirm an employer
end
reset()
local secret = 'fake-testing-key'
vim.env.EXA_API_KEY = secret
assert(people.provider() == 'Exa API')
people.search({ name = "Éva D'Arc", organization = 'The "Quotation" Company' }, done)
dispatch()
for _, call in ipairs(calls) do
  assert(call.argv[#call.argv] == 'https://api.exa.ai/search')
  assert(not vim.inspect(call.argv):find(secret, 1, true))
  assert(call.options.clear_env and vim.tbl_isempty(call.options.env))
  assert(call.options.stdin:find('x-api-key: ' .. secret, 1, true))
  assert(payload(call).query:find('The "Quotation" Company', 1, true))
end
assert(payload(calls[1]).category == 'people')
assert(vim.tbl_contains(payload(calls[2]).includeDomains, 'github.com'))
assert(vim.tbl_contains(payload(calls[4]).includeDomains, 'x.com'))
assert(payload(calls[3]).category == 'personal site')
local function person(name, role)
  return {
    type = 'person',
    properties = {
      name = name,
      workHistory = {
        { title = 'Previous', company = { name = 'Former' }, dates = { to = '2020-01' } },
        { title = role, company = { name = 'Cloud Labs' }, dates = { to = vim.NIL } },
      },
    },
  }
end
local eva = person("Éva D'Arc", 'Developer')
reply(
  1,
  vim.json.encode({
    results = {
      { url = 'https://exa.ai/library/person/fixture', title = "Éva D'Arc", entities = { eva } },
      {
        url = 'https://www.linkedin.com/in/other',
        title = "Éva D'Arc",
        entities = {
          person("Eve D'Arc", 'Owner'),
        },
      },
      { url = 'https://www.linkedin.com/in/unclear', title = "Éva D'Arc", entities = { eva, eva } },
      { url = 'https://linkedin.com/company/fixture', title = "Éva D'Arc" },
    },
  })
)
reply(2, 'deliberately untrusted ' .. secret, 429)
reply(3, vim.json.encode({ results = {} }))
reply(4, vim.json.encode({ results = {} }))
result = expect_one()
assert(not result.err and result.warning:find('rate limit'), vim.inspect(result))
assert(
  #result.rows == 1 and result.rows[1].organization == 'Cloud Labs' and result.rows[1].role == 'Developer'
)
assert(not result.rows[1].linkedin and result.rows[1].sources[1] == 'https://exa.ai/library/person/fixture')
assert(not vim.inspect(result):find(secret, 1, true))

for _, bad in ipairs({
  { name = '' },
  { name = 'who@example.org' },
  { name = 'Private\nInvite' },
  { name = 'Bad', organization = 'https://private.test' },
  { name = '7812345678' },
  { name = 'Ada +1 (123) 456 7890' },
}) do
  reset()
  people.search(bad, done)
  assert(expect_one().err and #calls == 0)
end
for _, status in ipairs({ 200, 401, 402, 403, 429, 500 }) do
  reset()
  people.search(who, done)
  dispatch()
  for i = 1, 4 do
    reply(i, 'private body ' .. secret, status)
  end
  local failure = expect_one()
  assert(failure.err and not failure.rows and not failure.err:find(secret, 1, true))
end
reset()
vim.env.EXA_API_KEY = nil
people.search(who, done)
dispatch()
for i = 1, 4 do
  reply(i, mcp('No results found', true))
end
result = expect_one()
assert(not result.err and #result.rows == 0)
reset()
local cancel = people.search(who, done)
cancel()
dispatch()
assert(#calls == 1)
for i, c in ipairs(calls) do
  assert(c.signal == 15)
  reply(i, '', 200, 28)
end
vim.wait(25, function()
  return false
end)
assert(#responses == 0)
reset()
-- A refusal stops requests that have not started.
people.search(who, done)
reply(1, '', 429)
assert(expect_one().err:find('rate limit'))
dispatch()
assert(#calls == 1)
reset()
-- A keyless MCP can report its quota as an ordinary HTTP 200 response.
people.search(who, done)
reply(
  1,
  vim.json.encode({
    result = { isError = true, content = { { type = 'text', text = 'Rate limit reached' } } },
  })
)
assert(expect_one().err:find('rate limit'))
dispatch()
assert(#calls == 1)
reset()
-- If the refusal arrives on the second request, retain any in-flight
-- evidence and finish just once. No third or fourth search is needed.
people.search(who, done)
table.remove(scheduled, 1).fn()
reply(2, '', 403)
vim.wait(15, function()
  return false
end)
assert(#responses == 0)
for _, t in ipairs(scheduled) do
  t.fn()
end
assert(#calls == 2)
reply(1, mcp('Title: Ada Fictional\nURL: https://linkedin.com/in/ada', true))
local partial = expect_one()
assert(#partial.rows == 1 and partial.warning:find('denied') and not partial.err)
reset()
-- Only explicit personal-site evidence qualifies. Preserve outside bios as
-- independent, neutral references. Never infer an X account from a post.
people.search(who, done)
dispatch()
reply(1, mcp('No results found', true))
reply(2, mcp('No results found', true))
reply(
  3,
  mcp(
    [[
Title: Ada Fictional
URL: https://python.org/community/talks/ada-fictional
Title: Ada Fictional
URL: https://sessionize.com/ada-fictional
Title: Ada Fictional
URL: https://softwareconf.org/speakers/ada
Title: About Ada Fictional
URL: https://ada-fictional.net/about/
Title: Hi, I am Ada Fictional
URL: https://small-coffee.dev/
]],
    true
  )
)
reply(
  4,
  mcp(
    [[
Title: Ada Fictional
URL: https://x.com/known_handle/status/123
Title: Ada Fictional
URL: https://twitter.com/known_handle
]],
    true
  )
)
local found = expect_one().rows
assert(#found == 6, vim.inspect(found))
for i = 1, 3 do
  assert(not found[i].website)
end
assert(found[4].website == 'https://ada-fictional.net/about')
assert(found[5].website == 'https://small-coffee.dev')
assert(found[6].x == 'https://twitter.com/known_handle')
reset()
for _, row in ipairs({
  {
    'https://www.linkedin.com/in/ada-fictional/?trk=search',
    'LinkedIn',
    'https://www.linkedin.com/in/ada-fictional',
  },
  { 'https://github.com/ada-fictional', 'GitHub' },
  { 'https://x.com/ada__example', 'X' },
  { 'https://twitter.com/a1', 'X' },
  { 'https://www.adaportfolio.dev/about', 'Personal site' },
  { 'https://ada.github.io', 'Personal site' },
}) do
  local link, err = people.manual(row[1])
  assert(link and not err and link.title == row[2] and link.url == (row[3] or row[1]), row[1])
end
for _, url in ipairs({
  'https://localhost',
  'https://127.0.0.1/',
  'http://github.com/ada',
  'https://user:password@example.org/',
  'https://www.linkedin.com/company/team',
  'https://linkedin.com/in/ada/%20',
  'https://linkedin.com/in/ada%2Factivity',
  'https://gitHub.com/ada/project',
  'https://github.com/login',
  'https://github.com/bad_user',
  'https://x.com/ada/status/2',
  'https://x.com/thishandleistoolong',
  'https://foo.internal/',
  'https://x.com/intent',
  'https://github.com.evil.org',
  'https://sso.example.org/auth',
  'https://www.example.org/?token=secret',
  'https://site.local/',
  'https://site.dev/about?code=opaque',
  'https://www.linkedin.com/in/%2e%2e',
  'https://example.org/about?%2574oken=hidden',
  'https://127.0.0.1.nip.io/',
  'https://sessionize.com/ada',
  'javascript:alert(1)',
}) do
  local link, reason = people.manual(url)
  assert(not link and reason and not reason:find(url, 1, true), url)
end
assert(#calls == 0)
vim.system = function()
  error('Never expose ' .. secret)
end
people.search(who, done)
dispatch()
assert(not expect_one().err:find(secret, 1, true))
vim.system, vim.env.EXA_API_KEY, vim.defer_fn = old_system, old_key, old_defer
print('Exa search privacy, attribution and transport tests passed')
