-- Render the daemon's structured buffer into selectable Neovim lines.
-- Display lines are one-based. List indices and UTF-8 byte offsets are
-- zero-based, including the exclusive end of every click target.
local text = require('compos.view_text')
local block = require('compos.app_blocks')
local markdown = require('compos.chat_markdown')
local array = block.array
local M = {}

local View = {}
View.__index = View

local function line_of(node, parent)
  local first = array(node.lines)[1]
  return type(first) == 'number' and first or parent
end

-- Compos lists can have section headings and several physical lines per
-- record. Use the daemon's byte offsets, never a guessed header height.
local function source_map(s)
  local lines = vim.split(block.string(s.text), '\n', { plain = true })
  local offsets, indices, list = {}, {}, array(s.list)
  local at, index, selected, point = 0, 0, nil, 1
  for n, value in ipairs(lines) do
    offsets[n] = at
    if at <= (tonumber(s.point) or 0) then
      point = n
    end
    while type(list[index + 1]) == 'number' and list[index + 1] <= at do
      index = index + 1
    end
    if index > 0 then
      indices[n] = index - 1
    end
    at = at + #value + 1
  end
  if #list > 0 then
    selected = type(s.index) == 'number' and s.index >= 0 and s.index < #list and s.index or indices[point]
  end
  return lines, offsets, indices, point, selected
end

function View:record(first, source)
  local f = self.frame
  if not source then
    return
  end
  local index = self.indices[source]
  for n = first, #f.lines do
    f.offsets[n] = self.offsets[source]
    f.index[n] = index
    if index then
      f.rows[index + 1] = f.rows[index + 1] or n
      if index == self.selected then
        f.spans[n].active = true
      end
    end
    if source == self.point and not f.cursor then
      f.cursor = n
    end
  end
end

