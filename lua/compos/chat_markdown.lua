-- The dashboard is already wrapped into screen rows, so markdown plugins
-- tied to the buffer filetype cannot parse the original message. Parse
-- inline syntax before wrapping and project the highlights onto each row.
local M = {}

local function inline(line)
  local parser = vim.treesitter.get_string_parser(line, 'markdown_inline')
  local root = parser:parse()[1]:root()
  local offset, size, chunks, marks = 0, 0, {}, {}
  for node in root:iter_children() do
    local kind = node:type()
    local _, first, _, last = node:range()
    local value, face, url
    if kind == 'inline_link' then
      local title, dst = node:named_child(0), node:named_child(1)
      if title and dst and title:type() == 'link_text' and dst:type() == 'link_destination' then
        local target = vim.treesitter.get_node_text(dst, line)
        local host = target:match('^https?://([^/?#]+)')
        if host and host:match('^[%w%.%-]+$') and not target:find('[%s%c]') and #target <= 2048 then
          value = vim.treesitter.get_node_text(title, line) .. ' ↗ ' .. host
          face, url = 'Link', target
        end
      end
    elseif kind == 'strong_emphasis' or kind == 'emphasis' then
      local n = kind == 'strong_emphasis' and 2 or 1
      value, face = line:sub(first + n + 1, last - n), n == 2 and 'Title' or 'Violet'
    elseif kind == 'code_span' then
      local token = line:sub(first + 1, last):match('^`+')
      value, face = line:sub(first + #token + 1, last - #token), 'Code'
    end
    if value then
      chunks[#chunks + 1] = line:sub(offset + 1, first)
      size = size + first - offset
      marks[#marks + 1] = { size, size + #value, face, url }
      chunks[#chunks + 1] = value
      offset, size = last, size + #value
    end
  end
  chunks[#chunks + 1] = line:sub(offset + 1)
  return table.concat(chunks), marks
end

function M.line(f, line, face)
  if #line <= 8192 and line:find('[%*`%[_]') then
    local ok, text, marks = pcall(inline, (line:gsub('\t', '  ')))
    if ok then
      return f:wrap(text, face, nil, marks)
    end
  end
  f:wrap(line, face)
end

-- Stack cells below their row title. Fixed-width grid tables become
-- unreadable when a single URL is wider than the entire detail pane.
local function cells(line)
  local body = line and line:match('^%s*|(.*)|%s*$')
  if body and not body:find('\\|', 1, true) then
    return vim.split(body, '|', { plain = true, trimempty = false })
  end
end

function M.rows(f, lines, i)
  local header, divider = cells(lines[i]), cells(lines[i + 1])
  if not header or #header < 2 or not divider or #divider ~= #header then
    return
  end
  for _, part in ipairs(divider) do
    if not part:match('^%s*:?%-+:?%s*$') then
      return
    end
  end
  local start, row = i, cells(lines[i + 2])
  if not row or #row ~= #header then
    return
  end
  f:wrap(table.concat(vim.tbl_map(vim.trim, header), '   /   '), 'Section')
  i = i + 2
  while row and #row == #header do
    if i > start + 2 then
      f:line()
    end
    for j, cell in ipairs(row) do
      local prefix = (j > 1 and #header > 2) and vim.trim(header[j]) .. ' · ' or ''
      M.line(f, prefix .. vim.trim(cell), j == 1 and 'Title' or nil)
    end
    i = i + 1
    row = cells(lines[i])
  end
  return i - 1
end
return M
