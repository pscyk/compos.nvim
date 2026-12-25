-- Layout uses screen cells. Extmarks use byte offsets, even for CJK titles.
local api = vim.api
local M = {}
local ns = api.nvim_create_namespace('compos.view')

function M.clean(value)
  if type(value) ~= 'string' then
    return ''
  end
  return (value:gsub('[%c]', ' '))
end

function M.width(s)
  if not s:find('[^ -~]') then
    return #s
  end
  return vim.fn.strdisplaywidth(s)
end

-- Return a prefix without splitting a combining sequence.
local function prefix(s, limit)
  if limit <= 0 then
    return ''
  end
  if not s:find('[^ -~]') then
    return s:sub(1, limit)
  end
  local lo, hi = 0, math.min(limit, vim.fn.strchars(s, 1))
  while lo < hi do
    local n = math.ceil((lo + hi) / 2)
    if M.width(vim.fn.strcharpart(s, 0, n, 1)) > limit then
      hi = n - 1
    else
      lo = n
    end
  end
  return vim.fn.strcharpart(s, 0, lo, 1)
end

function M.fit(s, limit)
  if limit <= 0 then
    return ''
  end
  if #s <= limit or M.width(s) <= limit then
    return s
  end
  local marker = M.width('…') == 1 and '…' or '.'
  return prefix(s, limit - 1) .. marker
end

-- Both the workspace strip and the view row keep a contiguous range
-- around the current item, reserving cells for their own overflow controls.
function M.visible_tabs(widths, selected, width, extent)
  local first, last, used = selected, selected, widths[selected]
  while true do
    local left = first > 1 and used + widths[first - 1] + extent(first - 1, last) <= width
    local right = last < #widths and used + widths[last + 1] + extent(first, last + 1) <= width
    if right and (not left or last - selected <= selected - first) then
      last = last + 1
      used = used + widths[last]
    elseif left then
      first = first - 1
      used = used + widths[first]
    else
      break
    end
  end
  return first, last, used
end

local Frame = {}
Frame.__index = Frame
function M.frame(width, height)
  local pad = width >= 30 and '  ' or width >= 8 and ' ' or ''
  return setmetatable({
    width = width - 2 * #pad,
    height = height,
    pad = pad,
    lines = {},
    spans = {},
    entries = {},
  }, Frame)
end

