-- Real Neovim split trees and generated Compos buffers, without a daemon.
local api = vim.api
local layout = require('compos.app_layout')
local panes = require('compos.app_panes')
local function rows(rects, start)
  local result = {}
  for i, rect in ipairs(rects) do
    local id = (start or 0) + i
    result[i] = {
      id = id,
      rect = rect,
      uid = 'buf:' .. id,
      name = 'App ' .. id,
      ro = true,
      mode = 'test-mode',
      text = 'app row ' .. id,
      version = 1,
    }
  end
  return result
end

local single = { { 0, 0, 1, 1 } }
local pair = { { 0, 0, 0.5, 1 }, { 0.5, 0, 0.5, 1 } }
local grid = { { 0, 0, 0.35, 0.4 }, { 0.35, 0, 0.65, 0.4 }, { 0, 0.4, 0.35, 0.6 }, { 0.35, 0.4, 0.65, 0.6 } }
local shapes = {
  grid,
  { { 0, 0, 0.35, 1 }, { 0.35, 0, 0.65, 0.3 }, { 0.35, 0.3, 0.65, 0.7 } },
  { { 0, 0, 1, 0.35 }, { 0, 0.35, 0.6, 0.65 }, { 0.6, 0.35, 0.4, 0.65 } },
  -- Resizing the first *leaf* after creating the tree incorrectly assigns
  -- most of the space to the compound side of each of these asymmetric cuts.
  { { 0, 0, 0.135, 0.4 }, { 0.135, 0, 0.165, 0.4 }, { 0, 0.4, 0.3, 0.6 }, { 0.3, 0, 0.7, 1 } },
  { { 0, 0, 0.4, 0.09 }, { 0, 0.09, 0.4, 0.21 }, { 0.4, 0, 0.6, 0.3 }, { 0, 0.3, 1, 0.7 } },
}
local plan = layout.plan(rows(grid))
assert(plan.split == 'right' and plan.ratio == 0.35)
assert(plan.a.split == 'below' and plan.b.split == 'below')
assert(plan.a.b.row.id == 3 and plan.b.a.row.id == 2)
assert(not pcall(layout.plan, rows({ { 0, 0, 0.7, 1 }, { 0.6, 0, 0.4, 1 } })))

vim.o.columns, vim.o.lines, vim.o.showtabline, vim.o.laststatus = 181, 59, 2, 3
local original = api.nvim_get_current_tabpage()
local function session()
  vim.cmd('tabnew')
  return {
    id = 'test',
    page = api.nvim_get_current_tabpage(),
    owned = { [api.nvim_get_current_win()] = true },
    windows = {},
    hidden = {},
    panes = {},
    buffers = {},
    opts = { graphics = false },
    visible = function(s)
      return api.nvim_get_current_tabpage() == s.page
    end,
  }
end
local function apply(s, items, why)
  panes.apply(s, { windows = items, active = items[1].id }, why or 'read')
end
local function geometry(win)
  local y, x = unpack(api.nvim_win_get_position(win))
  return { x, y, api.nvim_win_get_width(win), api.nvim_win_get_height(win) }
end
local s = session()
local frame = geometry(layout.anchor(s))
if vim.o.laststatus == 1 then
  frame[4] = frame[4] - 1 -- the first split introduces a status line
