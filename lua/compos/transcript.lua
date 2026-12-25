-- Only typed tool blocks become disclosures. An example of a tool call
-- inside a user's code block is still just text.
local M = {}
local markdown = require('compos.chat_markdown')

local function gap(f)
  if f.lines[#f.lines] ~= '' then
    f:line()
  end
end

local function label(f, title, ink)
  gap(f)
  f:line({ { title, ink } })
end

local function prose(f, body, portable)
  local fence
  local lines = vim.split(body, '\n', { plain = true })
  local i = 1
  while i <= #lines do
    local line = lines[i]
    local last = not fence and line:match('^%s*|') and markdown.rows(f, lines, i)
    local marker = line:match('^%s*(```+)') or line:match('^%s*(~~~+)')
    local user = portable and line:match('^>>> you:%s*(.*)')
    if fence then
      if marker and marker:sub(1, #fence) == fence and line:match('^[%s`~]+$') then
        fence = nil
        f:line({ { line, 'Muted' } })
      else
        f:wrap(line, 'Code', '  ')
      end
    elseif last then
      i = last
    elseif marker then
      fence = marker
      f:line({ { line, 'Muted' } })
    elseif user or (portable and line == '### You') then
      label(f, 'YOU', 'Cyan')
      if user then
        f:wrap(user)
      end
    elseif portable and line == '### Assistant' then
      label(f, 'AGENT', 'Accent')
    elseif line:match('^#+%s') then
      markdown.line(f, (line:gsub('^#+%s+', '')), 'Title')
    elseif line:match('^%[error') then
      f:wrap(line, 'Error')
    elseif line:match('^▸') or line:match('^turn %d') then
      f:wrap(line, 'Muted')
    elseif line:match('^%s*%- %[[xX]%]') then
      f:wrap(line, 'Mint')
    elseif line:match('^https?://') then
      f:wrap(line, 'Link')
    else
      markdown.line(f, line)
    end
    i = i + 1
  end
end

function M.document(f, body)
  prose(f, body, false)
end

local function tool(f, p, opened)
  local state, ms = p[4], p[5]
  local done = state == 'done'
  local color = done and 'Mint' or state == 'failed' and 'Error' or 'Warn'
  local id = p[3]
  local available = type(id) == 'string' and (done or state == 'failed')
  local entry = available and { kind = 'tool', id = id } or nil
  local result = available and opened[id]
  local suffix = done and 'done' or state or 'tool'
  if type(ms) == 'number' then
    local elapsed = ms >= 1000 and ('%.1fs'):format(ms / 1000) or ms .. 'ms'
    suffix = done and elapsed or suffix .. ' · ' .. elapsed
  end
  f:pair(
    { p[2], 'Dim' },
    { suffix, color },
    entry,
    false,
    { result and '▾ ' or available and '▸ ' or '· ', color }
  )
  if result then
    f:wrap(result.text, result.error and 'Error' or 'Dim', '  │ ')
    entry.last = #f.lines
  end
end

-- Many agents do dozens of reads between two sentences. Group adjacent
-- successes only. Failed and in-flight calls must remain visible.
local function calls(f, parts, i, opened)
  local last = i
  while parts[last + 1] and parts[last + 1][1] == 'tool' and parts[last + 1][4] == 'done' do
    last = last + 1
  end
  if last > i and type(parts[i][3]) == 'string' then
    local key = parts[i][3]
    local latest = parts[last][2]
    local expanded = opened.calls[key]
    f:pair(
      { (last - i + 1) .. ' tool calls  ·  ' .. latest, 'Dim' },
      { 'done', 'Mint' },
      { kind = 'calls', id = key },
      false,
      { expanded and '▾ ' or '▸ ', 'Mint' }
    )
    if not expanded then
      return last
    end
  end
  for j = i, last do
    tool(f, parts[j], opened.results)
  end
  return last
end

-- Never ask a model to summarize on a view change. For chats without
-- native status blocks, label the excerpt as an excerpt, not a summary.
local function summary(f, chat)
  local stored, reply, prompted = false, nil, false
  local function show(kind, body)
    if body and body:find('%S') then
      label(f, kind, kind == 'YOU' and 'Cyan' or 'Accent')
      prose(f, vim.trim(body))
    end
  end
  if chat.parts then
    for _, p in ipairs(chat.parts) do
      local kind, body = p[1], p[2]
      if kind == 'status' then
        show('SUMMARY', body)
        stored = true
      elseif (kind == 'user' and not p[3]) or kind == 'queued' then
        label(f, kind == 'queued' and 'QUEUED' or 'YOU', 'Cyan')
        f:wrap((body:gsub('^\n>>> you: ', '')))
        prompted = true
        reply = nil
      elseif kind == 'question' or kind == 'permission' or kind == 'filed-question' then
        show(kind:upper():gsub('-', ' '), body)
      elseif kind == 'prose' and body:find('%S') then
        reply = body
      end
    end
  else
    -- The archive projection ends before the private serialized record.
    local role, lines, fence = nil, {}
    for _, line in ipairs(vim.split((chat.text or '') .. '\n### End', '\n', { plain = true })) do
      local marker = line:match('^%s*(```+)') or line:match('^%s*(~~~+)')
      if marker then
        fence = not fence
      end
      local next_role = not fence and line:match('^### (%a+)$')
      if next_role and vim.tbl_contains({ 'You', 'Assistant', 'Status', 'End' }, next_role) then
        local body = table.concat(lines, '\n')
        if role == 'You' then
          show('YOU', body)
          prompted = prompted or body:find('%S') ~= nil
        elseif role == 'Assistant' then
          reply = body
        elseif role == 'Status' then
          show('SUMMARY', body)
          stored = true
        end
        role, lines = next_role, {}
      else
        lines[#lines + 1] = line
      end
    end
  end
  if not stored then
    if chat.summary then
      show('SUMMARY', chat.summary)
    elseif reply then
      local clip =
        require('compos.view_text').fit(vim.trim(reply):gsub('%s+', ' '), math.max(96, f.width * 3))
      show('REPLY EXCERPT', clip)
    elseif not prompted then
      f:wrap('No saved summary yet. Switch to Info for the transcript.', 'Muted')
    end
  end
end

function M.render(f, chat, opened, level)
  if level == 'summary' then
    return summary(f, chat)
  end
  if not chat.parts then
    -- Archived .chat files end in an empty prompt.
    return prose(f, (chat.text:gsub('\n### You%s*$', '')), true)
  end
  opened = opened or { results = {}, calls = {}, notice = {}, thought = {} }
  local parts, i, previous = chat.parts, 1
  while i <= #parts do
    local p = parts[i]
    local kind, body = p[1], p[2]
    local first = #f.lines + 1
    if kind == 'tool' then
      if previous ~= 'tool' then
        gap(f)
      end
      if level ~= 'log' and p[4] == 'done' then
        i = calls(f, parts, i, opened)
      else
        tool(f, p, opened.results)
      end
    elseif kind == 'thought' then
      local chunks = { body }
      while parts[i + 1] and parts[i + 1][1] == 'thought' do
        i = i + 1
        chunks[#chunks + 1] = parts[i][2]
      end
      local full = vim.trim(table.concat(chunks))
      if full ~= '' then
        gap(f)
        local key = tostring(p[3] or first)
        local toggled = opened.thought and opened.thought[key]
        local expanded = level == 'log' and toggled ~= false or level ~= 'log' and toggled == true
        local preview = require('compos.view_text').fit(
          (full:match('^([^\n]*)') or full):gsub('%s+', ' '),
          math.max(20, f.width - 14)
        )
        local entry = { kind = 'thought', id = key }
        f:line({
          { expanded and '▾ ' or '▸ ', 'Muted' },
          { 'THOUGHT', 'Muted' },
          not expanded and { '  ' .. preview, 'Dim' } or nil,
        }, entry)
        if expanded then
          f:wrap(full, 'Dim', '  │ ')
          entry.last = #f.lines
        end
      end
    elseif kind == 'user' and p[3] then
      gap(f)
      local key = tostring(p[4])
      local expanded = opened.notice[key]
      local title = body:match('^%[[^%]]+%] ([^\n]*)') or body
      title = title:gsub('^You are assigned todo [^:]+: ', '')
      local notice = { kind = 'notice', id = key }
      f:line(
        { { expanded and '▾ ' or '▸ ', 'Violet' }, { p[3]:upper() .. '  ', 'Violet' }, { title, 'Dim' } },
        notice
      )
      if expanded then
        f:wrap(body, 'Dim', '  │ ')
        notice.last = #f.lines
      end
    elseif kind == 'user' or kind == 'queued' then
      label(f, kind == 'user' and 'YOU' or 'QUEUED', 'Cyan')
      f:wrap((body:gsub('^\n>>> you: ', '')))
    elseif kind == 'prose' then
      local chunks = { body }
      while parts[i + 1] and parts[i + 1][1] == 'prose' do
        i = i + 1
        chunks[#chunks + 1] = parts[i][2]
      end
      label(f, 'AGENT', 'Accent')
      prose(f, (table.concat(chunks):gsub('^\n+', ''):gsub('\n+$', '')))
    elseif kind == 'meta' then
      local info = vim.trim(body)
      f:wrap(info, info:match('^%[error') and 'Error' or 'Muted')
    else
      label(f, kind:upper():gsub('-', ' '), 'Warn')
      f:wrap(vim.trim(body))
    end
    -- The original byte offset anchors the same message when a resize
    -- changes the number of rendered rows above it.
    if kind ~= 'tool' and kind ~= 'thought' and not (kind == 'user' and p[3]) then
      local offset = (kind == 'user' or kind == 'queued') and p[4] or p[3]
      if type(offset) == 'number' then
        table.insert(f.entries, { kind = 'message', id = offset, line = first, last = #f.lines })
      end
    end
    previous = kind
    i = i + 1
  end
end
return M
