-- A board-local winbar. Every target is a daemon group ID, even if labels
-- repeat or the workspace order changes while a picker is open.
local text = require('compos.view_text')
local M = {}

function M.alerts(s)
  local alerts = {}
  for _, row in ipairs(s.inbox_rows or {}) do
    local gid = row.group or ''
    local bucket = alerts[gid] or { needs = 0, tech = 0 }
    if row.technical then
      bucket.tech = bucket.tech + 1
    else
      bucket.needs = bucket.needs + 1
    end
    alerts[gid] = bucket
  end
  return alerts
end

local function badge(count)
  if not count then
    return ''
  end
  return count.needs > 0 and ' !' .. count.needs or ' ×' .. count.tech
end

local function labels(s)
  local names, seen = {}, {}
  for i, group in ipairs(s.groups) do
    local label = vim.trim(text.clean(group.name))
    if label == '' then
      label = 'Untitled'
    end
    local first = seen[label]
    if first then
      names[first] = first .. '·' .. label
      names[i] = i .. '·' .. label
    else
      seen[label], names[i] = i, label
    end
  end
  return names
end

local function position(s)
  if s.group then
    for i, group in ipairs(s.groups) do
      if group.id == s.group.id then
        return i
      end
    end
  end
end

function M.select(s, id)
  for _, group in ipairs(s.groups) do
    if group.id == id then
      if not s.group or s.group.id ~= id then
        s:switch(group)
      elseif s.all_ops then
        s.all_ops = nil
        s:change_tab('Overview')
      end
      return
    end
  end
end

function M.step(s, step)
  if #s.groups > 0 then
    local index = position(s) or (step < 0 and 1 or 0)
    M.select(s, s.groups[(index - 1 + step * vim.v.count1) % #s.groups + 1].id)
  end
end

function M.formatter(s)
  local names, counts, titles = labels(s), M.alerts(s), {}
  for i, g in ipairs(s.groups) do
    titles[g.id] = names[i] .. badge(counts[g.id]) .. '   ' .. text.clean(g.dir)
  end
  return function(g)
    return titles[g.id]
  end
end

-- Keep numeric click handles stable across chat updates. Once a different
-- strip is drawn an old mouse event cannot activate its replacement.
local serial = 0
local function render(s, chunks)
  local old = s.workspace_bar
  local key = { generation = s.generation, seq = s.connecting, win = s.wins.board, chunks = chunks }
  if old and vim.deep_equal(old.key, key) then
    return old.text
  end
  local parts, hits = {}, {}
  for _, c in ipairs(chunks) do
    serial = serial + 1
    hits[serial] = c.id
    parts[#parts + 1] = (c.id == false and '%#ComposStatus#%=' or '')
      .. '%'
      .. serial
      .. '@v:lua.ComposWorkspaceClick@%#Compos'
      .. c.face
      .. '#'
      .. c.label:gsub('%%', '%%%%')
      .. '%X'
  end
  s.workspace_bar = { key = key, hits = hits, text = table.concat(parts) }
  return s.workspace_bar.text
end

function M.header(s, width)
  local active = position(s)
  if not active or s.zoom or (s.config and s.config.workspace_tabs == false) then
    s.workspace_bar = nil
    return ''
  end
  local names, counts = labels(s), M.alerts(s)
  local pending, widths, chunks = { [0] = 0 }, {}, {}
  local function more(a, b)
    local hidden = #names - (b - a + 1)
    local count = pending[#names] - pending[b] + pending[a - 1]
    local n = hidden > 0 and (width >= 26 and (' ' .. hidden .. ' more') or ' +' .. hidden) or ''
    local needs = width >= 40 and count > 0 and (' !' .. count) or ''
    return (width >= 10 and n or '') .. needs .. (width >= 22 and '  gw ' or '')
  end
  local function reserve(a, b)
    return #more(a, b)
  end
  for i, group in ipairs(s.groups) do
    local count = counts[group.id]
    pending[i] = pending[i - 1] + (count and count.needs or 0)
  end
  for i, group in ipairs(s.groups) do
    local current = active == i
    local room = current and math.min(28, width - reserve(i, i)) or 18
    local pad = room >= 6 and ' ' or ''
    local mark = room >= 10 and badge(counts[group.id]) or ''
    local name = text.fit(names[i], room - 2 * #pad - text.width(mark))
    local label = pad .. name .. mark .. pad
    local face = current and 'StatusActive' or mark ~= '' and 'BarAlert' or 'ZoomPill'
    chunks[i] = { id = group.id, label = label, face = face }
    widths[i] = text.width(label)
  end
  local first, last = text.visible_tabs(widths, active, width, reserve)
  local visible = vim.list_slice(chunks, first, last)
  local tail = more(first, last)
  if tail ~= '' then
    visible[#visible + 1] = { id = false, label = tail, face = 'StatusKey' }
  end
  return render(s, visible)
end

function M.click(s, handle)
  local bar = s.workspace_bar
  local id = bar and bar.hits[handle]
  if id == nil then
    return
  end
  -- A switch can resize panes. Leave the native mouse callback first.
  vim.schedule(function()
    if
      s.workspace_bar ~= bar
      or not s:active()
      or s.zoom
      or bar.key.win ~= s.wins.board
      or s.generation ~= bar.key.generation
      or s.connecting ~= bar.key.seq
    then
      return
    end
    if id == false then
      require('compos.actions').pick(s)
    else
      M.select(s, id)
    end
  end)
end

return M
