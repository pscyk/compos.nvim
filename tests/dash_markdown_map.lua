-- Headless fixture. The board contributes a header before the document.
local text = require('compos.view_text')
local markdown = require('compos.dash_markdown')
local root = assert(vim.uv.fs_realpath(vim.uv.cwd()))
local path = root .. '/docs/SPEC.md'
local group = { id = 'fixtures', dir = root }
local media = require('compos.media')
media.available = function()
  return true, 'kitty'
end

local function render(lines, opts)
  opts = opts or {}
  local f = text.frame(opts.width or 100, 36)
  f:line({ 'Overview' })
  local s = {
    dash_info = { md_path = path },
    group = group,
    filter = opts.filter,
    md_table = opts.focus,
    dash_collapsed = opts.folds,
  }
  markdown.render(f, s, table.concat(lines, '\r\n') .. '\r\n')
  assert(not f.md_rows[1])
  for row, m in pairs(f.md_rows) do
    assert(m.first <= row and row <= m.last and m.source > 0 and m.last_source <= #lines)
    assert(m.last_source >= m.source)
    for _, spans in ipairs({ m.hits or {}, m.cells or {} }) do
      for _, hit in ipairs(spans) do
        assert(hit.first >= 0 and hit.last > hit.first and hit.last <= #f.lines[row])
      end
    end
  end
  -- Validate the same byte ranges against Neovim's native extmark API.
  local buf = vim.api.nvim_create_buf(false, true)
  f:paint(buf)
  vim.api.nvim_buf_delete(buf, { force = true })
  return f
end

local function at(f, source, kind)
  for n = 1, #f.lines do
    local m = f.md_rows[n]
    if m and m.source == source then
      assert(m.kind == kind, ('%d expected %s, got %s'):format(source, kind, m.kind))
      return m
    end
  end
  error('missing source ' .. source .. ' in ' .. table.concat(f.lines, '\n'))
end

local function slice(f, row, hit)
  return f.lines[row]:sub(hit.first + 1, hit.last)
end

local function links(f, m)
  local found = {}
  for row = m.first, m.last do
    for _, hit in ipairs(f.md_rows[row].hits or {}) do
      local key = hit.link.url or hit.link.path or hit.link.anchor
      found[key] = (found[key] or '') .. slice(f, row, hit):gsub('%s+', '')
    end
  end
  return found
end

local fence = string.rep(string.char(96), 3)
local notes = {
  '# Work',
  '- **24** runs',
  '- **8** days',
  '## Decisions',
  '- [x] Finished',
  '  - [ ] Test an unusually long and wrapped note with [one](https://one.example) and [two](https://two.example)',
  '1. [X] Count numbered items',
  '### Option A',
  '> [!NOTE] [jump](#detailed%20view)',
  '#### Evidence',
  '- [File](../README.md)',
  '### Option B',
  '- [plot](board.png). See the report.',
  '![preview](board.png)',
  '## Detailed view',
  fence .. 'md',
  '## demo fake heading',
  '- [ ] demo fake task',
  '[demo](https://demo.example)',
  fence,
  'Unrelated',
  '+ [ ] demo actual task',
}
local f = render(notes, { width = 54 })
assert(at(f, 1, 'heading').section == nil and at(f, 2, 'kpi').last_source == 3)
local top = at(f, 4, 'section')
assert(top.first == top.last and top.last_source == 14 and f.lines[top.first]:find('2/3 done', 1, true))
local yes = at(f, 5, 'check')
assert(yes.checked and f.lines[yes.first]:sub(yes.marker + 1, yes.marker + #'☑') == '☑')
local no = at(f, 6, 'check')
assert(no.checked == false and no.last > no.first and no.section == 'Decisions')
for row = no.first, no.last do
  assert(f.md_rows[row].source == 6)
end
local both = links(f, no)
assert(
  both['https://one.example'] == 'one↗one.example' and both['https://two.example'] == 'two↗two.example'
)
assert(at(f, 8, 'heading').last_source == 11 and at(f, 10, 'heading').last_source == 11)
assert(links(f, at(f, 9, 'quote'))['detailed view'] == 'jump↓')
assert(links(f, at(f, 11, 'item'))[root .. '/README.md'] == 'File↗')
local first_img = at(f, 13, 'image')
assert(f.lines[first_img.first]:find('plot', 1, true))
local second_img = at(f, 14, 'image')
assert(second_img.last > second_img.first and #f.figures == 1)
assert(vim
  .iter(f.entries)
  :filter(function(e)
    return e.kind == 'md_image'
  end)
  :totable()[2])
assert(at(f, 15, 'section').last_source == 22)
local filtered = render(notes, { filter = 'demo' })
for i = 17, 19 do
  assert(not at(filtered, i, 'code').hits)
end
assert(at(filtered, 22, 'check').checked == false)
assert(not table.concat(filtered.lines, '\n'):find('Unrelated'))
assert(#filtered.entries == 1 and filtered.entries[1].kind == 'md_section')
-- Keep fenced examples inert in block quotes and lists too. Front matter,
-- comments and indented code should contribute no tasks to the count.
local literals = render({
  '---',
  '- [ ] demo yaml',
  '---',
  '## Examples',
  '> ' .. fence .. 'md',
  '> [demo](https://demo.example)',
  '> ' .. fence,
  '',
  '- ' .. fence,
  '  - [ ] demo list',
  '  ' .. fence,
  '',
  '      - [ ] demo code',
  '',
  '<!--',
  '- [ ] demo hidden',
  '-->',
  '',
  '- [ ] demo actual',
}, { filter = 'demo' })
for _, src in ipairs({ 2, 6, 10, 13, 16 }) do
  assert(not at(literals, src, 'code').hits)
end
assert(at(literals, 19, 'check').checked == false)
assert(literals.lines[at(literals, 4, 'section').first]:find('0/1 done', 1, true))
local folded = render(notes, { folds = { ['sec:1:decisions'] = true } })
assert(at(folded, 4, 'section').last_source == 14 and at(folded, 15, 'section'))
assert(not table.concat(folded.lines, '\n'):find('Option A', 1, true))
assert(not markdown.resolve_local_target(group, root, '../unrelated.md'))
assert(not markdown.resolve_local_target(group, root, '../'))
assert(markdown.resolve_local_target(group, root, 'README.md') == root .. '/README.md')
local invalid = render({
  '[http](http://example.com) [private](https://example.com/?token=secret) [js](javascript:example)',
})
assert(#invalid.entries == 0 and not at(invalid, 1, 'text').hits)

local rows = {
  '## Results',
  '| Project | Score | Date | Status |',
  '| --- | ---: | --- | --- |',
  '| [試験](https://research.example/a) | 100% | 2026-12-31 | Ready |',
  '| [Beta](https://beta.example) | 9% | 2026-2-03 | [details](../README.md) |',
  '| Again | 9% | 2025-12-01 | Active |',
  '',
  '| Other | Score |',
  '| --- | --- |',
  '| B | 99 |',
  '| A | 8 |',
}
local function focus(opts)
  return vim.tbl_extend('force', { path = path, line = 2 }, opts)
end
local function order(t)
  local out = {}
  for i = 1, #t.lines do
    local m = t.md_rows[i]
    if m and m.first == i and m.kind == 'row' then
      assert(m.header == rows[m.table_start])
      out[#out + 1] = m.source
    end
  end
  return table.concat(out, ',')
end
for _, width in ipairs({ 24, 52, 132 }) do
  local t = render(rows, { width = width, focus = focus({ sort = 2 }) })
  assert(order(t) == '5,6,4,10,11', order(t))
  local head = at(t, 2, 'table')
  assert(head.table_start == 2 and head.last_source == 6 and head.cells[1].column == 1)
  local beta = at(t, 5, 'row')
  assert(beta.table_start == 2 and beta.section == 'Results')
  local row_links = links(t, beta)
  assert(
    row_links['https://beta.example'] == 'Beta↗beta.example'
      and row_links[root .. '/README.md'] == 'details↗',
    vim.inspect(row_links)
  )
  local jp = at(t, 4, 'row')
  assert(links(t, jp)['https://research.example/a'] == '試験↗research.example')
  if width == 132 then
    assert(jp.first == jp.last and #jp.cells == 4 and vim.trim(slice(t, jp.first, jp.cells[2])) == '100%')
  else
    assert(beta.last > beta.first)
  end
  for row = beta.first, beta.last do
    local m = t.md_rows[row]
    assert(m.source == 5 and m.cells and m.cells[1])
    for _, h in ipairs(m.hits or {}) do
      local c = vim.iter(m.cells):find(function(cell)
        return h.first >= cell.first and h.last <= cell.last
      end)
      assert(c and c.column == (h.link.path and 4 or 1))
    end
  end
end
assert(order(render(rows, { focus = focus({ sort = 2, descending = true }) })) == '4,5,6,10,11')
assert(order(render(rows, { focus = focus({ sort = 3 }) })) == '6,5,4,10,11')
assert(order(render(rows, { focus = focus({ sort = 2, match = '9%' }) })) == '5,6,10,11')
assert(order(render(rows, { focus = focus({ sort = 2, path = 'wrong' }) })) == '4,5,6,10,11')
assert(order(render(rows, { filter = 'beta' })) == '5')
local none = render(rows, { focus = focus({ match = '[literal]' }) })
assert(order(none) == '10,11' and at(none, 2, 'table'))
assert(table.concat(none.lines, ' '):find('No matching rows'))
print('Markdown source ranges, checkbox progress, safe links, filtering, sorting and cell hits passed')
