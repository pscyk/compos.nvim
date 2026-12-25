-- Recover a split tree from window-rects. A cut is valid only when no window
-- crosses it. Keep existing splits (including manual resizing) while the
-- backend keeps the same topology.
local api = vim.api
local M = {}
local epsilon = 1e-6

local function partition(rows, axis)
  local sorted = vim.list_slice(rows)
  table.sort(sorted, function(a, b)
    return a.rect[axis] < b.rect[axis]
  end)
  local start, edge = sorted[1].rect[axis], -math.huge
  local boundary, cut
  for i, r in ipairs(sorted) do
    local pos = r.rect[axis]
    if i > 1 and not cut and pos >= edge - epsilon then
      cut, boundary = i - 1, pos
    end
    edge = math.max(edge, pos + r.rect[axis + 2])
  end
  if cut then
    return vim.list_slice(sorted, 1, cut),
      vim.list_slice(sorted, cut + 1),
      (boundary - start) / (edge - start)
  end
end

function M.plan(rows)
  if #rows == 1 then
    return { row = rows[1] }
  end
  for axis = 1, 2 do
    local a, b, fraction = partition(rows, axis)
    if a then
      return { split = axis == 1 and 'right' or 'below', ratio = fraction, a = M.plan(a), b = M.plan(b) }
    end
  end
  error('Compos supplied overlapping window rectangles')
end

local function make(s, win, node)
  if node.row then
    s.windows[node.row.id] = win
    return
  end
  -- Set the share on the split before descending. Once its first child
  -- has split again that child is no longer a handle for the entire subtree.
  local horizontal = node.split == 'right'
  local space = (horizontal and api.nvim_win_get_width(win) or api.nvim_win_get_height(win)) - 1
  local size = math.max(1, space - math.floor(space * node.ratio + 0.5))
  local config = { win = win, split = node.split }
  config[horizontal and 'width' or 'height'] = size
  local other = api.nvim_open_win(api.nvim_win_get_buf(win), false, config)
  s.owned[other] = true
  make(s, win, node.a)
  make(s, other, node.b)
end

function M.valid(s, win)
  return win and api.nvim_win_is_valid(win) and api.nvim_win_get_tabpage(win) == s.page and s.owned[win]
end

function M.anchor(s)
  if not api.nvim_tabpage_is_valid(s.page) then
    return
  end
  for _, w in ipairs(api.nvim_tabpage_list_wins(s.page)) do
    if s.owned[w] then
      return w
    end
  end
end

function M.hide(s, win)
  s.owned[win] = nil
  for id, w in pairs(s.windows) do
    if w == win then
      s.windows[id], s.hidden[id] = nil, true
    end
  end
end

-- Closing old splits can make Neovim redistribute space to unrelated
-- windows. Hold their existing sizes just for the rebuild, even if a split
-- cannot be made. Never change global 'equalalways' or enter a user window.
local function rebuild(s, existing, plan)
  local fixed = {}
  local ok, err = pcall(function()
    for _, win in ipairs(api.nvim_tabpage_list_wins(s.page)) do
      if not s.owned[win] and api.nvim_win_get_config(win).relative == '' then
        local wo = vim.wo[win]
        fixed[win] = { wo.winfixwidth, wo.winfixheight }
        wo.winfixwidth, wo.winfixheight = true, true
      end
    end
    for i = #existing, 2, -1 do
      api.nvim_win_close(existing[i], false)
      s.owned[existing[i]] = nil
    end
    s.windows = {}
    make(s, existing[1], plan)
  end)
  for win, options in pairs(fixed) do
    if api.nvim_win_is_valid(win) then
      vim.wo[win].winfixwidth, vim.wo[win].winfixheight = unpack(options)
    end
  end
  if not ok then
    error(err, 0)
  end
end

function M.reconcile(s, rows, restore)
  -- An app may replace its detail window on every cursor move. Match the
  -- daemon's rectangles to existing Neovim splits independently of row order,
  -- keeping manual sizes and tracking a closed pane across new daemon IDs.
  local shape, ids, visible, hidden, windows = {}, {}, {}, {}, {}
  for _, row in ipairs(rows) do
    assert(not ids[row.id], 'Duplicate Compos window ID')
    ids[row.id] = true
  end
  local reuse = true
  for _, row in ipairs(rows) do
    local slot = table.concat(row.rect, ':')
    assert(not shape[slot], 'Duplicate Compos window rectangle')
    shape[slot] = row.id
    local prior = s.shape and s.shape[slot]
    if not restore and (s.hidden[row.id] or (s.hidden[prior] and not ids[prior])) then
      hidden[row.id] = true
    else
      visible[#visible + 1] = row
      local win = s.windows[prior]
      if M.valid(s, win) then
        windows[row.id] = win
      else
        reuse = false
      end
    end
  end
  local existing = vim.tbl_filter(function(win)
    return s.owned[win]
  end, api.nvim_tabpage_list_wins(s.page))
  if #existing == 0 or #rows == 0 then
    return
  end
  -- While a new detail is loading an app can briefly omit its window.
  -- Retain closed placements until refresh, but never leave a live client
  -- displaying stale content if only previously hidden windows remain.
  if not restore then
    if #visible == 0 then
      return M.reconcile(s, rows, true)
    end
    for slot, id in pairs(s.shape or {}) do
      if s.hidden[id] and not ids[id] and not shape[slot] then
        hidden[id], shape[slot] = true, id
      end
    end
  end
  if reuse and #existing == #visible then
    s.windows = windows
  else
    rebuild(s, existing, M.plan(visible))
  end
  s.hidden, s.shape = hidden, shape
end
return M
