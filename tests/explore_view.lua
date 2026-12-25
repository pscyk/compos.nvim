-- Real frame and local PNG metadata, no browser, decoder or Compos daemon.
local api = vim.api
local text = require('compos.view_text')
local media = require('compos.media')
local view = require('compos.explore_view')
local root = assert(vim.uv.fs_realpath(vim.uv.cwd()))
local fixture = root .. '/docs/board.png'
assert(media.check(fixture))
local images = {}
for i, title in ipairs({ '西門', 'Garden', 'Café', '研究', 'Road', 'Water', '主殿', 'Courtyard' }) do
  images[i] = { path = fixture, title = title }
end
local item = {
  id = 'b',
  title = 'Kyoto · 清水寺',
  subtitle = 'Visit before the crowds arrive.',
  body = 'Walk past the market to a small park.\n\nMeet by the gate.',
  images = images,
  location = { lat = 34.995, lon = 135.785 },
  links = {
    { title = 'Google Maps', url = 'https://www.google.com/maps' },
    { title = 'Wikipedia', url = 'https://en.wikipedia.org/wiki/Kyoto' },
    { title = 'Field notes', path = root .. '/docs/MARKDOWN.md', anchor = 'Reading' },
  },
  line = 9,
}
local state = {
  doc = {
    title = 'Kyoto in April',
    summary = 'Three stops around the old city.',
    path = root .. '/Dashboard/explore.md',
    items = {
      { id = 'a', title = 'Station', subtitle = 'Arrival', line = 4, images = {}, links = {} },
      item,
      { id = 'c', title = item.title, line = 16, images = {}, links = {} },
    },
  },
  index = 2,
  photo = 4,
}
local s = { group = { dir = root }, explore = state }
local saved = vim.deepcopy(s)
local available = media.available
media.available = function()
  return true, 'blocks'
end

local function render(mode, w, h, header)
  local f = text.frame(w, h)
  for _ = 1, header or 0 do
    f:line({ 'Existing header' })
  end
  view[mode](f, s)
  for _, line in ipairs(f.lines) do
    assert(text.width(line) <= w and not line:find('[%c]'), ('%d / %s'):format(w, line))
  end
  local ids, previous = {}, 0
  for _, e in ipairs(f.entries) do
    assert(e.id and not ids[e.id] and e.label ~= '' and e.index >= 1)
    ids[e.id] = true
    assert(e.line >= previous and f.lines[e.line])
    previous = e.line
    if e.thumbnail then
      local row = f.lines[e.line]
      assert(e.first < e.last and e.last <= #row)
      assert(text.width(row:sub(1, e.first)) == e.col, 'Thumbnail x must use screen cells')
      local cell = row:sub(e.first + 1, e.last)
      assert(text.width(cell) == e.width and tonumber(cell:match('%d+')) == e.index)
      assert(e.top + e.height == e.line)
    end
  end
  local slots, covered = {}, {}
  for _, fig in ipairs(f.figures or {}) do
    assert(fig.path == fixture and not slots[fig.slot])
    slots[fig.slot] = true
    assert(fig.top > (header or 0) and fig.height > 0 and fig.width > 0 and fig.col >= 0)
    assert(fig.col + fig.width <= w and fig.top + fig.height - 1 <= h)
    for row = fig.top, fig.top + fig.height - 1 do
      assert(f.lines[row]:match('^ +$') and #f.lines[row] >= fig.col + fig.width)
      assert(fig.col >= (covered[row] or 0), 'Overlapping image slots')
      covered[row] = fig.col + fig.width
    end
  end
  return f, table.concat(f.lines, '\n')
end

for _, ambi in ipairs({ 'single', 'double' }) do
  vim.o.ambiwidth = ambi
  for _, w in ipairs({ 1, 2, 5, 12, 23, 34, 49, 66, 72, 84, 110, 156, 273 }) do
    local list = render('list', w, 28)
    assert(#list.entries == 3 and list.entries[2].id == item.id and list.entries[2].kind == 'explore_item')
    assert(list.spans[list.entries[2].line].active and not list.spans[list.entries[1].line].active)
    for _, h in ipairs({ 7, 18, 28, 44, 90 }) do
      render('detail', w, h, 4)
    end
  end
end
vim.o.ambiwidth = 'single'
assert(vim.deep_equal(s, saved), 'Rendering rewrote the workspace document or selection')

local compact = render('detail', 72, 24, 4)
assert(#compact.figures == 5, 'A standard terminal should keep the hero and four thumbnails')
local f, body = render('detail', 84, 40, 4)
assert(f.figure == f.figures[1] and f.figure.slot == 'explore-hero' and f.figure.height == 18)
assert(#f.figures >= 5 and #f.figures <= 7)
for _, token in ipairs({
  item.title,
  '34.9950',
  '04 / 08',
  '[f ]f',
  'Google Maps',
  'Wikipedia',
  'Field notes',
  'Meet by the gate.',
}) do
  assert(body:find(token, 1, true), token)
end
assert(f.entries[1].hero and f.entries[1].index == 4)
assert(f.entries[1].line == f.figure.top + f.figure.height)
local last = f.entries[#f.entries]
assert(
  last.kind == 'explore_link'
    and last.index == 3
    and last.path == item.links[3].path
    and last.anchor == 'Reading'
)
assert(f.entries[#f.entries - 1].url == item.links[2].url)
for i = 1, #images do
  state.photo = i
  local frame = render('detail', 78, 42)
  assert(
    vim.iter(frame.entries):any(function(e)
      return e.thumbnail and e.index == i
    end),
    'Selection off the strip'
  )
end
local buf = api.nvim_create_buf(false, true)
f:paint(buf)
assert(not vim.bo[buf].modified)
api.nvim_buf_delete(buf, { force = true })

state.index = 1
local no_photo, missing = render('detail', 78, 36)
assert(not no_photo.figure and missing:find('local PNG', 1, true))
state.index, state.photo = 2, 1
images[1].path = root .. '/absent.png'
local gone, notice = render('detail', 78, 36)
assert(not gone.entries[1].top and notice:find('Photo unavailable', 1, true))
media.available = function()
  return false, 'Install ImageMagick'
end
local offline, why = render('detail', 78, 36)
assert(not offline.figure and why:find('Install ImageMagick', 1, true) and why:find('Wikipedia', 1, true))
local original = item.links[1]
item.links[1] = {
  title = 'https://en.wikipedia.org/wiki/MisleadingDestination',
  url = 'https://other.example/real-destination',
}
for _, width in ipairs({ 22, 45, 78 }) do
  local actual = render('detail', width, 36)
  local row = vim.iter(actual.entries):find(function(e)
    return e.url == item.links[1].url
  end)
  assert(row and actual.lines[row.line]:find('other.example', 1, true), 'Visible host at width ' .. width)
end
item.links[1] = original
media.available = available
s.explore = {}
for _, mode in ipairs({ 'list', 'detail' }) do
  local empty, instructions = render(mode, 64, 24)
  assert(#empty.entries == 0 and instructions:find('gD', 1, true) and instructions:find('Edit', 1, true))
end
s.explore.error = 'Fix Dashboard/explore.md'
local _, message = render('detail', 64, 24)
assert(message:find(s.explore.error, 1, true))
print('Explore item list, gallery, navigation targets, resources and compact states passed')
