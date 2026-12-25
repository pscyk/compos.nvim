-- Read Compos block data as data. A block may carry plain text, styled
-- segments, a range in the backing buffer or children of its own.
local M = {}

function M.array(value)
  return type(value) == 'table' and value or {}
end

function M.string(value)
  if type(value) == 'number' then
    return tostring(value)
  end
  return type(value) == 'string' and value or ''
end

function M.attr(node, key)
  local attrs = M.array(node.attrs)
  if attrs[key] ~= nil then
    return attrs[key]
  end
  for _, pair in ipairs(attrs) do
    if type(pair) == 'table' and pair[1] == key then
      return pair[2]
    end
  end
  return nil
end

function M.has(node, class)
  return (' ' .. M.string(node.class) .. ' '):find(' ' .. class .. ' ', 1, true) ~= nil
end

local tones = {
  good = 'Mint',
  ok = 'Mint',
  success = 'Mint',
  info = 'Cyan',
  accent = 'Accent',
  bad = 'Error',
  error = 'Error',
  danger = 'Error',
  alert = 'Error',
  warn = 'Warn',
  warning = 'Warn',
  dim = 'Dim',
  sep = 'Muted',
  muted = 'Muted',
  strong = 'Title',
  title = 'Title',
  bold = 'Title',
  code = 'Code',
  section = 'Section',
  link = 'Link',
  label = 'Dim',
  num = 'Cyan',
  ['action-key'] = 'Accent',
  ['keymap-key'] = 'Accent',
  ['kv-key'] = 'Dim',
  ['stat-label'] = 'Dim',
}

function M.face(class, fallback)
  for word in M.string(class):gmatch('%S+') do
    local name = word:gsub('^[cf]%-', ''):gsub('^lg%-', '')
    if tones[name] then
      return tones[name]
    end
  end
  return fallback
end

local badges = { Mint = 'BadgeMint', Warn = 'BadgeWarn', Error = 'BadgeError' }
function M.badge(class)
  return badges[M.face(class)] or 'BadgeCyan'
end

local function segment(s)
  if type(s) == 'table' then
    return M.string(s[1] or s.class), M.string(s[2] or s.text)
  end
  return '', M.string(s)
end

