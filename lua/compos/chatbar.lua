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

function M.header(s, width)
  local c, level = s.chat, M.level(s)
  local short = width < 40
  local room = width - (short and 9 or 20)
  local status = text.clean(c.state)
  local turns = c.turns and (' · ' .. c.turns .. (c.turns == 1 and ' turn' or ' turns')) or ''
  if room < #status + #turns + 19 then
    turns = ''
  end
  if room < #status + 14 then
    status = ''
  end
  local ink = (status == 'blocked' or status == 'failed') and '%#ComposBarAlert#' or key
  local name = text.fit(title(c), math.max(0, room - text.width(turns) - #status - 5))
  local line = { value, ' ', literal(name), dim, turns, '%=', ink, literal(status), '  ' }
  for i, mode in ipairs(M.levels) do
    local label = short and mode:sub(1, 1) or mode
    table.insert(
      line,
      '%' .. i .. '@v:lua.ComposChatViewClick@' .. (level == mode and active or dim) .. ' ' .. label .. ' %X'
    )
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
  local model = c.model or (c.default_model and c.default_model .. ' (default)') or 'unreported'
  local lane = c.connector
  local remaining = width - 6
  local function field(label, data, color)
    if not data or data == '' then
      return
    end
    data = text.clean(data)
    local cells = text.width(label .. data) + 2
    if cells <= remaining then
      remaining = remaining - cells
      return dim .. ' ' .. label .. (color or value) .. literal(data) .. ' '
    end
  end
  -- Reserve space for the actual connector before optional fields.
  local llm = field('LLM ', model) or field('', text.fit(model, math.max(0, remaining - 2)))
  local connector = field('LANE ', lane, key) or field('', lane, key)
  local effort = field('', c.effort)
  local position
  if remaining >= 15 then
    position = dim .. ' L%l:C%v %P '
    remaining = remaining - 15
  end
  local bytes = c.bytes and field('', size(c.bytes))
  local path = c.cwd or (s.group and s.group.dir)
  local cwd
  if path and path ~= '' and remaining >= 15 then
    cwd = field('', text.fit(vim.fn.fnamemodify(path, ':~'), remaining - 2), dim)
  end
  return table.concat({
    active,
    ' CHAT ',
    value,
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
