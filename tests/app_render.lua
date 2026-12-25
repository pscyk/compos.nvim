-- All data is local. No browser, service or connected Compos session.
local api = vim.api
local render = require('compos.app_render')
local function find(frame, label)
  for i, value in ipairs(frame.lines) do
    local col = value:find(label, 1, true)
    if col then
      return i, col - 1
    end
  end
  error('Missing ' .. label .. ' in ' .. vim.inspect(frame.lines))
end
local function body(frame)
  return table.concat(frame.lines, '\n')
end
local function hit(frame, label)
  local n, col = find(frame, label)
  return assert(render.hit(frame, n, col), label)
end
local function check(snapshot, width, graphics)
  local copy = vim.deepcopy(snapshot)
  local f = render.render(snapshot, width, { graphics = graphics, height = 32 })
  assert(vim.deep_equal(snapshot, copy), 'Renderer changed the snapshot')
  assert(#f.lines > 0 and f.cursor >= 1 and f.cursor <= #f.lines)
  assert(f.spans == f.highlights and #f.spans == #f.lines)
  for i, line in ipairs(f.lines) do
    assert(not line:find('%c') and vim.fn.strdisplaywidth(line) <= width, line)
    for _, span in ipairs(f.spans[i]) do
      assert(0 <= span[1] and span[1] < span[2] and span[2] <= #line)
      assert(type(span[3]) == 'string' and (not span[4] or type(span[4]) == 'string'))
    end
  end
  for _, a in ipairs(f.actions) do
    assert(a.col >= 0 and a.finish > a.col and a.finish <= #f.lines[a.line])
    assert(render.hit(f, a.line, a.col))
  end
  for i, offset in ipairs(snapshot.list or {}) do
    local line = assert(f.rows[i])
    assert(f.index[line] == i - 1 and f.offsets[line] == offset)
  end
  return f
end

-- A list is indexed by byte offsets into its unwrapped text. More than one
-- physical line can represent a single record, e.g. a description beneath it.
local pre, a, b = 'People\n─────\n', '  02    森\n        東京\n', '  03    München\n'
local list = {
  list = { #pre, #pre + #a },
  point = #pre + #a,
  header = {
    {
      tag = 'c-tabs',
      children = {
        { tag = 'c-tab', click = 'list-tab:all', segs = { { 'c-tab-key', 'a' }, { 'c-tab-label', 'll 2' } } },
        { tag = 'c-tab', click = 'list-tab:mine', class = 'c-tab-on', text = 'mine' },
      },
    },
  },
  footer = {
    {
      tag = 'c-keys-bar',
      children = {
        {
          tag = 'c-row',
          class = 'c-keymap-row',
          segs = { { 'c-keymap-key c-action-key', 'k' }, { 'c-keymap-cmd', 'remove' } },
        },
      },
    },
  },
  text = pre .. a .. b,
}
local view = check(list, 48)
assert(view.tabs and hit(view, 'all 2').click == 'list-tab:all')
assert(hit(view, 'mine').click == 'list-tab:mine')
assert(view.index[find(view, '東京')] == 0 and view.index[find(view, 'München')] == 1)
assert(view.cursor == view.rows[2] and view.spans[view.cursor].active)
assert(vim.deep_equal(view.hints, { ':ComposKey k remove' }) and not body(view):find('remove'))

-- Plain Compos lists include real padding, blank cells and section rules.
-- The same screen columns must line up in every record, including wide
-- characters, without changing the daemon's original byte offsets.
local function pad(value, width)
  return value .. string.rep(' ', width - vim.fn.strdisplaywidth(value))
end
local function fixed(name, state, place)
  return '  ' .. pad(name, 25) .. pad(state, 17) .. place .. '\n'
end
local header = 'Inventory\n' .. fixed('NAME', 'STATUS', 'LOCATION')
local group = 'Group ' .. string.rep('─', 55) .. '\n'
local row1 = fixed('東京', 'active', 'Main') .. fixed('', 'notes', 'Details')
local row2 = fixed('New York', '', 'East')
local row3 = fixed('München…', 'paused', 'West')
local fixed_list = {
  text = header .. group .. row1 .. row2 .. row3,
  list = { #header, #header + #group, #header + #group + #row1, #header + #group + #row1 + #row2 },
  index = 3,
}
for _, width in ipairs({ 34, 44, 96 }) do
  local f = check(fixed_list, width)
  local function col(label)
    local line, byte = find(f, label)
    return vim.fn.strdisplaywidth(f.lines[line]:sub(1, byte))
  end
  assert(col('STATUS') == col('active') and col('paused') == col('notes'))
  assert(col('active') == col('notes') and col('LOCATION') == col('Main'))
  assert(col('Main') == col('East') and col('East') == col('Details') and col('Details') == col('West'))
  assert(f.index[find(f, 'Details')] == 1 and f.cursor == find(f, 'München…'))
  if width == 96 then
    assert(body(f):find(row2, 1, true), 'Removed padding even though it fit')
  end
end
local narrow = check(fixed_list, 16)
assert(find(narrow, 'Details') and find(narrow, 'West') and find(narrow, 'East'))

-- Semantic cells override the unstyled backing rows but retain their indices.
local function cell(s)
  return { tag = 'span', class = 'lg-cell', text = s }
end
list.render = 'blocks'
list.index = 0
list.blocks = {
  {
    tag = 'c-headerline',
    children = {
      { tag = 'div', class = 'lg-row lg-head', children = { cell('Name'), cell('City') } },
    },
  },
  {
    tag = 'c-list',
    children = {
      { tag = 'c-item', lines = { 3, 4 }, click = 'list:02', children = { cell('森'), cell('東京') } },
      {
        tag = 'c-item',
        lines = { 5, 5 },
        click = 'list:03',
        children = { cell('Hannah'), cell('München') },
      },
    },
  },
}
view = check(list, 40)
assert(view.cursor == view.rows[1] and view.spans[view.cursor].active)
assert(hit(view, '東京').click == 'list:02' and hit(view, 'München').click == 'list:03')

local page = {
  text = 'Secret text\npublic code\nThird',
  point = 12,
  render = 'blocks',
  blocks = {
    {
      tag = 'c-page',
      children = {
        {
          tag = 'c-title',
          lines = { 1, 1 },
          children = {
            { tag = 'c-headline', text = 'Results' },
            { tag = 'c-status', text = 'ready', class = 'good' },
          },
        },
        {
          tag = 'c-toolbar',
          children = {
            {
              tag = 'c-action',
              click = 'report-change',
              segs = {
                { 'c-action-key', 'e' },
                { 'c-action-label', 'Edit' },
              },
            },
            {
              tag = 'c-action',
              click = 'report-save',
              segs = {
                { 'c-action-key', 's' },
                { 'c-action-label', 'Save' },
              },
            },
          },
        },
        {
          tag = 'c-group',
          lines = { 2, 2 },
          anchor = 'group2',
          children = {
            { tag = 'c-headline', text = 'Details' },
            { tag = 'pre', range = { 0, 11 }, content = '[hidden]' },
            { tag = 'code', range = { 12, 23 } },
            {
              tag = 'c-properties',
              children = {
                {
                  tag = 'c-field',
                  children = {
                    { tag = 'c-label', text = 'Site' },
                    {
                      tag = 'c-value',
                      text = 'Málaga',
                    },
                  },
                },
              },
            },
          },
        },
        {
          tag = 'custom-notice',
          children = {
            { tag = 'c-prose', text = 'Read https://example.org/雪.' },
            { tag = 'a', attrs = { { 'href', 'https://example.org/guide' } }, text = 'Guide' },
            { tag = 'a', href = 'javascript:bad()', text = 'Untrusted' },
          },
        },
        {
          tag = 'c-stats',
          children = {
            {
              tag = 'c-stat',
              children = {
                { tag = 'c-label', text = 'Events' },
                { tag = 'c-value', text = '29' },
              },
            },
          },
        },
        {
          tag = 'c-table',
          children = {
            {
              tag = 'c-tr',
              children = {
                { tag = 'c-td', text = 'Server' },
                { tag = 'c-td', text = 'Online', class = 'good' },
              },
            },
          },
        },
      },
    },
  },
}
view = check(page, 54)
assert(not body(view):find('Secret') and find(view, '[hidden]') and find(view, 'public code'))
assert(find(view, 'Málaga') and find(view, 'EVENTS') and find(view, 'Online'))
assert(view.cursor == find(view, 'Details'))
assert(hit(view, 'Details').click == 'anchor-line:2')
assert(hit(view, 'Edit').click == 'report-change' and hit(view, 'Save').key == 's')
assert(hit(view, 'https://').url == 'https://example.org/雪')
assert(hit(view, 'Guide').url == 'https://example.org/guide')
assert(not render.hit(view, find(view, 'Untrusted')))
assert(not render.hit(view, find(view, 'Save'), 0))

local url = 'https://example.org/guide/one/very-long-name'
local wrapped = check({
  blocks = {
    { tag = 'c-table', children = { { tag = 'c-tr', children = { cell(url) } } } },
  },
}, 22)
assert(#wrapped.lines > 1 and #wrapped.actions == #wrapped.lines)
for _, a in ipairs(wrapped.actions) do
  assert(a.url == url)
end

-- A nested container must not turn its first link into the action of
-- every sibling. Exercise both aligned and wrapped rows.
local function button(name)
  return { tag = 'c-action', text = name, click = name:lower() }
end
local function link(name)
  return { tag = 'a', text = name, href = 'https://example.org/' .. name }
end

-- Size the separator in cells, but keep it out of both UTF-8 hit ranges.
local refs = { blocks = { { tag = 'c-toolbar', children = { link('旅行'), link('Maps') } } } }
local gap = ' · '
local fit = vim.fn.strdisplaywidth('旅行' .. gap .. 'Maps') + 2
local together = check(refs, fit)
local left, right = hit(together, '旅行'), hit(together, 'Maps')
assert(#together.lines == 1 and body(together):find('旅行' .. gap .. 'Maps', 1, true))
assert(left.url == 'https://example.org/旅行' and right.url == 'https://example.org/Maps')
assert(left.finish - left.col == #'旅行' and right.col - left.finish == #gap)
for byte = left.finish, right.col - 1 do
  assert(not render.hit(together, 1, byte))
end
assert(together.spans[1][2][3] == 'ComposDim')
local apart = check(refs, fit - 1)
assert(
  hit(apart, '旅行').line == 1 and hit(apart, 'Maps').line == 2 and not body(apart):find('·', 1, true)
)
local mixed = check(
  { blocks = { { tag = 'c-toolbar', children = { link('Docs'), button('Retry'), link('Help') } } } },
  50
)
assert(not body(mixed):find('·', 1, true) and hit(mixed, 'Retry').click == 'retry')

local nested = {
  blocks = {
    {
      tag = 'table',
      children = {
        {
          tag = 'tr',
          children = {
            { tag = 'td', text = 'API' },
            {
              tag = 'td',
              children = { button('Retry'), { tag = 'span', children = { link('Logs'), button('Stop') } } },
            },
          },
        },
      },
    },
    { tag = 'h2', children = { link('Docs'), { tag = 'b', children = { link('More') } } } },
    { tag = 'c-toolbar', children = { { tag = 'c-group', children = { button('Open'), button('Close') } } } },
    {
      tag = 'c-tabs',
      children = {
        {
          tag = 'div',
          children = {
            { tag = 'c-tab', text = 'Now', click = 'tab:now' },
            { tag = 'c-tab', text = 'Past', click = 'tab:past' },
          },
        },
      },
    },
  },
}
for _, width in ipairs({ 18, 60 }) do
  local f = check(nested, width)
  for _, label in ipairs({ 'Retry', 'Stop', 'Open', 'Close' }) do
    assert(hit(f, label).click == label:lower())
  end
  for _, label in ipairs({ 'Logs', 'Docs', 'More' }) do
    assert(hit(f, label).url == 'https://example.org/' .. label)
  end
  assert(hit(f, 'Now').click == 'tab:now' and hit(f, 'Past').click == 'tab:past')
  assert(not render.hit(f, find(f, 'API')))
end

-- SVG geometry stays with the media module, and labels remain selectable.
local chart = {
  tag = 'svg',
  attrs = { { 'viewBox', '0 0 100 80' }, { 'aria-label', 'Weekly demand' } },
  children = {
    {
      tag = 'g',
      children = {
        { tag = 'rect', attrs = { { 'x', '2' }, { 'y', '15' }, { 'height', '40' }, { 'width', '12' } } },
        { tag = 'text', attrs = { { 'y', '10' } }, text = '9' },
        { tag = 'text', attrs = { { 'y', '70' } }, text = 'Tue' },
      },
    },
  },
}
local path = assert(vim.uv.fs_realpath('examples/phuket/Dashboard/images/longtails.jpg'))
local gallery = {
  blocks = {
    chart,
    {
      tag = 'div',
      click = 'open-photo',
      children = {
        { tag = 'img', file = path, attrs = { { 'alt', 'Boats' } } },
      },
    },
    { tag = 'img', attrs = { { 'src', 'https://example.org/photo.png' }, { 'alt', 'External' } } },
  },
}
local plain = check(gallery, 38, false)
assert(#plain.figures == 0 and find(plain, '█') and find(plain, 'Tue') and find(plain, 'Boats'))
local graphics = check(gallery, 38, true)
assert(#graphics.figures == 2 and graphics.figures[1].svg == chart and graphics.figures[2].path == path)
assert(find(graphics, 'Weekly demand') and find(graphics, 'Boats') and find(graphics, 'External'))
local photo = graphics.figures[2]
assert(render.hit(graphics, photo.line, photo.col).click == 'open-photo')
local wide = check(gallery, 140, true)
assert(wide.figures[1].height == 12 and wide.figures[2].height == 19)
for _, figure in ipairs(graphics.figures) do
  assert(figure.line > 0 and figure.line + figure.height <= #graphics.lines)
  for n = figure.line, figure.line + figure.height - 1 do
    assert(not graphics.lines[n]:find('%S') and #graphics.lines[n] >= figure.width + figure.col)
  end
end
local repeated = { blocks = {} }
for i = 1, 11 do
  repeated.blocks[i] = chart
end
assert(#check(repeated, 38, true).figures == 8)

-- The daemon's file-view buffers have no text. Images use the same local
-- media checks as app figures, including the HTML-backed image-view mode.
for _, mode in ipairs({ 'file', 'image', 'html' }) do
  local file = check({ render = mode, path = path, text = '', ro = true }, 60, true)
  assert(#file.figures == 1 and file.figures[1].path == path and find(file, 'longtails.jpg'))
end
local dir = vim.fs.dirname(vim.fs.dirname(path))
local unsupported = check({ render = 'file', path = dir .. '/unknown.mov' }, 60, true)
assert(#unsupported.figures == 0 and find(unsupported, 'media viewer'))
local site = check({ render = 'web', web_url = 'https://example.org/maps' }, 60)
assert(hit(site, 'example.org/maps').url == 'https://example.org/maps')
local app = check({ render = 'app', text = '<script>hidden</script>', web_url = 'javascript:no()' }, 60)
assert(#app.actions == 0 and not body(app):find('hidden') and find(app, 'interactive page'))
local term = check({ render = 'terminal', text = 'Finished in 3s' }, 60)
assert(find(term, 'Terminal output only') and find(term, 'Finished in 3s'))

local html = [[<html><head><style>hidden css</style></head><body>
  <h1>News &amp; updates</h1><p>See <a href="https://example.org/a?x=1&amp;y=2"><b>the guide</b></a>.</p>
  <img src="images/longtails.jpg" alt="Boat"><img src="https://example.org/remote.png" alt="Remote">
  <img src="../../../docs/board.png" alt="Escaped"><div hidden>hidden content</div>
  <script>hidden script</script><input type="password" value="hidden value">
</body></html>]]
local doc = check({ render = 'html', directory = dir, text = html, ro = true }, 60, true)
if vim.treesitter.language.add('html') then
  assert(find(doc, 'News & updates') and not body(doc):find('hidden'))
  assert(hit(doc, 'the guide').url == 'https://example.org/a?x=1&y=2')
  assert(hit(doc, 'Remote').url == 'https://example.org/remote.png')
  assert(#doc.figures == 1 and doc.figures[1].path == path)
else
  assert(find(doc, 'HTML view'))
end
local raw = check({ render = 'html', path = dir .. '/index.html', text = html, ro = false }, 180, true)
assert(find(raw, '<script>') and #raw.figures == 0)

local md = [[# News
Read [the guide](https://example.org/start).
![Boat](images/longtails.jpg)
![External](https://example.org/remote.jpg)
![Escaped](../../../docs/board.png)

```md
[Example](https://example.org/ignored)
![Example](images/longtails.jpg)
```]]
local preview = check({ render = 'markdown', path = dir .. '/notes.md', text = md, ro = true }, 60, true)
if vim.treesitter.language.add('markdown') and vim.treesitter.language.add('markdown_inline') then
  assert(hit(preview, 'the guide').url == 'https://example.org/start')
  assert(hit(preview, 'External').url == 'https://example.org/remote.jpg')
  assert(#preview.figures == 1 and preview.figures[1].path == path and find(preview, 'Boat'))
  assert(not render.hit(preview, find(preview, 'https://example.org/ignored')))
end
local source = check({ render = 'markdown', path = dir .. '/notes.md', text = md, ro = false }, 60, true)
assert(find(source, '![Boat]') and #source.figures == 0)

local buf = api.nvim_create_buf(false, true)
vim.bo[buf].readonly = true
for _, s in ipairs({ list, page, gallery, { text = 'unstructured\nplain text' }, {} }) do
  for _, width in ipairs({ 1, 7, 16, 39, 62, 120 }) do
    local rendered = check(s, width)
    rendered:paint(buf)
    assert(vim.bo[buf].readonly and not vim.bo[buf].modifiable)
    assert(vim.deep_equal(rendered.lines, api.nvim_buf_get_lines(buf, 0, -1, false)))
  end
end
api.nvim_buf_delete(buf, { force = true })
print('Native app rendering, click targets, list offsets and figures passed')
