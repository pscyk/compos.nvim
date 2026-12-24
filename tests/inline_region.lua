-- No daemon, disk writes, or active user buffers.
local api, fn = vim.api, vim.fn
local region = require('compos.inline_region')
local ns = api.nvim_get_namespaces()['compos.inline.region']

local function eq(actual, expected)
  assert(
    vim.deep_equal(actual, expected),
    ('got %s, expected %s'):format(vim.inspect(actual), vim.inspect(expected))
  )
end

local function rejected(fragment, value, err)
  assert(value == nil and err and err:find(fragment, 1, true), vim.inspect({ value, err }))
end

local function file(lines)
  local b = api.nvim_create_buf(true, false)
  api.nvim_set_current_buf(b)
  api.nvim_buf_set_name(b, fn.tempname())
  api.nvim_buf_set_lines(b, 0, -1, true, lines)
  return b
end

local function lines(b)
  return api.nvim_buf_get_lines(b, 0, -1, true)
end

local function marks(b)
  return #api.nvim_buf_get_extmarks(b, ns, 0, -1, {})
end

local function normal(keys)
  vim.cmd.normal({ args = { vim.keycode(keys) }, bang = true })
end

local function visual(line, col, keys)
  api.nvim_win_set_cursor(0, { line, col })
  normal(keys)
  local r, err = region.capture(0, { visual = fn.mode() })
  normal('<Esc>')
  return r, err
end

-- Capture unsaved text, preserve registers and keep the apply in its own
-- undo block even if a caller made another edit in this Lua invocation.
local b = file({ 'first', 'quote', 'quote', 'last' })
local path = api.nvim_buf_get_name(b)
local reg = fn.getreginfo('"')
api.nvim_win_set_cursor(0, { 2, 0 })
local r = assert(region.capture(0))
eq({ r.buf, r.path, r.line1, r.line2, r.text, r.linewise }, { b, path, 2, 2, 'quote', true })
local other = assert(region.capture(b, { line1 = 3, line2 = 4 }))
eq(other.text, 'quote\nlast')
eq(marks(b), 2)
api.nvim_buf_set_lines(b, 0, 0, true, { 'new Heading' })
eq(region.anchor(r), 2)
eq(region.locate(r), { row = 2, col = 0, end_row = 2, end_col = 5 })
local before = lines(b)
local ul, gul = vim.bo[b].undolevels, vim.go.undolevels
assert(region.apply(r, 'answer\r\nline two\r\n'))
eq(lines(b), { 'new Heading', 'first', 'quote', 'answer', 'line two', 'quote', 'last' })
eq({ vim.bo[b].undolevels, vim.go.undolevels }, { ul, gul })
eq(fn.getreginfo('"'), reg)
eq(marks(b), 1)
eq(region.anchor(other), 6)
eq(region.locate(other).row, 5)
rejected('lost', region.apply(r, 'twice'))
region.clear(r)
eq(marks(b), 1)
vim.cmd('silent undo')
eq(lines(b), before)
eq(marks(b), 1)
assert(region.apply(other, 'shorter\n', 'replace'))
eq(lines(b), { 'new Heading', 'first', 'quote', 'shorter' })
eq(marks(b), 0)
assert(vim.bo[b].modified and fn.filereadable(path) == 0)

