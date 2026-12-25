-- Read-only document modes. The daemon supplies the bytes. No live page,
-- scripts, embedded players or terminal process run in the Neovim client.
local block = require('compos.app_blocks')
local media = require('compos.media')
local M = {}

local function directory(row)
  local path = block.string(row.path)
  local dir = path:sub(1, 1) == '/' and vim.fs.dirname(path) or row.directory
  if type(dir) == 'string' and dir:match('^/[^/]') and not dir:find('%c') then
    local root = dir:gsub('/+$', '')
    if vim.uv.fs_realpath(root) == root then
      return root
    end
  end
end

local function picture(view, path, alt, line, action)
  if path and media.check(path) then
    view:figure({ tag = 'img', file = path, alt = alt }, line, action)
  else
    view:paragraph(alt ~= '' and alt or 'Image unavailable', 'Dim', line, action)
  end
end

-- Share the Files parser and its link containment checks. In particular a
-- fenced example of image syntax never opens a local file.
local function markdown(view, dir)
  local path = block.string(view.snapshot.path)
  local ok, rows = pcall(require('compos.md_files').index, { dir = dir }, path, view.raw, { gallery = true })
  if not ok or not next(rows) then
    return view:plain()
  end
  for i, line in ipairs(view.lines) do
    local row = rows[i] or {}
    local heading = row.kind == 'heading' or row.kind == 'section'
    local face = heading and 'Title' or row.kind == 'code' and 'Code' or nil
    if row.hits then
      local start, runs, images = 0, {}, {}
      for _, hit in ipairs(row.hits) do
        local link = hit.link
        if hit.image_node and link.is_image then
          images[#images + 1] = link
        end
        if hit.first >= start then
          runs[#runs + 1] = { line:sub(start + 1, hit.first), face }
          if link.url then
            local title = link.title == link.url and link.url
              or link.title .. ' ↗ ' .. link.url:match('^https?://([^/?#]+)')
            runs[#runs + 1] = { title, 'Link', { label = title, url = link.url } }
          elseif not (hit.image_node and link.is_image) then
            runs[#runs + 1] = { line:sub(hit.first + 1, hit.last), face }
          end
          start = hit.last
        end
      end
      runs[#runs + 1] = { line:sub(start + 1), face }
      if vim.iter(runs):any(function(run)
        return run[1]:find('%S')
      end) then
        view:put(runs, i)
      end
      for _, link in ipairs(images) do
        picture(view, link.path, link.title, i)
      end
    elseif not heading or i == row.first then
      view:paragraph(
        heading and row.section or line,
        face,
        i,
        nil,
        row.kind == 'code' and 'code' or 'markdown'
      )
    end
  end
end

local entities = { amp = '&', quot = '"', apos = "'", lt = '<', gt = '>', nbsp = ' ' }
local function decode(value)
  return (
    value:gsub('&(#?[%w]+);', function(name)
      local n = tonumber(name:match('^#(%d+)$') or '') or tonumber(name:match('^#[xX](%x+)$') or '', 16)
      if n and n >= 32 and n <= 0x10ffff and not (n >= 0xd800 and n <= 0xdfff) then
        return vim.fn.nr2char(n)
      end
      return entities[name]
    end)
  )
end

local function attributes(node, text)
  local attrs = {}
  for child in node:iter_children() do
    if child:type() == 'attribute' then
      local key, value = child:named_child(0), child:named_child(1)
      if value and value:type() == 'quoted_attribute_value' then
        value = value:named_child(0)
      end
      if key then
        attrs[text(key):lower()] = value and decode(text(value)) or ''
      end
    end
  end
  return attrs
end

local containers = {}
for tag in
  ('p div section article header footer nav li tr br hr pre blockquote summary caption'):gmatch('%S+')
do
  containers[tag] = true
end
local omit = {
  head = true,
  script = true,
  style = true,
  template = true,
  iframe = true,
  object = true,
  input = true,
  textarea = true,
  select = true,
  button = true,
}

-- Walk the HTML syntax tree with all language injections disabled. Only
-- visible text, heading/list structure, explicit links and local images
-- have a native projection. Attribute strings are never evaluated.
local function html(view, dir)
  local source = view.raw
  local parser = vim.treesitter.get_string_parser(source, 'html', { injections = { html = '' } })
  local root = parser:parse(false)[1]:root()
  local function text(node)
    return vim.treesitter.get_node_text(node, source)
  end
  local runs, line, last = {}, nil, nil
  local function flush()
    if #runs > 0 then
      view:put(runs, line)
    end
    runs, line, last = {}, nil, nil
  end
  local function visit(node, face, action, depth)
    local kind = node:type()
    if depth > 64 then
      return
    end
    if kind == 'text' or kind == 'entity' then
      local row, _, start, _, _, stop = node:range(true)
      line = line or row + 1
      local value = decode(text(node)):gsub('%s+', ' ')
      if last and (source:sub(last + 1, last + 1):find('%s') or source:sub(start, start):find('%s')) then
        value = ' ' .. value
      end
      runs[#runs + 1] = { value, action and 'Link' or face, action }
      last = stop
      return
    end
    if kind ~= 'document' and kind ~= 'element' then
      return
    end
    local opener = kind == 'element' and node:named_child(0)
    local tagname = opener and opener:named_child(0)
    local tag = tagname and text(tagname):lower() or ''
    local attrs = opener and attributes(opener, text) or {}
    if omit[tag] or attrs.hidden or attrs['aria-hidden'] == 'true' then
      return
    end
    if tag == 'img' then
      flush()
      local path
      if dir and attrs.src and not attrs.src:match('^//') and not attrs.src:match('^%a[%w+.-]*:') then
        path = require('compos.dash_markdown').resolve_local_target({ dir = dir }, dir, attrs.src)
      end
      local url = block.url(attrs.src)
      picture(view, path, attrs.alt or '', node:start() + 1, action or (url and { url = url, label = url }))
      return
    end
    local heading = tag:match('^h[1-6]$')
    local separate = heading or containers[tag]
    if separate then
      flush()
    end
    if heading then
      view:gap()
      face = 'Title'
    elseif tag == 'a' and block.url(attrs.href) then
      action = { url = attrs.href, label = attrs.href }
    elseif tag == 'strong' or tag == 'b' or tag == 'th' then
      face = 'Title'
    elseif tag == 'code' or tag == 'pre' then
      face = 'Code'
    end
    if tag == 'li' then
      runs[#runs + 1] = { '• ', 'Dim' }
    end
    if (tag == 'td' or tag == 'th') and #runs > 0 then
      runs[#runs + 1] = { '   ' }
    end
    for child in node:iter_children() do
      visit(child, face, action, depth + 1)
    end
    if separate then
      flush()
    end
  end
  visit(root, nil, nil, 0)
  flush()
end

function M.show(view)
  local s = view.snapshot
  local mode, path = s.render, block.string(s.path)
  if (mode == 'file' or mode == 'image' or mode == 'html') and media.check(path) then
    view:figure({ tag = 'img', file = path, alt = vim.fs.basename(path) }, 1)
  elseif mode == 'file' or mode == 'image' then
    view:paragraph('Open this file in Compos to use its media viewer.', 'Dim', 1)
    if path ~= '' then
      view:paragraph(path, 'Code', 1)
    end
  elseif mode == 'markdown' then
    markdown(view, directory(s))
  elseif mode == 'html' then
    local first = #view.frame.lines
    if not pcall(html, view, directory(s)) or #view.frame.lines == first then
      view:paragraph('Open this document in Compos for its HTML view.', 'Dim', 1)
    end
  elseif mode == 'web' or mode == 'app' then
    view:paragraph('Open this interactive page in Compos.', 'Dim', 1)
    local url = block.url(s.web_url) or block.url(s.name) or block.url(vim.trim(view.raw))
    if url then
      view:paragraph(url, 'Link', 1, { url = url, label = url })
    end
  elseif mode == 'terminal' then
    view:paragraph('Terminal output only. Use Compos for interactive input.', 'Dim')
    if view.raw ~= '' then
      view:plain()
    end
  else
    view:plain()
  end
end

return M
