-- Markdown operations are bound only inside the two document surfaces.
-- Text is a quote for a draft, never an instruction to execute on selection.
local api = vim.api
local context = require('compos.md_context')
local display = require('compos.md_display')
local edits = require('compos.md_edits')
local designer = require('compos.designer')
local files = require('compos.files')
local tasks = require('compos.tasks')
local text = require('compos.view_text')
local keys = require('compos.md_keys')
local M = {}

local function live(s, doc)
  return s:active() and not s.resolving and context.active(s, doc.pane) == doc
end

local function clean_title(line)
  return text.fit(
    vim.trim(
      text
        .clean(line)
        :gsub('^%s*#+%s+', '')
        :gsub('^%s*[-*+]%s+', '')
        :gsub('^%[[ xX]%]%s+', '')
        :gsub('%[([^%]]+)%]%([^)]*%)', '%1')
        :gsub('^%s*|%s*', '')
        :gsub('%s*|%s*$', '')
        :gsub('%s*|%s*', ' · ')
        :gsub('%*%*', '')
    ),
    110
  )
end

local function task(s, doc, selection)
  if doc.ambiguous[selection.source] then
    return s:message('This quote matches more than one row or task. Open Tasks to choose it.', true)
  end
  local linked = doc.task_map and doc.task_map[selection.source]
  if linked then
    return M.visit(s, doc, linked)
  end
  vim.ui.input(
    { prompt = 'New task · ' .. selection.ref .. '  ', default = clean_title(selection.raw) },
    function(value)
      if not value or vim.trim(value) == '' or not live(s, doc) then
        return
      end
      local args = {
        project = 'tasks',
        title = vim.trim(value),
        notes = 'From ' .. selection.ref .. '\n\n> ' .. selection.text:gsub('\n', '\n> '),
      }
      s:write(function(cb)
        tasks.create_task(doc.gid, args, cb)
      end, function(created)
        if not live(s, doc) then
          return
        end
        doc.task_map[selection.source] = created
        s.notice = 'Task created · ' .. created.title
        s:refresh(true)
      end)
    end
  )
end

-- Return from the linked record without losing a filtered view.
function M.visit(s, doc, linked, chat)
  local item = context.at(doc)
  local origin = {
    group = doc.gid,
    path = doc.path,
    source = item and item.source,
    pane = doc.pane,
    filter = s.filter,
    table_view = s.md_table,
  }
  local id = chat and chat.id or linked.id
  local dest = chat and 'Agents' or require('compos.jobs').bucket(linked, s.jobs)
  s:change_tab(dest, { kind = chat and 'chat' or 'task', id = id })
  if s.selected and s.selected.id == id then
    origin.target, origin.tab = id, dest
    s.md_return = origin
  end
end

function M.back(s)
  local a = s.md_return
  if not a then
    return false
  end
  s.md_return = nil
  if
    not s.group
    or s.group.id ~= a.group
    or s.tab ~= a.tab
    or not s.selected
    or s.selected.id ~= a.target
  then
    return false
  end
  if a.pane == 'detail' then
    s:change_tab('Files', { kind = 'file', id = a.path })
  else
    s:change_tab('Overview')
  end
  s.filter, s.md_table = a.filter, a.table_view
  s:render()
  local doc = context.active(s, a.pane)
  if doc and doc.path == a.path then
    require('compos.layout').focus(s, a.pane)
    context.goto_row(doc, doc.first[a.source])
  end
  return true
end

local function source_edit(s, doc, item)
  local root = designer.root_group(s.group, doc.path)
  if not root then
    return s:message('Source moved outside the workspace.', true)
  end
  local line = item and item.source or 1
  files.edit(root, { path = doc.path }, function(err, path)
    if not live(s, doc) then
      return
    end
    if err then
      return s:message(err, true)
    end
    files.tabedit(path, s)
    if api.nvim_buf_get_name(0) == path then
      api.nvim_win_set_cursor(0, { math.min(line, api.nvim_buf_line_count(0)), 0 })
      vim.cmd('normal! zvzz')
    end
  end)
end

local function label(link)
  return link.url or (link.path and vim.fn.fnamemodify(link.path, ':~')) or '#' .. (link.anchor or '')
