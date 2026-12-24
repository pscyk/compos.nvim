-- Pure display and real extmarks. No Compos socket or on-disk files needed.
local api = vim.api
local view = require('compos.inline_view')
local ns = api.nvim_get_namespaces()['compos.inline.view']
local sample = {
  title = 'Compare trials 19 and 20',
  model = 'example-model',
  connector = 'test-connector',
  effort = 'medium',
  turn = 2,
  state = 'complete',
  text = '## Fold results\nThe cotton sleeve slipped.\n\n```lua\n  local n = 19\n```',
  hint = '<leader>a insert   gQ review',
}

local function contents(rows, width)
  local output = {}
  for _, row in ipairs(rows) do
    local parts = {}
    for _, chunk in ipairs(row) do
      assert(type(chunk[1]) == 'string' and not chunk[1]:find('[%c]'), vim.inspect(chunk))
      parts[#parts + 1] = chunk[1]
    end
    local line = table.concat(parts)
    assert(vim.fn.strdisplaywidth(line) <= width, ('width %d / %s'):format(width, line))
    output[#output + 1] = line
  end
  return table.concat(output, '\n')
end

local function preview(fields, width)
  local opts = vim.tbl_extend('force', sample, fields or {})
  local before = vim.deepcopy(opts)
  local rows = view.lines(opts, width or 118)
  assert(vim.deep_equal(before, opts), 'Rendering changed the reply')
  assert(#rows <= (opts.max_lines or 10))
  return contents(rows, width or 118), rows
end

local shown, rows = preview()
for _, part in ipairs({ sample.title, sample.model, sample.connector, sample.effort, sample.hint, '#2' }) do
  assert(shown:find(part, 1, true), shown)
end
assert(rows[2][2][2] == 'ComposAccent' and rows[6][2][2] == 'ComposCode')
assert(rows[6][2][1] == '  local n = 19', 'Code lost its indentation')

for _, ambi in ipairs({ 'single', 'double' }) do
  vim.o.ambiwidth = ambi
  for _, width in ipairs({ 1, 2, 4, 7, 8, 12, 24, 35, 42, 72, 126 }) do
    local text = '東京 100% 研究\r\n' .. string.rep('é🙂 ', 180) .. 'done'
    preview({ text = text, state = 'working', title = '確認\0', hint = '✔\t項目' }, width)
    preview({ text = text, stale = true, truncated = true, collapsed = true }, width)
    preview({ text = text, state = 'blocked', error = 'Permission\nrequired' }, width)
  end
end
vim.o.ambiwidth = 'single'

local stream = string.rep('🐈 A short line.\n', 10000) .. 'A final line.'
local tail = preview({ text = stream, state = 'working', max_lines = 5 }, 60)
assert(tail:find('A final line.', 1, true) and tail:find('More lines', 1, true), tail)
local head = preview({ text = stream, state = 'complete', max_lines = 5 }, 60)
assert(head:find('A short line.', 1, true) and not head:find('A final line.', 1, true), head)
local stale = preview({ stale = true, truncated = true })
assert(stale:find('Source changed', 1, true) and stale:find('Partial reply', 1, true), stale)
local collapsed, summary = preview({ collapsed = true, state = 'blocked' })
assert(#summary == 1 and collapsed:find('Needs you', 1, true))
assert(not collapsed:find('Fold results', 1, true) and not collapsed:find(sample.hint, 1, true))
local question = preview({ state = 'blocked', message = 'What fabric was used?' })
assert(question:find('What fabric was used?', 1, true) and not question:find('Fold results', 1, true))
local stopped = preview({ state = 'cancelled', text = 'Partial text', error = 'Cancelled' })
assert(stopped:find('Cancelled', 1, true) and stopped:find('Partial text', 1, true))
local foot = preview({ hint = 'gQ reply  gY copy  gA open agent' }, 25)
assert(foot:find('gQ reply  gY copy', 1, true) and not foot:find('gA', 1, true))
local flood = preview({ state = 'working', text = string.rep('\n', 50000) .. 'New reply' })
assert(flood:find('New reply', 1, true), flood)
local failed = preview({ state = 'failed', error = '\27[31mBad\27[0m\tinput\0 here' })
assert(failed:find('Failed', 1, true) and failed:find('Bad  input', 1, true), failed)
assert(not failed:find('[31m', 1, true))

-- A narrow numbered split sets the available text width for both windows.
vim.o.columns = 140
local buf = api.nvim_get_current_buf()
api.nvim_buf_set_lines(buf, 0, -1, false, { 'one', 'two', 'three' })
vim.cmd.vsplit()
local split = api.nvim_get_current_win()
vim.wo[split].number = true
vim.wo[split].numberwidth = 6
api.nvim_win_set_width(split, 38)
api.nvim_win_set_cursor(split, { 2, 1 })
vim.cmd.wincmd('p')
local active = api.nvim_get_current_win()
api.nvim_win_set_cursor(active, { 3, 2 })
local before = api.nvim_buf_get_changedtick(buf)
local saved = vim.fn.getreg('"')
local other = api.nvim_create_namespace('inline.test.foreign')
api.nvim_buf_set_extmark(buf, other, 0, 0, { virt_lines = { { { 'Other plugin' } } } })
local id = view.render(buf, 1, sample)
assert(id and view.render(buf, 2, sample) == id)
local paint = api.nvim_buf_set_extmark
api.nvim_buf_set_extmark = function()
  error('Unchanged poll triggered a redraw')
end
assert(view.render(buf, 2, sample) == id)
api.nvim_buf_set_extmark = paint
local marks = api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
assert(#marks == 1 and marks[1][2] == 2 and marks[1][3] == 0)
local info = vim.fn.getwininfo(split)[1]
contents(marks[1][4].virt_lines, info.width - info.textoff)
assert(api.nvim_get_current_win() == active)
assert(vim.deep_equal(api.nvim_win_get_cursor(active), { 3, 2 }))
assert(vim.deep_equal(api.nvim_win_get_cursor(split), { 2, 1 }))
assert(api.nvim_buf_get_changedtick(buf) == before and vim.fn.getreg('"') == saved)
assert(vim.bo[buf].modified and vim.bo[buf].modifiable and vim.wo[split].number)
view.clear(buf)
view.clear(buf)
assert(#api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) == 0)
assert(#api.nvim_buf_get_extmarks(buf, other, 0, -1, {}) == 1)

local dead = api.nvim_create_buf(false, false)
view.render(dead, 0, { state = 'starting', text = '' })
local start = api.nvim_buf_get_extmarks(dead, ns, 0, -1, { details = true })
assert(#start == 1 and #start[1][4].virt_lines == 1)
assert(not vim.bo[dead].modified and vim.deep_equal(api.nvim_buf_get_lines(dead, 0, -1, false), { '' }))
api.nvim_buf_delete(dead, { force = true })
view.render(dead, 0, sample)
view.clear(dead)
print('Inline virtual replies, Unicode wrapping, bounded previews and split isolation passed')
