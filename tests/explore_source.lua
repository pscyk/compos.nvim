-- A disposable workspace with local media and notes. No daemon or network.
local uv, api, fn = vim.uv, vim.api, vim.fn
local source = require('compos.explore_source')
local root = assert(uv.fs_realpath(assert(uv.fs_mkdtemp(fn.tempname() .. ' explore.XXXXXX'))))
local group = { name = 'Research', dir = root .. '/project', home = root .. '/group' }
local dir, other = group.dir .. '/Dashboard', group.home .. '/Dashboard'
local path = dir .. '/explore.md'
local function write(file, body)
  local fd = assert(uv.fs_open(file, 'w', 384))
  assert(uv.fs_write(fd, body, 0) == #body)
  assert(uv.fs_close(fd))
end
local function eq(actual, expected)
  assert(vim.deep_equal(actual, expected), vim.inspect({ actual = actual, expected = expected }))
end
local function parse(body)
  return assert(source.parse(group, path, body))
end
local function invalid(value, err)
  assert(value == nil and type(err) == 'string' and err ~= '', vim.inspect(value))
end

local original, win = api.nvim_get_current_buf(), api.nvim_get_current_win()
local buffers = api.nvim_list_bufs()
local open, system = vim.ui.open, vim.system
vim.ui.open = function()
  error('Parsing must not open a link')
end
vim.system = function()
  error('Parsing must not run any command')
end

fn.mkdir(group.dir, 'p')
fn.mkdir(other, 'p')
eq(source.path(group), path)
invalid(source.load(group))
assert(not uv.fs_stat(dir), 'Path discovery must not write the workspace')
eq(parse('## Unsaved\nOne sentence.').items[1].body, 'One sentence.')
write(other .. '/explore.md', '## Home')
eq(source.path(group), other .. '/explore.md')
eq(source.load(group).items[1].title, 'Home')
eq(source.load({ home = group.home }).items[1].title, 'Home')

fn.mkdir(dir .. '/photos', 'p')
write(dir .. '/photos/town.jpg', '\255\216\255\224jpeg sample')
write(group.dir .. '/sail.png', '\137PNG\r\n\26\nPNG sample')
write(group.dir .. '/Town.md', '# Arrival')
write(dir .. '/Field notes.md', 'A local note.')
local body = [==[# Summer in **Thailand**
A loop around Phuket.
Use the photos as a guide.

## Phuket
**Booked** · May 5
Location: 7.88, 98.39
Wikipedia: Phuket Province
A walk through [[Town#Arrival|Old Town]].
See [[Field notes]] before leaving.

![Phuket](photos/town.jpg)
![Boat](../sail.png)
![Remote view](https://example.org/coast.jpg)
[Schedule](https://example.org/ferry_(winter))
[[Town.md#Arrival|Duplicate]]

~~~markdown
## Hidden
Location: 42, 8
[Example](https://invalid.example.org/)
[[Town]]
![Fenced](photos/town.jpg)
~~~

## **Harbour**
Ferry · 30 minutes

Meet by the pier.

[Ticket](https://example.org/ticket)
[[Field notes.md|Packing list]]

## Rain day
Use the museum.
]==]
write(path, '\239\187\191' .. body:gsub('\n', '\r\n'))
local nested = parse([=[## Lookout
![Exterior [west]](photos/town.jpg)
[Notes [v2]](Field%20notes.md)]=]).items[1]
eq(nested.images, { { title = 'Exterior [west]', path = dir .. '/photos/town.jpg' } })
eq(#nested.links, 1)
eq(nested.links[1].title, 'Notes [v2]')
eq(nested.body, '')
local prose = parse('## Lookout\nSee [Notes [v2]](https://example.org/guide) for details.').items[1]
eq(prose.links[1].title, 'Notes [v2]')
eq(prose.body, 'See Notes [v2] for details.')
local titled = parse([=[## Museum
[Budget](../Town.md#day-2 "Cost $20")
[![Exterior](photos/town.jpg)](https://example.org/a)
]=]).items[1]
eq(titled.images, { { path = dir .. '/photos/town.jpg', title = 'Exterior' } })
eq(titled.links[1].anchor, 'day-2')
eq(titled.links[2].url, 'https://example.org/a')
eq(titled.links[2].title, 'Exterior')
local multiline = parse('## Museum\n![Exterior\nview](photos/town.jpg)\n').items[1]
eq(#multiline.images, 1)
eq(#multiline.links, 0)
local doc = assert(source.load(group))
eq(doc, parse(body))
eq(
  { doc.path, doc.title, doc.summary },
  { path, 'Summer in Thailand', 'A loop around Phuket. Use the photos as a guide.' }
)
eq(#doc.items, 3)
local town, ferry, indoor = unpack(doc.items)
eq({ town.line, town.title, town.subtitle }, { 5, 'Phuket', 'Booked · May 5' })
eq(town.body, 'A walk through Old Town. See Field notes before leaving.')
eq(town.images, {
  { title = 'Phuket', path = dir .. '/photos/town.jpg' },
  { title = 'Boat', path = group.dir .. '/sail.png' },
})
eq(town.location, { lat = 7.88, lon = 98.39 })
eq(town.wikipedia, 'Phuket Province')
eq(#town.links, 7)
eq(town.links[1].url, 'https://www.google.com/maps/search/?api=1&query=7.88%2C98.39')
eq(town.links[2].url, 'https://www.openstreetmap.org/?mlat=7.88&mlon=98.39#map=15/7.88/98.39')
eq(town.links[3].url, 'https://en.wikipedia.org/wiki/Phuket_Province')
eq(town.links[4], { title = 'Old Town', path = group.dir .. '/Town.md', anchor = 'Arrival' })
eq(town.links[5], { title = 'Field notes', path = dir .. '/Field notes.md' })
eq(town.links[6], { title = 'Remote view', url = 'https://example.org/coast.jpg' })
eq(town.links[7].url, 'https://example.org/ferry_(winter)')
eq({ ferry.title, ferry.subtitle, ferry.body }, { 'Harbour', 'Ferry · 30 minutes', 'Meet by the pier.' })
eq(ferry.links[2], { title = 'Packing list', path = dir .. '/Field notes.md' })
eq({ indoor.subtitle, indoor.body }, { '', 'Use the museum.' })
local together = parse('## Sources\n[One](https://one.example) · [[Town]] | [[Field notes]]\nBody').items[1]
eq({ #together.links, together.body, together.subtitle }, { 3, 'Body', '' })
local changed = parse('## Rain day\nChanged\n## Phuket\n## Phuket\n## Harbour')
eq({ changed.items[1].id, changed.items[2].id, changed.items[4].id }, { indoor.id, town.id, ferry.id })
assert(changed.items[2].id ~= changed.items[3].id)

local special = parse('## Border\n**Location:** -90, +180\nWikipedia: São Paulo').items[1]
eq(special.location, { lat = -90, lon = 180 })
eq(special.links[3].url, 'https://en.wikipedia.org/wiki/S%C3%A3o_Paulo')
for _, bad in ipairs({ '91,1', '-90.01, 0', '0, 180.1', '0, -181', 'nan, 0', '0,2&x=3', '0, 08.1.1' }) do
  local item = parse('## Bad\nLocation: ' .. bad).items[1]
  eq({ item.links, item.location }, { {} })
end

write(root .. '/outside.md', 'Outside')
write(root .. '/outside.png', '\137PNG\r\n\26\nOutside')
write(dir .. '/photos/vector.svg', '<svg></svg>')
assert(uv.fs_symlink(root .. '/outside.md', dir .. '/escape.md'))
assert(uv.fs_symlink(group.dir .. '/Town.md', dir .. '/internal.md'))
assert(uv.fs_symlink(root .. '/outside.png', dir .. '/linked.png'))
local rejected = parse(table.concat({
  '## Untrusted',
  '[[escape]]',
  '[[internal]]',
  '[[../../outside]]',
  '[[Missing note]]',
  '[outside](../../outside.md)',
  '[encoded](%2E%2E/%2E%2E/outside.md)',
  '[absolute](' .. group.dir .. '/Town.md)',
  '[absolute](<' .. group.dir .. '/Town.md>)',
  '[spaced absolute](< ' .. group.dir .. '/Town.md>)',
  '[absolute encoded](%2F' .. group.dir:sub(2):gsub(' ', '%%20') .. '/Town.md)',
  '[protocol](file:///etc/passwd)',
  '[credentials](https://person@example.org/)',
  '[signature](https://example.org/?%73ig=abc)',
  '[redirect](https://example.org/%250a)',
  '[HTTP](http://example.org/)',
  '![wrong](photos/vector.svg)',
  '![symlink](linked.png)',
  '![missing](photos/nothing.png)',
  '![remote](http://example.org/image.png)',
  '`[[Town]] [code](https://example.org/) [[Field notes]]`',
  '`Location: 2,5`',
  '`Wikipedia: Inert`',
  '',
  '    ## Indented example',
  '    [ignore](https://example.org/)',
  '',
  '```markdown',
  '## Fake',
  'Wikipedia: Inert',
  'Location: 40,70',
  '[inert](https://example.org/)',
  '```',
}, '\n'))
eq(#rejected.items, 1)
eq(rejected.items[1].links, {})
eq(rejected.items[1].images, {})
invalid(source.parse(group, path, '# No items'))
local link_list = { '## Many' }
for n = 1, 30 do
  link_list[#link_list + 1] = ('[Resource %d](https://example.org/%d)'):format(n, n)
end
eq(#parse(table.concat(link_list, '\n')).items[1].links, 24)
eq(#parse('## Exactly 2048' .. string.rep('\n', 2048)).items, 1)
invalid(source.parse(group, path, '## Links\n' .. string.rep('[small](a)', 257)))
invalid(source.parse(group, path, '## Lines\n' .. string.rep('a\n', 2048)))
invalid(source.path({ dir = group.dir .. '\0ignored' }))
invalid(source.parse(group, path, '## Empty\0byte'))
invalid(source.parse(group, path, string.rep('## Item\n', source.max_items + 1)))
invalid(source.parse(group, root .. '/outside.md', '## Outside'))
invalid(source.path(nil))
invalid(source.path({}))
write(path, '## Large\n' .. string.rep('x', source.max_bytes))
invalid(source.load(group))
assert(uv.fs_unlink(path))
assert(uv.fs_symlink(root .. '/outside.md', path))
invalid(source.load(group))
invalid(source.path(group))
fn.mkdir(root .. '/other', 'p')
assert(uv.fs_symlink(dir, root .. '/other/Dashboard'))
invalid(source.path({ dir = root .. '/other' }))
eq(api.nvim_get_current_buf(), original)
eq(api.nvim_get_current_win(), win)
eq(api.nvim_list_bufs(), buffers)
vim.ui.open, vim.system = open, system
fn.delete(root, 'rf')
print('Explore Markdown, wiki notes, maps, image links, file bounds and containment passed')
