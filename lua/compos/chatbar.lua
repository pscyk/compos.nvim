-- Window-local chat controls. User text in a status line must be literal,
-- especially percent signs in titles, paths and provider-supplied model IDs.
local text = require('compos.view_text')
local M = { levels = { 'summary', 'info', 'log' } }
local dim, value, key, active =
  '%#ComposStatusDim#', '%#ComposStatus#', '%#ComposStatusKey#', '%#ComposStatusActive#'

local function literal(s)
  return (text.clean(s):gsub('%%', '%%%%'))
end

local function preferences(s)
  s.chat_views = s.chat_views or {}
  local group = s.group.id
  s.chat_views[group] = s.chat_views[group] or {}
  return s.chat_views[group]
end

function M.level(s)
  if not s.chat or not s.group then
    return 'info'
  end
  return preferences(s)[s.chat.id] or 'info'
end

function M.choose(s, level)
  if not s:active() or not s.chat or not s.group then
    return
  end
  local old = M.level(s)
  if level == 'next' or level == 'prev' then
    local index = vim.fn.index(M.levels, old)
    level = M.levels[(index + (level == 'next' and 1 or -1)) % 3 + 1]
  end
  if old == level or not vim.tbl_contains(M.levels, level) then
    return
  end
  preferences(s)[s.chat.id] = level
  s:draw('detail')
end

local function title(c)
  local name = text.clean(c.title):gsub('^%*chat:.-:(%d+)%*$', 'Chat %1')
  return name == '' and 'Chat' or name
end

local function chat_index(s)
  local chats = s.chats
  if type(chats) ~= 'table' or #chats < 2 or not s.chat then
    return ''
  end
  for i, row in ipairs(chats) do
    if row.id == s.chat.id then
      return (' [%d/%d]'):format(i, #chats)
    end
  end
  return ''
end

function M.header(s, width)
  local c, level = s.chat, M.level(s)
  local short = width < 40
  local room = width - (short and 9 or 20)
  local pin = s.chat_pinned and (short and '★ ' or '★ ') or ''
  local pin_w = text.width(pin)
  local zoom_pill = s.zoom == 'detail' and width >= 46 and '%#ComposZoomPillActive# ZOOM·z %#ComposStatus#'
    or ''
  local zoom_w = zoom_pill ~= '' and (text.width(' ZOOM·z ') + 1) or 0
  local switcher = width >= 52 and chat_index(s) or ''
  local switcher_w = text.width(switcher)
  local status = text.clean(c.state)
  local turns = c.turns and (' · ' .. c.turns .. (c.turns == 1 and ' turn' or ' turns')) or ''
  local budget = room - pin_w - zoom_w - switcher_w
  if budget < #status + text.width(turns) + 16 then
    turns = ''
  end
  if budget < #status + 12 then
    status = ''
  end
  local ink = (status == 'blocked' or status == 'failed') and '%#ComposBarAlert#' or key
  local name = text.fit(title(c), math.max(0, budget - text.width(turns) - #status - 5))
  local line = {
    value,
    ' ',
    pin ~= '' and (key .. pin .. value) or '',
    literal(name),
    dim,
    literal(switcher),
    turns,
    '%=',
    ink,
    literal(status),
    '  ',
  }
  for i, mode in ipairs(M.levels) do
    local label = short and mode:sub(1, 1) or mode
    table.insert(
      line,
      '%' .. i .. '@v:lua.ComposChatViewClick@' .. (level == mode and active or dim) .. ' ' .. label .. ' %X'
    )
  end
  if zoom_pill ~= '' then
    table.insert(line, ' ' .. zoom_pill)
  end
  return table.concat(line)
end

local function size(bytes)
  if bytes < 1024 then
    return bytes .. ' B'
  end
  if bytes < 1048576 then
    return ('%.1f kB'):format(bytes / 1024)
  end
  return ('%.1f MB'):format(bytes / 1048576)
end

function M.footer(s, width)
  local c = s.chat
  local model = text.clean(c.model or (c.default_model and c.default_model .. ' (default)') or 'unreported')
  local lane = c.connector and text.clean(c.connector) or nil
  local remaining = width - 7
  local function field(label, data, color)
    if not data or data == '' then
      return
    end
    data = text.clean(data)
    local cells = text.width(label .. data) + 1
    if cells <= remaining then
      remaining = remaining - cells
      return dim .. label .. (color or value) .. literal(data) .. ' '
    end
  end
  -- Reserve space for the actual connector before optional fields.
  local llm = field('LLM ', model) or field('', text.fit(model, math.max(0, remaining - 1)))
  local connector = field('LANE ', lane, key) or field('', lane, key)
  local effort = field('', c.effort)
  local position
  if remaining >= 12 then
    position = dim .. 'L%l:C%v %P '
    remaining = remaining - 12
  end
  local bytes = c.bytes and field('', size(c.bytes))
  local path = c.cwd or (s.group and s.group.dir)
  local cwd
  if path and path ~= '' and remaining >= 14 then
    cwd = field('', text.fit(text.clean(vim.fn.fnamemodify(path, ':~')), remaining - 1), dim)
  end
  return table.concat({
    active,
    ' CHAT ',
    value,
    ' ',
    cwd or '',
    llm or '',
    effort or '',
    connector or '',
    value,
    '%=',
    bytes or '',
    position or '',
  })
end

return M