-- Characterwise EOL resolves to the final byte, even if the Visual
-- cursor itself sits one cell beyond the last character.
vim.o.selection = 'inclusive'
b = file({ 'abc', '', 'x猫é' })
r = assert(visual(1, 0, 'v$'))
eq({ r.text, r.end_col, r.linewise }, { 'abc', 3, false })
region.clear(r)
r = assert(visual(2, 0, 'v'))
eq({ r.text, r.end_col, r.linewise }, { '', 0, true })
region.clear(r)
r = assert(visual(3, 1, 'v$'))
eq({ r.text, r.end_col, r.linewise }, { '猫é', #'x猫é', false })
assert(region.apply(r, 'end', 'replace'))
eq(lines(b), { 'abc', '', 'xend' })

-- Vim resolves multi-byte, reversed and exclusive selections. The original
-- bytes outside the selected span must survive a multiline replacement.
b = file({ 'x猫é abc', 'other', 'áfter' })
r = assert(visual(1, 4, 'vh'))
eq(r.text, '猫é')
eq(region.locate(r), { row = 0, col = 1, end_row = 0, end_col = 6 })
api.nvim_buf_set_text(b, 0, 0, 0, 0, { 'prefix ' })
assert(region.apply(r, 'one\ntwo', 'replace'))
eq(lines(b), { 'prefix xone', 'two abc', 'other', 'áfter' })
vim.cmd('silent undo')
eq(lines(b)[1], 'prefix x猫é abc')
r = assert(visual(3, 0, 'v'))
eq(r.text, 'á')
region.clear(r)
r = assert(visual(2, 1, 'vj0l'))
eq(r.text, 'ther\náf')
assert(region.apply(r, 'X', 'replace'))
eq(lines(b), { 'prefix x猫é abc', 'oXter' })
vim.cmd('silent undo')
r = assert(visual(3, 0, 'Vk'))
eq({ r.line1, r.line2, r.text, r.linewise }, { 2, 3, 'other\náfter', true })
region.clear(r)
rejected('Block', visual(1, 0, '<C-v>j'))
rejected('Block', region.capture(b, { motion = 'block' }))
vim.o.selection = 'exclusive'
r = assert(visual(2, 0, 'v2l'))
eq(r.text, 'ot')
region.clear(r)
r = assert(region.capture(b, { visual = 'v' }))
eq(r.text, 'ot')
region.clear(r)

-- Exercise actual Vim operator marks. 'selection' only controls Visual mode.
local operator_region
_G.InlineRegionTest = function(kind)
  operator_region = assert(region.capture(b, { motion = kind }))
end
vim.go.operatorfunc = 'v:lua.InlineRegionTest'
api.nvim_win_set_cursor(0, { 2, 1 })
normal('g@iw')
eq(operator_region.text, 'other')
region.clear(operator_region)
normal('g@j')
eq(operator_region.text, 'other\náfter')
region.clear(operator_region)
api.nvim_win_set_cursor(0, { 1, 0 })
normal('3g@_')
eq({ operator_region.line1, operator_region.line2 }, { 1, 3 })
region.clear(operator_region)
vim.go.operatorfunc, _G.InlineRegionTest = '', nil
vim.o.selection = 'inclusive'
eq(marks(b), 0)

-- Blank lines move with their source and accept a reply at the insertion point.
b = file({ '' })
r = assert(region.capture(b))
eq(r.text, '')
api.nvim_buf_set_lines(b, 0, 0, true, { 'title' })
eq(region.anchor(r), 1)
assert(region.apply(r, 'content\n'))
eq(lines(b), { 'title', 'content' })
vim.cmd('silent undo')
eq(lines(b), { 'title', '' })
r = assert(visual(2, 0, 'v'))
api.nvim_buf_set_text(b, 1, 0, 1, 0, { 'occupied' })
rejected('changed', region.apply(r, 'new content'))
local filled = assert(region.recapture(r))
eq(filled.text, 'occupied')
region.clear(filled)
region.clear(r)

-- Stale anchors can still display the reply. Applying must fail closed,
-- including when the original quote appears on an adjacent line.
for index, edit in ipairs({
  function()
    api.nvim_buf_set_text(b, 1, 0, 1, 0, { 'prefix ' })
  end,
  function()
    api.nvim_buf_set_text(b, 1, 3, 1, 3, { ' suffix' })
  end,
  function()
    api.nvim_buf_set_text(b, 1, 1, 1, 2, { 'X' })
  end,
  function()
    api.nvim_buf_set_lines(b, 1, 2, true, {})
  end,
}) do
  b = file({ 'title', 'one', 'one' })
  r = assert(region.capture(b, { line1 = 2 }))
  edit()
  before = lines(b)
  assert(region.anchor(r))
  rejected('changed', region.apply(r, 'do not write', 'replace'))
  eq(lines(b), before)
  if index == 4 then
    rejected('changed', region.recapture(r))
  else
    local updated = assert(region.recapture(r))
    eq(updated.text, before[2])
    assert(updated.id ~= r.id and marks(b) == 2)
    eq(r.text, 'one')
    rejected('changed', region.locate(r))
    region.clear(updated)
  end
  region.clear(r)
  eq(marks(b), 0)
end

-- Edits to the first or last selected character invalidate the proposal.
-- Insertions immediately beside those characters are outside the selection.
for _, edge in ipairs({ { 1, 4, '鳥' }, { 4, 6, 'ü' }, { 1, 6, 'both' } }) do
  b = file({ 'x猫é end' })
  r = assert(visual(1, 1, 'vl'))
  api.nvim_buf_set_text(b, 0, edge[1], 0, edge[2], { edge[3] })
  before = lines(b)
  rejected('changed', region.apply(r, 'replace', 'replace'))
  eq(lines(b), before)
  region.clear(r)
end
b = file({ 'x猫é end' })
r = assert(visual(1, 1, 'vl'))
api.nvim_buf_set_text(b, 0, 6, 0, 6, { 'after' })
api.nvim_buf_set_text(b, 0, 1, 0, 1, { 'before' })
assert(region.apply(r, 'X', 'replace'))
eq(lines(b), { 'xbeforeXafter end' })
b = file({ 'prefix 猫', 'é tail' })
r = assert(visual(1, 7, 'vj0'))
eq(r.text, '猫\né')
api.nvim_buf_set_text(b, 1, 0, 1, 2, { 'ü' })
rejected('changed', region.apply(r, 'X', 'replace'))
eq(lines(b), { 'prefix 猫', 'ü tail' })
region.clear(r)

-- Recapture uses the exact surviving character span at its new position.
b = file({ 'a quote here' })
r = assert(visual(1, 2, 've'))
api.nvim_buf_set_text(b, 0, 3, 0, 6, { 'i' })
api.nvim_buf_set_lines(b, 0, 0, true, { 'a quote here' })
local updated = assert(region.recapture(r))
eq({ updated.text, updated.line1, updated.line2 }, { 'qie', 2, 2 })
rejected('changed', region.locate(r))
region.clear(r)
assert(region.apply(updated, 'different', 'replace'))
eq(lines(b), { 'a quote here', 'a different here' })

-- Applying to a hidden source preserves the current buffer and undo history.
b = file({ 'unsaved' })
r = assert(region.capture(b))
local front = file({ 'focused' })
vim.bo[b].undolevels = -1
rejected('undo', region.apply(r, 'other buffer'))
vim.bo[b].undolevels = 50
assert(region.apply(r, 'other buffer'))
eq(vim.bo[b].undolevels, 50)
eq(api.nvim_get_current_buf(), front)
eq(lines(front), { 'focused' })
eq(lines(b), { 'unsaved', 'other buffer' })
api.nvim_buf_call(b, function()
  vim.cmd('silent undo')
end)
eq(lines(b), { 'unsaved' })
r = assert(region.capture(b, { line1 = 1 }))
api.nvim_buf_set_name(b, fn.tempname())
eq(region.anchor(r), nil)
rejected('renamed', region.apply(r, 'wrong source'))
rejected('renamed', region.recapture(r))
region.clear(r)
r = assert(region.capture(b, { line1 = 1 }))
api.nvim_buf_delete(b, { force = true })
rejected('loaded', region.apply(r, 'closed'))
region.clear(r)

b = file({ 'tab', 'binary\0text' })
vim.o.virtualedit = 'all'
rejected('virtual', visual(1, 0, 'v$4l'))
vim.o.virtualedit = ''
rejected('Invalid', region.capture(b, { line1 = 2 }))
eq(marks(b), 0)
b = file({ string.rep('a', region.max_bytes), 'extra' })
r = assert(region.capture(b, { line1 = 1 }))
eq(#r.text, region.max_bytes)
rejected('16 KiB', region.capture(b, { line1 = 1, line2 = 2 }))
rejected('range', region.capture(b, { line1 = 3 }))
rejected('range', region.capture(b, { line1 = 2, line2 = 1 }))
rejected('usable', region.apply(r, ''))
rejected('usable', region.apply(r, 'zero\0byte'))
rejected('below', region.apply(r, 'reply', 'unknown'))
for _, option in ipairs({ 'readonly', 'modifiable', 'binary' }) do
  local value = vim.bo[b][option]
  vim.bo[b][option] = not value
  rejected('editable', region.capture(b))
  rejected('editable', region.apply(r, 'reply'))
  vim.bo[b][option] = value
end
api.nvim_buf_set_text(b, 0, 0, 0, 0, { 'b' })
rejected('16 KiB', region.recapture(r))
region.clear(r)
eq(marks(b), 0)
rejected('ordinary', region.capture(api.nvim_create_buf(false, true), { line1 = 1 }))
b = api.nvim_create_buf(true, false)
api.nvim_set_current_buf(b)
r = assert(region.capture(b))
eq({ r.path, r.text }, { '', '' })
assert(region.apply(r, 'draft'))
eq(lines(b), { 'draft' })
r = assert(region.capture(b))
api.nvim_buf_set_name(b, fn.tempname())
rejected('renamed', region.recapture(r))
region.clear(r)

print('Editable inline selections, tracking, stale refusal and one-step undo passed')