end

function M.link(s, doc, item, col, local_only)
  local hits = context.links(doc, item)
  local link = context.hit(item, col)
  if local_only then
    hits = vim.tbl_filter(function(v)
      return v.path or v.anchor
    end, hits)
    if link and link.url then
      link = nil
    end
  end
  local function open(target)
    if live(s, doc) and target then
      require('compos.actions').open_md_link(s, target)
    end
  end
  if link or #hits == 1 then
    open(link or hits[1])
  elseif #hits > 1 then
    vim.ui.select(hits, {
      prompt = 'Open linked source',
      format_item = function(v)
        return v.title .. '  ' .. label(v)
      end,
    }, open)
  else
    return false
  end
  return true
end

local function peek(s, doc, item)
  if doc.peek then
    doc.peek = nil
    display.update(s, doc, true)
    return require('compos.layout').status(s, doc.pane)
  end
  local lines = {
    {
      doc.name .. ':' .. item.source .. '   ·' .. keys.hint(s.config, 'peek', 'close') .. '   e edit',
      'Cyan',
    },
  }
  local raw = doc.lines[item.source] or ''
  if item.header and item.kind == 'row' then
    local fields = {}
    for value in item.header:gmatch('|([^|]+)') do
      fields[#fields + 1] = vim.trim(value)
    end
    local n = 0
    for value in raw:gmatch('|([^|]+)') do
      n = n + 1
      if fields[n] and n <= 5 then
        lines[#lines + 1] =
          { fields[n] .. '   ' .. vim.trim(value):gsub('%[([^%]]+)%]%([^)]*%)', '%1'), 'Title' }
      end
    end
  else
    lines[#lines + 1] = { raw, 'Title' }
  end
  local links = context.links(doc, item)
  for _, link in ipairs(links) do
    if #lines >= 10 then
      break
    end
    local target = link.path and vim.fs.relpath(vim.fs.dirname(doc.path), link.path)
    target = target or (link.path and s.group.dir and vim.fs.relpath(s.group.dir, link.path)) or label(link)
    lines[#lines + 1] = { '↳ ' .. target .. (link.line and ('#L' .. link.line) or ''), 'Link' }
    if link.path and not link.is_image then
      local root = designer.root_group(s.group, link.path)
      local suffix = link.path:lower():match('%.(%w+)$') or ''
      if
        root and vim.tbl_contains({ 'md', 'markdown', 'txt', 'csv', 'lua', 'py', 'json', 'log' }, suffix)
      then
        local sample = files.preview(root, { path = link.path })
        local count = 0
        for i, line in ipairs(vim.split(sample, '\n', { plain = true })) do
          if i >= (link.line or 1) and line:find('%S') then
            lines[#lines + 1] = { '  ' .. line, 'Dim' }
            count = count + 1
          end
          if count >= 3 or #lines >= 10 then
            break
          end
        end
      end
    end
  end
  if #links == 0 then
    for i = item.source + 1, math.min(item.source + 5, item.last_source or item.source) do
      local line = doc.lines[i] or ''
      if line:find('%S') then
        lines[#lines + 1] = { line, 'Dim' }
      end
    end
  end
  doc.peek = { source = item.source, lines = lines }
  display.update(s, doc, true)
  require('compos.layout').status(s, doc.pane)
end

local function picker(s, doc, choices, name, callback)
  vim.ui.select(choices, {
    prompt = name,
    format_item = function(c)
      return c.label
    end,
  }, function(choice)
    if live(s, doc) and choice then
      callback(choice)
    end
  end)
end

local function outline(s, doc)
  local choices = {}
  for _, row in ipairs(doc.headings) do
    local h = doc.rows[row]
    local title = clean_title(doc.lines[h.source])
    choices[#choices + 1] = { row = row, label = string.format('%4d  %s', h.source, title) }
  end
  if #choices == 0 then
    return s:message('No visible headings.')
  end
  picker(s, doc, choices, 'Jump to heading', function(choice)
    context.goto_row(doc, choice.row)
  end)
end

local function choices(s, doc, item, col)
  local options = {}
  local function add(command, name, fixed)
    local key = fixed or keys.get(s.config, command) or ''
    local label = key .. string.rep(' ', math.max(2, 7 - text.width(key))) .. name
    options[#options + 1] = { label = label, command = command }
  end
  if doc.patch then
    if not doc.patch.conflict then
      add('apply', 'Apply edit to line ' .. doc.patch.source)
    end
    add('copy', 'Yank proposed line')
    add('discard', 'Discard edit')
  elseif item then
    if item.checked ~= nil then
      add('toggle', item.checked and 'Uncheck item' or 'Check item', 'Enter')
    end
    if #context.links(doc, item) > 0 then
      add('link', 'Open link')
    end
    add('ask', 'Ask about this ' .. (item.kind == 'row' and 'row' or 'passage'), 'i')
    add('task', doc.task_map[item.source] and 'Open linked task' or 'Create a task from this passage')
    if doc.task_map[item.source] then
      add('agent', 'Open or assign the linked agent')
    end
    add('peek', doc.peek and 'Close source peek' or 'Peek at source and related work')
    add('copy', 'Yank source Markdown')
    add('edit', item.kind == 'row' and 'Edit a table cell' or 'Edit this line')
    if item.table_start and doc.pane == 'board' then
      add('sort', 'Sort table by column')
      add('filter', 'Filter this table')
    end
  end
  add('outline', 'Jump to a heading')
  if #doc.unchecked > 0 then
    add('next', 'Next unchecked item')
  end
  add('source', 'Open the Markdown source', 'e')
  add('undo', 'Undo last Markdown change', 'u')
  add('redo', 'Redo Markdown change')
  picker(s, doc, options, doc.name .. (item and ' · L' .. item.source or ''), function(choice)
    M.run(s, doc, choice.command, item, col)
  end)
end

function M.run(s, doc, command, item, col, selection)
  if not live(s, doc) then
    return
  end
  if not item then
    item, col = context.at(doc)
  end
  if command == 'menu' then
    return choices(s, doc, item, col)
  end
  if command == 'source' then
    return source_edit(s, doc, item)
  end
  if command == 'outline' then
    return outline(s, doc)
  end
  if command == 'next' or command == 'previous' then
    if not context.jump(doc, doc.unchecked, command == 'next' and 1 or -1) then
      s:message('No visible unchecked items.')
    end
    return
  end
  if command == 'copy' and not doc.patch and item then
    local excerpt = context.capture(doc, item.first, item.first)
    if excerpt then
      vim.fn.setreg('"', excerpt.text)
      return s:message('Markdown copied to the unnamed register.')
    end
  end
  if command == 'copy' and doc.patch then
    vim.fn.setreg('"', doc.patch.after)
    return s:message('Proposed line copied to the unnamed register.')
  end
  if command == 'discard' then
    doc.peek, doc.patch = nil, nil
    display.update(s, doc, true)
    return require('compos.layout').status(s, doc.pane)
  end
  if command == 'apply' or command == 'undo' or command == 'redo' or command == 'toggle' then
    return edits.write(s, doc, command == 'apply' and 'replace' or command)
  end
  if not item then
    return s:message('Select a Markdown line.' .. keys.hint(s.config, 'outline', 'headings'))
  end
  if command == 'agent' then
    local t = doc.task_map[item.source]
    if not t then
      return s:message(
        'Create a task before assigning an agent.' .. keys.hint(s.config, 'task', 'create task')
      )
    end
    return require('compos.actions').assign(s, doc, item.source)
  end
  if command == 'edit' then
    return edits.edit(s, doc, item, col)
  end
  if command == 'sort' or command == 'filter' then
    return edits.table_view(s, doc, item, col, command == 'filter')
  end
  if command == 'peek' then
    return peek(s, doc, item)
  end
  if command == 'link' or command == 'file' then
    if not M.link(s, doc, item, col, command == 'file') then
      s:message('No matching link on this row.')
    end
    return
  end
  if command == 'ask' or command == 'task' then
    selection = selection or context.capture(doc, item.first, item.first)
    if not selection then
      return
    end
    if command == 'task' then
      return task(s, doc, selection)
    end
    selection.pane = doc.pane
    return require('compos.actions').ask_markdown(s, selection)
  end
end

return M
