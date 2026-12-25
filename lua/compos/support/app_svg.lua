-- Build static diagrams from Compos shape records. Never pass raw SVG, CSS,
-- file references or arbitrary XML names to ImageMagick.
local p = require('compos.style').palette
local M = {}

local series = { p.blue, p.bridge, p.mint, p.warn, p.err, p.cyan, p.violet, p.link }
local colors = {
  none = 'none',
  currentColor = p.text,
  ['default-fg'] = p.text,
  ['default-bg'] = p.paper,
  ['dim-fg'] = p.dim,
  ['accent-fg'] = p.mint,
  ['warn-fg'] = p.warn,
  ['ok-fg'] = p.mint,
  ['alert-fg'] = p.err,
  ['error-fg'] = p.err,
  ['border-bg'] = p.border,
  ['faint-fg'] = p.muted,
  red = p.err,
  green = p.mint,
  blue = p.blue,
  yellow = p.warn,
  black = '#000000',
  white = '#ffffff',
}
local fills =
  { ['chart-sf'] = p.surface, ['chart-t1'] = p.text, ['chart-t2'] = p.dim, ['chart-mu'] = p.muted }
local strokes =
  { ['chart-bd'] = p.border, ['chart-ring'] = p.surface, ['chart-grid'] = p.border, ['chart-base'] = p.muted }
for i, color in ipairs(series) do
  fills['chart-f' .. i], strokes['chart-k' .. i] = color, color
end

function M.attrs(node)
  local attrs = {}
  if type(node.attrs) == 'table' then
    local count = 0
    for k, v in pairs(node.attrs) do
      count = count + 1
      if count > 64 then
        return {}
      end
      if type(v) == 'table' then
        k, v = v[1], v[2]
      end
      if type(k) == 'string' and (type(v) == 'string' or type(v) == 'number') then
        attrs[k] = tostring(v)
      end
    end
  end
  return attrs
end