function M.value(node, source)
  -- A range's explicit content can be a redaction. Never substitute its
  -- underlying bytes, even when that replacement is the empty string.
  if type(node.content) == 'string' then
    return node.content
  end
  local r = M.array(node.range)
  if type(r[1]) == 'number' and type(r[2]) == 'number' and r[1] >= 0 and r[2] >= r[1] then
    return source:sub(r[1] + 1, r[2])
  end
  if node.text ~= nil and node.text ~= false then
    return M.string(node.text)
  end
  local parts = {}
  for _, s in ipairs(M.array(node.segs)) do
    local _, value = segment(s)
    parts[#parts + 1] = value
  end
  return table.concat(parts)
end

-- Text inside cells and labels is inline. Keep a custom element's words
-- even if its tag or styling is new to this client.
function M.label(node, source)
  if type(node) ~= 'table' then
    return M.string(node)
  end
  local parts = { M.value(node, source) }
  for _, child in ipairs(M.array(node.children)) do
    local label = M.label(child, source)
    if label ~= '' then
      parts[#parts + 1] = label
    end
  end
  if #parts == 1 and parts[1] == '' then
    return M.string(M.attr(node, 'alt') or node.alt or node.hint or M.attr(node, 'title'))
  end
  return vim.trim(table.concat(parts, ' '))
end

function M.url(value)
  if
    type(value) == 'string'
    and #value <= 4096
    and value:match('^https?://[^/?#%s]+')
    and not value:find('[%s%c]')
  then
    return value
  end
end

function M.action(node, label)
  local id = M.string(node.click)
  if label == '' then
    label = nil
  end
  if id ~= '' then
    return { click = id, label = label or id }
  end
  local url = M.url(node.url or node.href or M.attr(node, 'href'))
  if url then
    return { url = url, label = label or url }
  end
  local line = M.array(node.lines)[1]
  if (node.anchor or node['anchor-name']) and type(line) == 'number' and line > 0 then
    return { click = 'anchor-line:' .. line, anchor = true, label = node['anchor-name'] or label }
  end
end

-- Tabs underline a letter *inside* the label. Action bars instead put the
-- shortcut before the label. Keep those shortcuts out of Vim's key space.
function M.button(node, source)
  local key, parts = nil, {}
  for _, s in ipairs(M.array(node.segs)) do
    local class, value = segment(s)
    if class:find('action-key', 1, true) or class:find('keymap-key', 1, true) then
      key = value
    else
      parts[#parts + 1] = value
    end
  end
  local label = #parts > 0 and table.concat(parts) or M.label(node, source)
  local action = M.action(node, label)
  if action then
    action.key = key
  end
  return label, key, action
end

-- Wrappers in a heading, toolbar or cell don't own the descendant labels.
-- Keep each control separate, inheriting only an unclaimed parent's click.
function M.each_inline(nodes, source, emit, inherited)
  for _, child in ipairs(nodes) do
    local node = type(child) == 'table' and child or { text = M.string(child) }
    local children = M.array(node.children)
    if #children > 0 then
      local value = M.value(node, source)
      local action = M.action(node, value) or inherited
      if value ~= '' then
        emit(node, value, nil, action)
      end
      M.each_inline(children, source, emit, action)
    else
      local label, key, action = M.button(node, source)
      if label ~= '' then
        emit(node, label, key, action or inherited)
      end
    end
  end
end

function M.segments(node, fallback)
  local runs = {}
  for _, s in ipairs(M.array(node.segs)) do
    local class, value = segment(s)
    runs[#runs + 1] = { value, M.face(class, fallback) }
  end
  return runs
end

-- Compact bar groups sometimes carry the value above the rectangle and
-- the category below it. Only pair labels with that explicit geometry.
local function bar_group(node)
  local children = M.array(node.children)
  if #children ~= 3 or M.array(children[1]).tag ~= 'rect' then
    return
  end
  local top, height = tonumber(M.attr(children[1], 'y')), tonumber(M.attr(children[1], 'height'))
  if not (top and height and height >= 0) then
    return
  end
  local label, value
  for i = 2, 3 do
    local c = children[i]
    if M.array(c).tag ~= 'text' then
      return
    end
    local y = tonumber(M.attr(c, 'y'))
    if y and y < top then
      value = M.label(c, '')
    end
    if y and y > top + height then
      label = M.label(c, '')
    end
  end
  if value and label then
    return { label = label, value = value, height = height }
  end
end

function M.figure(node)
  local alt = M.string(node.alt or M.attr(node, 'aria-label') or M.attr(node, 'alt') or M.attr(node, 'title'))
  local labels, points, bars = {}, {}, {}
  if node.tag == 'svg' then
    local function visit(n)
      if type(n) ~= 'table' or n.tag == 'defs' or n.tag == 'filter' then
        return
      end
      local bar = n.tag == 'g' and bar_group(n)
      if bar then
        bars[#bars + 1] = bar
      elseif n.tag == 'title' then
        local title = M.label(n, '')
        if alt == '' then
          alt = title
        elseif title ~= '' and title ~= alt then
          points[#points + 1] = title
        end
      elseif n.tag == 'text' or n.tag == 'tspan' then
        local label = M.label(n, '')
        if label ~= '' and label ~= alt then
          labels[#labels + 1] = label
        end
      else
        for _, child in ipairs(M.array(n.children)) do
          visit(child)
        end
      end
    end
    visit(node)
    if alt == '' then
      alt = 'Chart'
    end
  elseif alt == '' then
    local file = M.string(node.file or node.path or M.attr(node, 'src'))
    alt = file:sub(1, 1) == '/' and vim.fs.basename(file) or 'Image'
  end
  return alt, #points > 0 and points or labels, bars
end

return M