end
for case, rects in ipairs(shapes) do
  local input = rows(rects)
  apply(s, input, 'open')
  assert(vim.tbl_count(s.windows) == #rects)
  for i, rect in ipairs(rects) do
    local w = s.windows[i]
    assert(layout.valid(s, w) and vim.b[api.nvim_win_get_buf(w)].compos_app.uid == input[i].uid)
    local got = geometry(w)
    -- Integer split boundaries can round in either direction. A separator
    -- consumes one cell between adjacent content rectangles.
    for k = 1, 4 do
      local expected = (k <= 2 and frame[k] or 0) + rect[k] * frame[(k % 2 == 1) and 3 or 4]
      assert(
        math.abs(got[k] - expected) <= 1.5,
        ('case %d pane %d dimension %d: expected %.2f, got %d'):format(case, i, k, expected, got[k])
      )
    end
  end
end

-- Stable placements survive changes in row order and IDs. In particular,
-- replacing an app's detail buffer on a key must not resize any split.
local current = rows(grid)
apply(s, current, 'open')
local wins = vim.deepcopy(s.windows)
local malformed = rows(pair)
malformed[2].id = malformed[1].id
assert(not pcall(layout.reconcile, s, malformed, true))
assert(vim.deep_equal(wins, s.windows) and layout.valid(s, wins[4]))
api.nvim_win_set_width(wins[1], 48)
api.nvim_win_set_height(wins[2], 15)
local sizes = vim.tbl_map(geometry, wins)
local function unchanged(offset)
  for i, w in ipairs(wins) do
    assert(s.windows[i + offset] == w and vim.deep_equal(geometry(w), sizes[i]))
  end
end
apply(s, current)
apply(s, { current[3], current[1], current[4], current[2] })
unchanged(0)
local changed = rows(grid, 100)
apply(s, { changed[2], changed[3], changed[1], changed[4] }, 'key')
unchanged(100)
assert(api.nvim_get_current_win() == wins[2])

-- Closing a pane stays effective even if another key recreates that same
-- placement under a new daemon ID. Explicit refresh brings it back.
api.nvim_win_close(wins[4], false)
apply(s, changed)
assert(s.hidden[104] and not s.windows[104])
local replacement = rows(grid, 200)
apply(s, replacement, 'key')
assert(s.hidden[204] and not s.windows[204] and not s.hidden[104])
for i = 1, 3 do
  assert(s.windows[200 + i] == wins[i])
end
apply(s, rows(single, 200), 'key')
local settled = rows(grid, 300)
apply(s, settled, 'key')
assert(s.hidden[304] and not s.windows[304])
apply(s, settled, 'refresh')
assert(not next(s.hidden) and layout.valid(s, s.windows[304]))
api.nvim_win_close(s.windows[304], false)
apply(s, rows(single, 303))
assert(layout.valid(s, s.windows[304]), 'The last remaining app pane must stay reachable')
vim.cmd('tabclose!')

-- Users may split off a regular file or repurpose an app window. Their
-- unsaved text, cursor, dimensions, local options and focus must survive.
local function user_split(side)
  s = session()
  local initial = rows(side == 'replace' and pair or single)
  apply(s, initial, 'open')
  local b = api.nvim_create_buf(true, false)
  api.nvim_buf_set_lines(b, 0, -1, true, { 'user text', 'local changes' })
  local win
  if side == 'replace' then
    win = s.windows[2]
    api.nvim_win_set_buf(win, b)
    api.nvim_set_current_win(win)
    apply(s, initial)
    assert(not s.owned[win] and s.hidden[2])
  else
    local opts = { win = s.windows[1], split = side }
    local vertical = side == 'below' or side == 'above'
    opts[vertical and 'height' or 'width'] = vertical and 9 or 38
    win = api.nvim_open_win(b, true, opts)
  end
  local wo = vim.wo[win]
  wo.winfixheight = side == 'right'
  local fixed = { wo.winfixwidth, wo.winfixheight }
  local prior, tick = geometry(win), api.nvim_buf_get_changedtick(b)
  api.nvim_win_set_cursor(win, { 2, 3 })
  for _, rects in ipairs({ grid, single, shapes[3] }) do
    apply(s, rows(rects), 'refresh')
    assert(api.nvim_get_current_win() == win and api.nvim_win_get_buf(win) == b)
    assert(vim.bo[b].modified and api.nvim_buf_get_changedtick(b) == tick)
    assert(vim.deep_equal(api.nvim_win_get_cursor(win), { 2, 3 }))
    assert(vim.deep_equal(geometry(win), prior), vim.inspect({ side, prior, geometry(win) }))
    assert(vim.deep_equal({ wo.winfixwidth, wo.winfixheight }, fixed))
  end
  vim.cmd('tabclose!')
end
for _, side in ipairs({ 'left', 'right', 'above', 'below', 'replace' }) do
  user_split(side)
end
assert(api.nvim_get_current_tabpage() == original)
print('Native app split geometry, identity, hidden panes and unrelated editor windows passed')