local function number(s, cap)
  assert(type(s) ~= 'string' or #s < 48)
  local n = tonumber(s)
  assert(n and math.abs(n) <= (cap or 16384))
  return n
end

local function paint(value)
  assert(#value <= 96)
  local key, fallback = value:match('^var%(%-%-([%w%-]+),%s*(#%x+)%)$')
  if fallback then
    value = colors[key] or fallback
  else
    value = value:match('^var%(%-%-([%w%-]+)%)$') or value
  end
  if (#value == 4 or #value == 7) and value:match('^#%x+$') then
    return value
  end
  return assert(colors[value])
end

local function label(s)
  -- MSVG turns text into quoted drawing commands. Keep quotes, escapes
  -- and indirect text operators out of that language as well as XML.
  assert(type(s) == 'string' and #s <= 1024)
  return (
    s:gsub('%c', ' ')
      :gsub('[&<>"\'\\@]', {
        ['&'] = '&amp;',
        ['<'] = '&lt;',
        ['>'] = '&gt;',
        ['"'] = '”',
        ["'"] = '’',
        ['\\'] = '∖',
        ['@'] = '＠',
      })
      :gsub('%%([%a%[%%])', '％%1')
  )
end

local shapes = vim.split('g rect line circle ellipse polygon polyline path text tspan', ' ')
local numeric = vim.split('x y x1 y1 x2 y2 cx cy r rx ry width height dx dy stroke-width font-size', ' ')
local enums = {
  ['stroke-linecap'] = { butt = true, round = true, square = true },
  ['stroke-linejoin'] = { miter = true, round = true, bevel = true },
  ['text-anchor'] = { start = true, middle = true, ['end'] = true },
}
local function attributes(a, class)
  local parts = {}
  local function set(k, v)
    parts[#parts + 1] = ' ' .. k .. '="' .. v .. '"'
  end
  assert(#class <= 256)
  for token in class:gmatch('%S+') do
    if fills[token] then
      a.fill = fills[token]
    end
    if strokes[token] then
      a.stroke = strokes[token]
    end
    if token == 'chart-ti' then
      a['font-size'] = '14'
    end
  end
  for _, k in ipairs(numeric) do
    if a[k] then
      set(k, number(a[k], (k == 'font-size' or k == 'stroke-width') and 128 or nil))
    end
  end
  for _, k in ipairs({ 'fill', 'stroke' }) do
    if a[k] then
      set(k, paint(a[k]))
    end
  end
  -- MSVG starts with an invisible stroke. Opacity follows the stroke
  -- declaration or line series disappear while their axes remain visible.
  if a.stroke and not a['stroke-opacity'] then
    a['stroke-opacity'] = '1'
  end
  for _, k in ipairs({ 'fill-opacity', 'stroke-opacity', 'opacity' }) do
    if a[k] then
      set(k, number(a[k], 1))
    end
  end
  for _, k in ipairs({ 'stroke-linecap', 'stroke-linejoin', 'text-anchor' }) do
    if enums[k][a[k]] then
      set(k, a[k])
    end
  end
  for _, k in ipairs({ 'd', 'points' }) do
    local path = a[k]
    if path then
      assert(#path <= 32768 and path:match('^[MmLlHhVvCcSsQqTtAaZz%d., +%-]+$'))
      for v in path:gmatch('%d+%.?%d*') do
        number(v)
      end
      set(k, path)
    end
  end
  if a.transform then
    assert(#a.transform <= 128)
    local name, values = a.transform:match('^(%a+)%(([%d., +%-]+)%)$')
    assert((name == 'translate' or name == 'rotate') and #values < 100)
    for v in values:gmatch('%d+%.?%d*') do
      number(v)
    end
    set('transform', a.transform)
  end
  return table.concat(parts)
end

local function compile(root, pixel_width)
  assert(root.tag == 'svg')
  local a = M.attrs(root)
  local box = {}
  local viewbox = a.viewBox or a.viewbox or ''
  assert(#viewbox <= 128)
  for v in viewbox:gmatch('[^,%s]+') do
    box[#box + 1] = number(v)
  end
  if #box == 0 then
    box = { 0, 0, number(a.width), number(a.height) }
  end
  local w, h = box[3], box[4]
  assert(#box == 4 and w >= 1 and h >= 1)
  -- Match the terminal cell width directly when possible, so image.nvim
  -- doesn't need to create and cache a second rendition of each update.
  local width = math.max(1, math.floor(math.min(pixel_width or w * 3, 1280, 900 * w / h) + 0.5))
  local out = {
    ('<svg width="%d" height="%d" viewBox="%s" fill="%s" font-size="12">'):format(
      width,
      math.min(900, math.max(1, width * h / w)),
      table.concat(box, ' '),
      p.text
    ),
  }
  local count, budget, painted = 0, 128 * 1024, false
  local title = a['aria-label'] or a.title
  local function walk(node, depth)
    count = count + 1
    assert(depth <= 16 and count <= 1024)
    local tag = node.tag
    if tag == 'title' and depth == 1 and not title then
      title = node.text
    end
    -- compos-chart includes a cosmetic drop-shadow definition. Leave all
    -- definitions and filters out, together with their external references.
    if tag == 'defs' or tag == 'title' or tag == 'desc' then
      return
    end
    assert(vim.tbl_contains(shapes, tag))
    local fields = M.attrs(node)
    local attrs = attributes(fields, node.class or fields.class or '')
    local text = (tag == 'text' or tag == 'tspan') and label(node.text or '') or ''
    budget = budget - #attrs - #text - 24
    assert(budget >= 0)
    if tag ~= 'g' then
      painted = true
    end
    out[#out + 1] = '<' .. tag .. attrs .. '>' .. text
    for _, child in ipairs(node.children or {}) do
      walk(child, depth + 1)
    end
    out[#out + 1] = '</' .. tag .. '>'
  end
  for _, child in ipairs(root.children) do
    walk(child, 1)
  end
  assert(painted)
  out[#out + 1] = '</svg>'
  return table.concat(out), w, h, title
end

function M.compile(root, pixel_width)
  local ok, xml, w, h, title = pcall(compile, root, pixel_width)
  if ok then
    return xml, w, h, title
  end
end

return M
