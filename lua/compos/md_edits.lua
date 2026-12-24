-- Editing starts from an immutable source line. All disk writes, including
-- undo and redo, go through the same checked Markdown writer.
local api = vim.api
local context = require('compos.md_context')
local writer = require('compos.checklist')
local text = require('compos.view_text')
local keys = require('compos.md_keys')
local M = {}

local function live(s, doc)
  return s:active() and not s.resolving and context.active(s, doc.pane) == doc
end

local function refresh(s, doc)
  if doc.pane == 'board' then
    s:refresh_dashboard(true)
  else
    s.file.text = require('compos.files').preview(s.group, s.file)
  end
  s:draw(doc.pane)
end

function M.write(s, doc, change)
  if s.md_saving or s.writing or not live(s, doc) then
    return
  end
  local patch = doc.patch
  local item = context.at(doc)
  if change == 'replace' and not patch then
    return s:message('No edit to apply.' .. keys.hint(s.config, 'edit', 'edit this line'))
  elseif change == 'toggle' and (not item or item.checked == nil) then
    return
  end
  if patch and patch.conflict then
    return s:message('The source changed.' .. keys.review(s.config, true), true)
  end
  if patch and change == 'replace' and (not item or item.source ~= patch.source) then
    if not context.goto_row(doc, doc.first[patch.source]) then
      return s:message('The proposed change is hidden. Reveal the row before applying.', true)
    end
    return s:message('Review the highlighted edit.' .. keys.review(s.config))
  end
  if patch and change ~= 'replace' then
    return s:message('Review the pending edit.' .. keys.review(s.config, doc.patch.conflict))
  end
  local function valid()
    return live(s, doc) and doc.patch == patch
  end
  local function finished(err)
    s.md_saving = nil
    if not live(s, doc) then
      return
    end
    if err then
      return s:message(err, true)
    end
    doc.patch = nil
    doc.local_change = true
    s.error = nil
    refresh(s, doc)
    doc.local_change = nil
  end
  s.md_saving = true
  if change == 'toggle' then
    writer.toggle(s.group, doc.path, doc.text, item.source, valid, finished)
  elseif change == 'replace' then
    writer.replace(s.group, doc.path, doc.text, patch.source, patch.after, valid, finished)
  else
    writer[change](s.group, doc.path, valid, finished)
  end
end

-- Split at literal pipe delimiters, retaining exact surrounding whitespace.
-- A row with an escaped pipe is edited as source instead.
local function cells(line)
  if not line or line:find('\\|', 1, true) or not line:match('^%s*|.*|%s*$') then
    return
  end
  local list, left = {}, line:find('|', 1, true)
  while left do
    local right = line:find('|', left + 1, true)
    if not right then
      break
    end
    local content = line:sub(left + 1, right - 1)
    local value = vim.trim(content)
    local start = left + 1 + #content:match('^%s*')
    list[#list + 1] = { value = value, start = start, finish = start + #value }
    left = right
  end
  return list
end

local function column(s, doc, item, col, action, callback)
  local header = cells(item.header)
  if not header then
    return s:message('Use e to edit this table in the source file.')
  end
  for _, cell in ipairs(item.cells or {}) do
    if cell.first <= col and col < cell.last and header[cell.column] then
      return callback(cell.column, header[cell.column].value)
    end
  end
  local choices = {}
  for i, cell in ipairs(header) do
    choices[i] = { number = i, title = cell.value ~= '' and cell.value or 'Column ' .. i }
  end
  vim.ui.select(choices, {
    prompt = action .. ' column',
    format_item = function(c)
      return c.title
    end,
  }, function(choice)
    if choice and live(s, doc) then
      callback(choice.number, choice.title)
    end
  end)
end

function M.edit(s, doc, item, col)
  if not item or s.md_saving then
    return
  end
  if doc.patch then
    return s:message('Review the pending edit.' .. keys.review(s.config, doc.patch.conflict))
  end
  local before = doc.lines[item.source]
  if not before or #before > 4096 then
    return s:message('Use e to edit this long line in the source.')
  end
  local function input(label, cell)
    local default = cell and cell.value or before
    vim.ui.input({ prompt = 'Edit ' .. label .. '  ', default = default }, function(value)
      if value == nil or value == default or not live(s, doc) or doc.patch then
        return
      end
      if value:find('[\n\r%z]') or (cell and value:find('|', 1, true)) then
        return s:message('Use e to change the structure of the document.', true)
      end
      local after = cell and before:sub(1, cell.start - 1) .. value .. before:sub(cell.finish) or value
      doc.peek = nil
      doc.patch = {
        source = item.source,
        label = label,
        before = before,
        after = after,
        old_value = default,
        new_value = value,
      }
      context.goto_row(doc, doc.first[item.source])
      require('compos.md_display').update(s, doc)
    end)
  end
  if item.kind == 'row' then
    local row = cells(before)
    if not row then
      return s:message('Use e to edit this table in the source file.')
    end
    return column(s, doc, item, col, 'Edit', function(i, name)
      if row[i] then
        input(name .. '  ·  L' .. item.source, row[i])
      end
    end)
  end
  input('line ' .. item.source)
end

function M.table_view(s, doc, item, col, filter)
  if not item or not item.table_start or doc.pane ~= 'board' then
    return s:message('Move to a dashboard table first.')
  end
  if doc.patch then
    return s:message('Apply or discard the pending edit first.')
  end
  local state = s.md_table
  if not state or state.path ~= doc.path or state.line ~= item.table_start then
    state = { path = doc.path, line = item.table_start }
  else
    state = vim.deepcopy(state)
  end
  local function apply()
    s.md_table = state
    s:draw('board')
    if not doc.first[item.source] then
      context.goto_row(doc, doc.first[item.table_start])
    end
  end
  if filter then
    return vim.ui.input({ prompt = 'Filter rows  ', default = state.match or '' }, function(value)
      if not live(s, doc) or not value then
        return
      end
      state.match = vim.trim(value)
      if state.match == '' and not state.sort then
        s.md_table = nil
        return s:draw('board')
      end
      apply()
    end)
  end
  column(s, doc, item, col, 'Sort by', function(i, name)
    state.descending = state.sort == i and not state.descending
    state.sort, state.name = i, text.clean(name)
    apply()
  end)
end

return M