-- Each run is text or { text, highlight suffix }. Trailing blanks aren't
-- needed to paint a full-width selection, line_hl_group handles that.
function Frame:line(runs, entry, active)
  local i, spans = #self.lines + 1, {}
  local line, remaining = self.pad, self.width
  for _, run in ipairs(runs or {}) do
    if remaining <= 0 then
      break
    end
    local colored = type(run) == 'table'
    local part = M.fit(M.clean(colored and run[1] or run), remaining)
    if colored and (run[2] or run.hl_group) and #part > 0 then
      spans[#spans + 1] = { #line, #line + #part, run.hl_group or 'Compos' .. run[2] }
    end
    remaining = remaining - M.width(part)
    line = line .. part
  end
  if active then
    spans.active = true
  end
  self.spans[i] = spans
  self.lines[i] = line == self.pad and '' or line
  if entry then
    entry.line = i
    self.entries[#self.entries + 1] = entry
  end
end

function Frame:rule()
  self:line({ { string.rep('─', math.floor(self.width / M.width('─'))), 'Rule' } })
end

-- Fixed-width left and right runs, with optional leading selection marker.
function Frame:pair(left, right, entry, active, lead)
  local w = self.width - M.width(lead and lead[1] or '')
  local r = right and M.clean(right[1]) or ''
  local rw = M.width(r)
  if rw > w - 5 then
    r, rw = '', 0
  end
  local l = M.fit(M.clean(left[1]), w - (rw > 0 and rw + 1 or 0))
  self:line({
    lead or '',
    { l, left[2] },
    string.rep(' ', rw > 0 and math.max(0, w - M.width(l) - rw) or 0),
    { r, right and right[2] },
  }, entry, active)
end

function Frame:wrap(input, hl, indent, marks)
  indent = M.fit(indent or '', math.max(0, self.width - 3))
  local max = self.width - M.width(indent)
  for _, raw in ipairs(vim.split(input, '\n', { plain = true })) do
    local line = M.clean(raw:gsub('\t', '  '))
    -- Tool output often contains large single-line JSON payloads. Read one
    -- bounded chunk at a time to avoid repeatedly scanning the entire tail.
    local start, mark = 1, 1
    local function emit(head)
      self:line({ indent, { head, hl } })
      if not marks then
        return
      end
      local row = #self.lines
      local offset = #self.pad + #indent
      local from, to = start - 1, start - 1 + #head
      while marks[mark] and marks[mark][2] <= from do
        mark = mark + 1
      end
      for j = mark, #marks do
        local m = marks[j]
        if m[1] >= to then
          break
        end
        local a = offset + math.max(0, m[1] - from)
        local b = offset + math.min(#head, m[2] - from)
        if b > a and b <= #self.lines[row] then
          table.insert(self.spans[row], { a, b, 'Compos' .. m[3], m[4] })
        end
      end
    end
    while #line - start + 1 > max do
      local chunk = line:sub(start, start + max * 8 + 31)
      if start + #chunk <= #line then
        chunk = chunk:gsub('[\194-\244][\128-\191]*$', '')
      end
      local head = prefix(chunk, max)
      if start + #head > #line then
        break
      end
      local stop = head:match('^.*()%s')
      if stop and stop > math.floor(#head / 3) then
        head = head:sub(1, stop - 1)
      end
      if head == '' then
        -- Even one wide glyph won't fit an exceptionally narrow split.
        head = vim.fn.strcharpart(chunk, 0, 1, 1)
      end
      emit(head)
      start = start + #head
      while line:byte(start) == 32 do
        start = start + 1
      end
    end
    emit(line:sub(start))
  end
end

-- Polls and cursor motions often change only one badge or append a few
-- transcript lines. Preserve the unchanged prefix and suffix, including marks.
local cache = {}
function Frame:paint(buf)
  local old = cache[buf]
  if not old then
    api.nvim_create_autocmd('BufWipeout', {
      buffer = buf,
      once = true,
      callback = function()
        cache[buf] = nil
      end,
    })
  end
  if old and api.nvim_buf_get_changedtick(buf) ~= old.tick then
    old = nil
  end
  local first, before, after = 0, old and #old.lines or api.nvim_buf_line_count(buf), #self.lines
  local function same(a, b)
    return old.lines[a] == self.lines[b] and vim.deep_equal(old.spans[a], self.spans[b])
  end
  if old then
    while first < math.min(before, after) and same(first + 1, first + 1) do
      first = first + 1
    end
    if first == before and first == after then
      return
    end
    while before > first and after > first and same(before, after) do
      before, after = before - 1, after - 1
    end
  end
  api.nvim_buf_clear_namespace(buf, ns, first, before)
  if not old or not vim.deep_equal(old.lines, self.lines) then
    local readonly = vim.bo[buf].readonly
    if readonly then
      vim.bo[buf].readonly = false
    end
    vim.bo[buf].modifiable = true
    local ok, why =
      pcall(api.nvim_buf_set_lines, buf, first, before, false, vim.list_slice(self.lines, first + 1, after))
    vim.bo[buf].modifiable = false
    if readonly then
      vim.bo[buf].readonly = true
    end
    if not ok then
      error(why)
    end
    vim.bo[buf].modified = false
  end
  for i = first + 1, after do
    local spans = self.spans[i]
    if spans.active then
      api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { line_hl_group = 'ComposActive', priority = 90 })
    end
    for _, span in ipairs(spans) do
      api.nvim_buf_set_extmark(buf, ns, i - 1, span[1], {
        end_col = span[2],
        hl_group = span[3],
        url = span[4],
        priority = span[4] and 120 or 110,
      })
    end
  end
  cache[buf] = { tick = api.nvim_buf_get_changedtick(buf), lines = self.lines, spans = self.spans }
end

return M
