-- Unpadded Files preview rows and source byte ranges. No daemon required.
local uv = vim.uv
local index = require('compos.md_files').index
local root = assert(uv.fs_realpath(assert(uv.fs_mkdtemp(vim.fn.tempname() .. ' md.XXXXXX'))))
local group = { dir = root .. '/work' }
local dir, path = group.dir .. '/docs', group.dir .. '/docs/notes.md'
vim.fn.mkdir(dir, 'p')
vim.fn.writefile({ 'local' }, group.dir .. '/a b.md')
vim.fn.writefile({ 'image' }, dir .. '/plot.png')
vim.fn.writefile({ 'outside' }, root .. '/outside.md')
assert(uv.fs_symlink(root .. '/outside.md', dir .. '/linked.md'))
local function read(lines)
  return index(group, path, table.concat(lines, '\r\n'))
end

local body = {
  '# Research',
  '## First step ##',
  '- [ ] Shared label',
  '  - [X] Nested',
  '1) [x] Shared label',
  '',
  'Check the samples',
  '測定 [chart](plot.png) and [notes](../a%20b.md)',
  '',
  '| Policy | Evidence |',
  '| ------ | -------- |',
  '| baseline | [run](https://example.org/result_(1)) |',
  '| tuned | [jump](#First%20step) |',
  '',
  '### Source notes',
  '![Training](plot.png)',
  '',
  '> A quotation',
  '> containing [data](https://example.org/data)',
  '',
  '## Final',
  'Find [one](https://example.org/1), [two](https://example.org/2).',
  '… Preview truncated',
}
local rows = read(body)
assert(rows[1].kind == 'heading' and rows[1].last_source == 22)
assert(rows[2].kind == 'section' and rows[2].section == 'First step' and rows[2].last_source == 20)
assert(rows[3].kind == 'check' and rows[3].checked == false and rows[3].marker == 2)
assert(rows[4].kind == 'check' and rows[4].checked and rows[4].marker == 4)
assert(rows[5].source == 5 and rows[5].checked and rows[5].marker == 3)
assert(not rows[6] and rows[7].source == 7 and rows[7].last_source == 8 and not rows[7].hits)
assert(rows[8].first == 7 and rows[8].last == 8 and rows[8].section == 'First step')
local chart, notes = unpack(rows[8].hits)
assert(chart.first == #'測定 ' and body[8]:sub(chart.first + 1, chart.last) == '[chart](plot.png)')
assert(chart.link.is_image and chart.link.path == dir .. '/plot.png')
assert(notes.link.path == group.dir .. '/a b.md' and notes.link.title == 'notes')
assert(rows[10].kind == 'table' and rows[11].last == 11 and not rows[11].hits)
assert(rows[12].kind == 'row' and rows[12].header == body[10] and rows[12].source == 12)
assert(rows[12].hits[1].link.url == 'https://example.org/result_(1)')
assert(rows[13].hits[1].link.anchor == 'First step')
assert(rows[15].kind == 'heading' and rows[15].level == 3 and rows[15].last_source == 20)
assert(rows[16].kind == 'image' and rows[16].hits[1].link.path == dir .. '/plot.png')
assert(rows[18].kind == 'quote' and rows[18].last == 19 and not rows[18].hits)
assert(rows[19].source == 18 and rows[19].hits[1].link.title == 'data')
assert(rows[21].last_source == 22 and not rows[23])
assert(rows[22].hits[1].link.title == 'one' and rows[22].hits[2].link.title == 'two')
assert(vim.tbl_isempty(read({ '… Preview truncated' })))
assert(vim.tbl_isempty(index(group, path, string.rep('x', 32769))))

local literal = read({
  '---',
  '- [ ] front matter',
  '---',
  '',
  '<!--',
  '- [ ] comment',
  '-->',
  '',
  '```markdown',
  '## Hidden',
  '- [ ] Sample [link](https://example.org/hidden)',
  '```',
  '',
  '    - [ ] indented [link](https://example.org/hidden)',
  '',
  '`[link](https://example.org/inline)` and \\[literal](https://example.org/escaped)',
  '',
  '[outside](../../outside.md), [symlink](linked.md), [missing](absent.md)',
  '',
  '[URL](http://example.org), [unsafe](javascript:alert), [encoded](https://example.org/?%74oken=x)',
  '',
  '[private](file:///etc/hosts), [bad](#test%0Aother)',
  '',
  '~~~',
  '- [x] unclosed [link](https://example.org/open)',
})
for i, row in pairs(literal) do
  assert(row.checked == nil and not row.hits and row.kind ~= 'section', 'actionable example on ' .. i)
end
assert(literal[11].kind == 'code' and literal[11].source == 9 and literal[11].last_source == 12)
assert(literal[14].kind == 'code' and literal[25].kind == 'code')

local setext = read({ 'Heading', '===', '', 'Intro', '---', '', 'Title [multi', 'line](#Heading)' })
assert(setext[1].last == 2 and setext[1].section == 'Heading')
assert(setext[4].kind == 'section' and setext[4].last == 5)
assert(setext[7].hits[1].last == #'Title [multi' and setext[8].hits[1].first == 0)
local links = read({ '<https://example.org/paper>', '', '[![Plot](plot.png)](https://example.org/figure)' })
assert(links[1].hits[1].link.url == 'https://example.org/paper')
assert(#links[3].hits == 1 and links[3].hits[1].link.url == 'https://example.org/figure')
local simple = read({ '## Tasks', '- [ ] First', '- [x] Second' })
assert(simple[3].checked and simple[2].checked == false and simple[1].last_source == 3)
assert(vim.fn.delete(root, 'rf') == 0)
print('Markdown Files source index and links passed')
