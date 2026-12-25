-- render-markdown decorates the original Markdown. The preview's byte
-- columns still match the input even when markers are concealed.
local M = {}
local tasks = require('compos.tasks')
local checklist = require('compos.checklist')
local dashboard = require('compos.dash_markdown')

-- Restrict injections to actual Markdown text. A fenced example can be
-- tagged "markdown" itself and must never supply clickable spans.
local injections = {
  markdown = '([(inline) (pipe_table_cell)] @injection.content (#set! injection.language "markdown_inline"))',
  markdown_inline = '',
}

local function blocks(root, source, lines)
  local query = vim.treesitter.query.parse(
    'markdown',
    [[
    [(atx_heading) (setext_heading) (paragraph) (pipe_table) (block_quote)
     (fenced_code_block) (indented_code_block)] @block
  ]]
  )
  local rows, headings = {}, {}
  local function add(kind, first, last, metadata)
    local row = metadata or {}
    row.kind, row.first, row.last = kind, first, last
    row.source, row.last_source = first, last
    row.section = headings[#headings] and headings[#headings].section
    for i = first, last do
      rows[i] = row
    end
    return row
  end

  for _, node in query:iter_captures(root, source) do
    local kind = node:type()
    local first, _, last = node:range()
    first = first + 1
    -- Captures are in document order. Keep Setext headings and block
    -- quotes intact instead of replacing them with their child paragraphs.
    if not rows[first] and first <= #lines then
      if kind == 'atx_heading' or kind == 'setext_heading' then
        local marker = node:named_child(kind == 'atx_heading' and 0 or 1)
        local level = tonumber(marker:type():match('_h(%d)'))
        local title = node:field('heading_content')[1]
        local value = title and vim.trim(vim.treesitter.get_node_text(title, source)):gsub('%s+', ' ') or ''
        if kind == 'atx_heading' then
          value = value:gsub(' #+$', '')
        end
        while #headings > 0 and headings[#headings].level >= level do
          table.remove(headings).last_source = first - 1
        end
        local heading = add(level == 2 and 'section' or 'heading', first, last, { level = level })
        heading.section, heading.last_source = value, #lines
        headings[#headings + 1] = heading
      elseif kind == 'pipe_table' then
        add('table', first, first + 1, { header = lines[first] }).last_source = last
        for i = first + 2, last do
          add('row', i, i, { header = lines[first] })
        end
      elseif kind == 'paragraph' then
        local p = node:parent()
        local item = p:type() == 'list_item' and p:start() == first - 1
        local marker = item and p:named_child(1)
        local checked = checklist.checked(lines[first])
        if checked ~= nil and marker and marker:type():match('^task_list_marker_') then
          local _, col = marker:start()
          add('check', first, last, { checked = checked, marker = col })
        else
          add(item and 'item' or 'text', first, last)
        end
      else
        add(kind == 'block_quote' and 'quote' or 'code', first, last)
      end
    end
  end
  return rows
end

local function target(node, source, group, dir, gallery)
  -- Files treats a linked image as one link. Explore also needs the
  -- enclosed image as a separate entry in its gallery.
  local parent = node:parent()
  while parent and parent:type() ~= 'inline' do
    if
      (parent:type() == 'inline_link' and not (gallery and node:type() == 'image'))
      or parent:type() == 'image'
    then
      return
    end
    parent = parent:parent()
  end
  local destination, label
  if node:type() == 'uri_autolink' then
    destination = vim.treesitter.get_node_text(node, source)
  else
    for child in node:iter_children() do
      local kind = child:type()
      if kind == 'link_destination' then
        destination = vim.treesitter.get_node_text(child, source)
      elseif kind == 'link_text' or kind == 'image_description' then
        label = vim.trim(vim.treesitter.get_node_text(child, source)):gsub('%s+', ' ')
      end
    end
  end
  if not destination or #destination > 2048 or destination:find('[%c]') then
    return
  end
  destination = destination:gsub('^<(.*)>$', '%1')
  local title = label and label ~= '' and label or destination
  if destination:match('^#.+') then
    local anchor = vim.uri_decode(destination:sub(2))
    if not anchor:find('[%c]') then
      return { title = title, anchor = anchor }
    end
  elseif tasks.public_link(destination) then
    return { title = title, url = destination }
  elseif not destination:match('^%a[%w+.-]*:') and not vim.startswith(destination, '//') then
    local path, image = dashboard.resolve_local_target(group, dir, destination)
    if path then
      return {
        title = title,
        path = path,
        line = tonumber(destination:match('#L([1-9]%d*)$') or ''),
        is_image = image,
      },
        destination
    end
  end
end

function M.index(group, path, body, opts)
  if type(body) ~= 'string' or type(path) ~= 'string' or #body > 32768 + 32 then
    return {}
  end
  local source =
    body:gsub('\r\n', '\n'):gsub('\n… Preview truncated\n?$', ''):gsub('^… Preview truncated\n?$', '')
  if #source > 32768 or not source:find('%S') or not vim.treesitter.language.add('markdown') then
    return {}
  end
  -- Always close the last physical line, including an unterminated EOF.
  if source:sub(-1) ~= '\n' then
    source = source .. '\n'
  end
  local lines = vim.split(source:sub(1, -2), '\n', { plain = true })
  local parser = vim.treesitter.get_string_parser(source, 'markdown', { injections = injections })
  -- Do not allocate inline trees for plain paragraphs, tables or task lists.
  local has_links = source:find('](', 1, true) or source:find('<https://', 1, true)
  local inline = has_links and vim.treesitter.language.add('markdown_inline') == true
  local tree = parser:parse(inline or false)[1]
  local rows = blocks(tree:root(), source, lines)
  if not inline then
    return rows
  end
  local dir = vim.fs.dirname(path)
  local query = vim.treesitter.query.parse('markdown_inline', '[(inline_link) (image) (uri_autolink)] @link')
  parser:for_each_tree(function(tree, language)
    if language:lang() ~= 'markdown_inline' then
      return
    end
    for _, node in query:iter_captures(tree:root(), source) do
      local link, destination = target(node, source, group, dir, opts and opts.gallery)
      if link then
        local start, col, finish, stop = node:range()
        for i = start, finish do
          local row = rows[i + 1]
          if row and row.kind ~= 'code' then
            if not row.hits then
              row = vim.tbl_extend('force', row, { hits = {} })
              rows[i + 1] = row
            end
            local first = i == start and col or 0
            local last = i == finish and stop or #lines[i + 1]
            row.hits[#row.hits + 1] = {
              first = first,
              last = last,
              link = link,
              destination = opts and opts.gallery and destination or nil,
              image_node = opts and opts.gallery and node:type() == 'image' or nil,
            }
            if node:type() == 'image' and row.kind == 'text' and first == 0 and last == #lines[i + 1] then
              row.kind = 'image'
            end
          end
        end
      end
    end
  end)
  return rows
end

return M