local function target(f, line, col, finish, action)
  if not action or finish <= col then
    return
  end
  local a = vim.tbl_extend('force', action, { line = line, col = col, finish = finish })
  f.actions[#f.actions + 1] = a
end

-- Run marks travel through the standard width-aware wrapper. Project the
-- targets onto the final lines before view_text paints the highlights.
function View:put(runs, source, action, format)
  local f, chunks, marks, bytes = self.frame, {}, {}, 0
  for _, run in ipairs(runs) do
    local value = text.clean(run[1])
    chunks[#chunks + 1] = value
    if (run[2] or run[3]) and value ~= '' then
      marks[#marks + 1] = { bytes, bytes + #value, run[2] or 'Link', run[3] }
    end
    if run[2] ~= 'Code' and not run[3] and (not action or action.anchor) then
      for a, url in value:gmatch([=[()(https?://[^%s<>"']+)]=]) do
        url = url:gsub('[.,;!%)%]]+$', '')
        if block.url(url) then
          marks[#marks + 1] = { bytes + a - 1, bytes + a - 1 + #url, 'Link', { url = url, label = url } }
        end
      end
    end
    bytes = bytes + #value
  end
  local first = #f.lines + 1
  local body = table.concat(chunks)
  if format == 'markdown' and body:find('[%*`%[_]') then
    markdown.line(f, body, runs[1][2])
  else
    f:wrap(body, nil, nil, marks)
  end
  for n = first, #f.lines do
    for _, span in ipairs(f.spans[n]) do
      if type(span[4]) == 'string' then
        target(f, n, span[1], span[2], { url = span[4], label = span[4] })
      elseif span[4] then
        target(f, n, span[1], span[2], span[4])
        span[4] = span[4].url
      end
    end
    target(f, n, #f.pad, #f.lines[n], action)
  end
  self:record(first, source)
end

function View:paragraph(value, face, source, action, format)
  for _, line in ipairs(vim.split(value, '\n', { plain = true })) do
    self:put({ { line:gsub('\t', '  '), face } }, source, action, format)
  end
end

function View:gap()
  local f = self.frame
  if #f.lines > 0 and f.lines[#f.lines] ~= '' then
    f:line()
  end
end

function View:buttons(nodes, source)
  local runs, width = {}, 0
  block.each_inline(nodes, self.raw, function(node, label, key, action)
    local tab = node.tag == 'c-tab'
    if tab and action then
      self.frame.tabs = true
    end
    local active = block.has(node, 'c-tab-on') or block.attr(node, 'current') == 'true'
    if key and not tab then
      self:hint(key, label)
    end
    if label ~= '' and not block.has(node, 'c-tabs-leader') then
      local item = tab and active and (' ' .. label .. ' ')
        or (node.tag == 'c-action' and ('[ ' .. label .. ' ]') or label)
      local w = text.width(item)
      local prior = runs[#runs] and runs[#runs][3]
      local adjacent = prior and prior.url and action and action.url and prior ~= action
      local gap = adjacent and ' · ' or ' '
      local gap_width = text.width(gap)
      if width > 0 and width + w + gap_width > self.frame.width then
        self:put(runs, source)
        runs, width = {}, 0
      end
      if width > 0 then
        runs[#runs + 1] = { gap, adjacent and 'Dim' or nil }
        width = width + gap_width
      end
      local face = active and 'Tab' or block.face(node.class, tab and 'Dim' or 'Cyan')
      runs[#runs + 1] = { item, face, action }
      width = width + w
    end
  end)
  if #runs > 0 then
    self:put(runs, source)
  end
end

-- The concatenated value sizes a table cell. Its runs keep each label's
-- own action and are also used for headings with inline links.
function View:inline(node, face, owner)
  local runs, parts = {}, {}
  local function add(value, style, action)
    if #runs > 0 then
      runs[#runs + 1] = { '  ' }
    end
    runs[#runs + 1] = { value, style, action }
    parts[#parts + 1] = value
  end
  local value = block.value(node, self.raw)
  if value ~= '' then
    add(value, face, owner)
  end
  block.each_inline(node.children, self.raw, function(child, label, key, action)
    if key then
      self:hint(key, label)
    end
    if child.tag == 'c-status' or child.tag == 'c-badge' then
      add(' ' .. label .. ' ', block.badge(child.class), action)
    else
      add(label, action and 'Link' or block.face(child.class, face), action)
    end
  end, owner)
  return runs, table.concat(parts, '  ')
end

function View:hint(key, label)
  if not self.keys[key] then
    self.keys[key] = true
    self.hints[#self.hints + 1] = ':ComposKey ' .. key .. ' ' .. label
  end
end

local function cell_lines(value, width)
  if text.width(value) <= width then
    return { value }
  end
  local tmp = text.frame(width, 1)
  tmp.pad, tmp.width = '', width
  tmp:wrap(value)
  return tmp.lines
end

-- Share column sizing between semantic lists, property sheets and tables.
-- Let the longest columns wrap first. A very narrow pane stacks each row.
function View:grid(rows)
  local f, widths, total = self.frame, {}, 0
  for _, row in ipairs(rows) do
    for i, cell in ipairs(row.cells) do
      local w = math.max(widths[i] or 1, text.width(cell[1]))
      total = total + w - (widths[i] or 0)
      widths[i] = w
    end
  end
  local budget = f.width - 2 * (#widths - 1)
  local compact = total > budget and budget < 5 * #widths
  if total > budget and not compact then
    local order = {}
    for i = 1, #widths do
      order[i] = i
    end
    table.sort(order, function(a, b)
      return widths[a] < widths[b]
    end)
    for rank, i in ipairs(order) do
      widths[i] = math.min(widths[i], math.floor(budget / (#order - rank + 1)))
      budget = budget - widths[i]
    end
  end
  for _, row in ipairs(rows) do
    local runs, split, height = {}, {}, 1
    -- Let the shared wrapper carry clickable spans across narrow splits.
    -- Wrapping a rich cell as plain strings would lose its byte ranges.
    local stacked = compact
    for i, cell in ipairs(row.cells) do
      if cell.runs and text.width(cell[1]) > widths[i] then
        stacked = true
      end
    end
    for i, cell in ipairs(row.cells) do
      if stacked then
        if cell[1] ~= '' then
          if #runs > 0 then
            runs[#runs + 1] = { '  ' }
          end
          vim.list_extend(runs, cell.runs or { cell })
        end
      else
        split[i] = cell_lines(cell[1], widths[i])
        height = math.max(height, #split[i])
      end
    end
    for n = 1, height do
      if not stacked then
        runs = {}
        for i, cell in ipairs(row.cells) do
          local part = split[i][n] or ''
          local space = string.rep(' ', math.max(0, widths[i] - text.width(part)))
          if cell.right then
            runs[#runs + 1] = { space }
          end
          if cell.runs and n == 1 then
            vim.list_extend(runs, cell.runs)
          else
            runs[#runs + 1] = { part, cell[2], cell[3] }
          end
          if i < #row.cells then
            runs[#runs + 1] = { (cell.right and '' or space) .. '  ' }
          end
        end
      end
      self:put(runs, row.source, row.action)
    end
  end
end

function View:table(nodes, source)
  local rows = {}
  local function add(node)
    if node.tag == 'thead' or node.tag == 'tbody' or node.tag == 'tfoot' then
      for _, row in ipairs(array(node.children)) do
        add(row)
      end
      return
    end
    local head = block.has(node, 'c-thead') or block.has(node, 'lg-head')
    local cells = {}
    for _, child in ipairs(array(node.children)) do
      local value = block.label(child, self.raw)
      local action = block.action(child, value)
      -- Keep the full destination on every wrapped fragment of a URL cell.
      if not action and block.url(value) then
        action = { url = value, label = value }
      end
      local default = child.tag == 'c-label' and 'Dim' or nil
      local face = (head or child.tag == 'th') and 'Section' or block.face(child.class, default)
      local seg = array(child.segs)[1]
      if type(seg) == 'table' then
        face = block.string(seg[1]):find('c-badge', 1, true) and block.badge(seg[1])
          or block.face(seg[1], face)
      end
      local nested
      if #array(child.children) > 0 then
        nested, value = self:inline(child, face, action)
      end
      cells[#cells + 1] = {
        head and not nested and value:upper() or value,
        action and action.url and 'Link' or face,
        action,
        right = block.has(child, 'c-num'),
        runs = nested,
      }
    end
    if #cells == 0 then
      cells[1] = { block.value(node, self.raw), block.face(node.class) }
    end
    rows[#rows + 1] =
      { cells = cells, source = line_of(node, source), action = block.action(node, cells[1][1]) }
  end
  for _, node in ipairs(nodes) do
    add(node)
  end
  self:grid(rows)
end

function View:stats(nodes, source)
  local rows = {}
  local narrow = #nodes * 12 > self.frame.width
  for col, node in ipairs(nodes) do
    for i, field in ipairs(array(node.children)) do
      local r, c = narrow and col or i, narrow and i or col
      rows[r] = rows[r] or { cells = {}, source = line_of(node, source) }
      local val = block.label(field, self.raw)
      local face = field.tag == 'c-value' and block.face(node.class, 'Accent') or 'Dim'
      rows[r].cells[c] = { field.tag == 'c-label' and val:upper() or val, face, block.action(node, val) }
    end
  end
  if not narrow then
    for _, row in ipairs(rows) do
      for i = 1, #nodes do
        row.cells[i] = row.cells[i] or { '' }
      end
    end
  end
  self:grid(rows)
end

function View:figure(node, source, inherited)
  local f = self.frame
  local alt, labels, bars = block.figure(node)
  local action = block.action(node, alt) or inherited
  local graphic
  if self.options.graphics and #f.figures < 8 then
    local fraction = node.tag == 'svg' and 0.4 or 0.6
    local height = math.max(4, math.floor((self.options.height or 40) * fraction))
    graphic = require('compos.app_media').measure(node, f.width, height)
  end
  if graphic then
    graphic.line, graphic.col = #f.lines + 1, #f.pad
    f.figures[#f.figures + 1] = graphic
    for _ = 1, graphic.height do
      f:line({ { string.rep(' ', graphic.width) } })
      target(f, #f.lines, graphic.col, graphic.col + graphic.width, action)
    end
    self:record(graphic.line, source)
  end
  self:paragraph(alt, 'Dim', source, action)
  local peak, gutter = 1, 0
  for _, bar in ipairs(bars) do
    peak = math.max(peak, bar.height)
    gutter = math.max(gutter, text.width(bar.label) + text.width(bar.value) + 4)
  end
  for _, bar in ipairs(bars) do
    if graphic then
      labels[#labels + 1] = bar.label .. ' → ' .. bar.value
    else
      local w = math.max(0, math.min(30, f.width - gutter))
      local n = math.floor(w * bar.height / (peak * text.width('█')) + 0.5)
      self:put({
        { bar.label .. '  ', 'Dim' },
        { string.rep('█', n), bar.height == peak and 'Warn' or 'Cyan' },
        { '  ' .. bar.value, 'Title' },
      }, source, action)
    end
  end
  if #labels > 0 then
    self:paragraph(table.concat(labels, '  ·  '), 'Cyan', source, action)
  end
end

local headings = { ['c-headline'] = true, h1 = true, h2 = true, h3 = true, h4 = true }
local tables = { ['c-table'] = true, ['c-properties'] = true, ['c-list'] = true, table = true }
local buttons = { ['c-tabs'] = true, ['c-toolbar'] = true, ['c-chips'] = true }
local code = { code = true, pre = true, ['c-code'] = true, ['c-quote'] = true, kbd = true }

function View:draw(node, parent, inherited)
  if type(node) ~= 'table' then
    if type(node) == 'string' then
      self:paragraph(node, nil, parent)
    end
    return
  end
  local tag, children = node.tag, array(node.children)
  local source = line_of(node, parent)
  local value = block.value(node, self.raw)
  local action = block.action(node, value) or inherited
  if action and not action.anchor and value == '' and not inherited and #children > 0 then
    local label = block.label(node, self.raw)
    if label ~= '' then
      action.label = label
    end
  end
  local face = block.face(node.class)
  if buttons[tag] then
    self:buttons(children, source)
  elseif tag == 'c-action' or tag == 'c-tab' or tag == 'button' then
    self:buttons({ node }, source)
  elseif tables[tag] then
    self:table(children, source)
  elseif tag == 'c-stats' or tag == 'c-stat' then
    self:gap()
    self:stats(tag == 'c-stat' and { node } or children, source)
  elseif tag == 'svg' or tag == 'img' or tag == 'image' then
    self:figure(node, source, inherited)
  elseif tag == 'audio' or tag == 'video' then
    self:paragraph(tag .. '  ' .. block.string(node.file), 'Link', source, action)
  elseif tag == 'c-title' or headings[tag] then
    if tag ~= 'c-title' then
      self:gap()
    end
    local heading = tag == 'c-title' and 'Title' or 'Section'
    if #children > 0 then
      self:put(self:inline(node, heading), source, action)
    else
      self:paragraph(value, heading, source, action)
    end
  elseif block.has(node, 'c-keymap-row') or tag == 'c-keys-more' then
    local label, key, button = block.button(node, self.raw)
    self:put({ { key and (key .. '  ') or '', 'Accent' }, { label, 'Dim' } }, source, button)
  else
    if tag == 'c-callout' or tag == 'c-group' and #children > 0 then
      self:gap()
    end
    if tag == 'c-bullet' or tag == 'li' then
      value = '• ' .. value
    end
    if tag == 'c-label' then
      face = 'Warn'
    end
    if tag == 'c-badge' or tag == 'c-status' then
      face = block.badge(node.class)
    end
    if code[tag] or node.format == 'code' then
      face = 'Code'
    end
    if tag == 'c-meta' then
      face = 'Dim'
    end
    if action and action.url then
      face = 'Link'
      if value == '' and #children == 0 then
        value = action.url
      end
    end
    if value ~= '' then
      if #array(node.segs) > 0 and not node.content and not node.range and tag ~= 'c-bullet' then
        self:put(block.segments(node, face), source, action)
      else
        self:paragraph(value, face, source, action, node.format)
      end
    end
    -- A clickable card can contain its own images, controls and links.
    -- Keep the card click as the default only for unclaimed children.
    for i, child in ipairs(children) do
      local inherit = action and (not action.anchor or i == 1 and value == '')
      self:draw(child, source, inherit and action or nil)
    end
  end
end

local function ruler(line)
  local start = line:find('────', 1, true)
  if start and line:sub(start):gsub('─', '') == '' then
    return start
  end
end

-- Some Compos lists supply a fixed-width text table instead of cell
-- records. A space is padding only when it is blank at the same screen
-- column in *every* row, including the header and continuation lines.
-- Work in display cells so an ellipsis or CJK name cannot shift a column.
function View:compact_columns()
  local first = 1
  while first <= #self.lines and not self.indices[first] do
    first = first + 1
  end
  if first > 1 and self.lines[first - 1]:find('%S  +%S') then
    first = first - 1
  end
  local used, widest = {}, 0
  for i = first, #self.lines do
    local line = self.lines[i]
    if not ruler(line) then
      local col, byte = 0, 1
      for start, word in line:gmatch('()([^ ]+)') do
        local left = col + start - byte
        col, byte = left + text.width(word), start + #word
        for c = left + 1, col do
          used[c] = true
        end
      end
      widest = math.max(widest, col)
    end
  end
  if widest <= self.frame.width then
    return
  end
  local cut = { [0] = 0 }
  for padding = 2, 1, -1 do
    local gap = 0
    for c = 1, widest do
      gap = used[c] and 0 or gap + 1
      cut[c] = cut[c - 1] + ((gap == c or gap > padding) and 1 or 0)
    end
    if widest - cut[widest] <= self.frame.width then
      break
    end
  end
  for i = first, #self.lines do
    local line = self.lines[i]
    if not ruler(line) then
      local col = 0
      self.lines[i] = line:gsub('( *)([^ ]+)', function(space, word)
        local left = col + #space
        local keep = #space - (cut[left] - cut[col])
        col = left + text.width(word)
        return space:sub(1, keep) .. word
      end)
    end
  end
end

function View:plain()
  local listing = #array(self.snapshot.list) > 0
  if listing then
    for i, line in ipairs(self.lines) do
      self.lines[i] = text.clean(line):gsub(' +$', '')
    end
    self:compact_columns()
  end
  for i, line in ipairs(self.lines) do
    if i == #self.lines and line == '' and i > 1 then
      break
    end
    local face = listing and (i == 1 and 'Title' or not self.indices[i] and 'Section') or nil
    if listing then
      local start = ruler(line)
      if start then
        local label = line:sub(1, start - 1)
        local remaining = math.max(0, self.frame.width - text.width(label))
        line = label .. string.rep('─', math.floor(remaining / text.width('─')))
        face = start == 1 and 'Rule' or 'Accent'
      end
      if self.indices[i] and self.indices[i] == self.indices[i - 1] then
        face = 'Dim'
      end
    end
    local prefix = listing and self.indices[i] and not face and line:match('^%s*%S+%s%s+')
    if prefix then
      self:put(
        { { prefix, self.selected == self.indices[i] and 'Accent' or 'Cyan' }, { line:sub(#prefix + 1) } },
        i
      )
    else
      self:paragraph(line, face, i)
    end
  end
end

-- In block-mode lists, semantic rows refer to backing lines. Keep the
-- original text if we can't establish that every row has a real index.
function View:list(nodes)
  local items, heads = {}, {}
  for _, b in ipairs(nodes) do
    if b.tag == 'c-list' then
      vim.list_extend(items, array(b.children))
    elseif b.tag == 'c-headerline' then
      vim.list_extend(heads, array(b.children))
    end
  end
  if #items ~= #self.snapshot.list then
    return self:plain()
  end
  for i, row in ipairs(items) do
    if self.indices[line_of(row)] ~= i - 1 then
      return self:plain()
    end
  end
  if self.indices[1] == nil then
    self:paragraph(self.lines[1], 'Title', 1)
  end
  for _, head in ipairs(heads) do
    if block.has(head, 'lg-head') then
      table.insert(items, 1, head)
    elseif not self.lines[1]:find(block.label(head, self.raw), 1, true) then
      self:draw(head)
    end
  end
  self:table(items)
end

function View:footer(node)
  if block.has(node, 'c-keymap-row') or node.tag == 'c-keys-more' then
    local label, key = block.button(node, self.raw)
    if key then
      self:hint(key, label)
    end
  elseif node.click or #array(node.children) == 0 then
    self:draw(node)
  else
    for _, c in ipairs(node.children) do
      self:footer(c)
    end
  end
end

-- In addition to frame:paint(), expose both directions of the list map.
-- rows[index + 1] is the first display line; index[line] and offsets[line]
-- map from a wrapped display line back to the corresponding daemon record.
function M.render(snapshot, width, options)
  options = options or {}
  local f = text.frame(math.max(1, width), options.height or 40)
  f.actions, f.index, f.rows, f.offsets, f.figures = {}, {}, {}, {}, {}
  f.highlights = f.spans
  local self = setmetatable({
    frame = f,
    snapshot = snapshot,
    raw = block.string(snapshot.text),
    options = options,
    hints = {},
    keys = {},
  }, View)
  self.lines, self.offsets, self.indices, self.point, self.selected = source_map(snapshot)
  for _, node in ipairs(array(snapshot.header)) do
    self:draw(node)
  end
  local blocks = snapshot.render == false and {} or array(snapshot.blocks)
  local first = #f.lines + 1
  if #array(snapshot.list) > 0 then
    self:list(blocks)
  elseif snapshot.ro ~= false and #blocks > 0 and (not snapshot.render or snapshot.render == 'blocks') then
    for _, node in ipairs(blocks) do
      self:draw(node)
    end
  elseif snapshot.ro ~= false and snapshot.render then
    require('compos.app_document').show(self)
  else
    self:plain()
  end
  if #f.lines < first then
    f:line()
  end
  for _, node in ipairs(array(snapshot.footer)) do
    self:footer(node)
  end
  f.hints = self.hints
  f.cursor = self.selected and f.rows[self.selected + 1] or f.cursor or first
  return f
end

function M.hit(rendered, line, col)
  for _, action in ipairs(rendered.actions) do
    if action.line == line and col >= action.col and col < action.finish then
      return action
    end
  end
end

return M
