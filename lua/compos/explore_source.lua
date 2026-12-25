-- Explore is a small, declarative Markdown document. Only the document is
-- read here. Media decoding and following a link are separate UI actions.
local uv = vim.uv
local designer = require('compos.designer')
local files = require('compos.files')
local markdown = require('compos.md_files')
local tasks = require('compos.tasks')
local text = require('compos.view_text')
local M = { max_bytes = 32768, max_items = 100 }

local function folder(path)
  return type(path) == 'string' and path:sub(1, 1) == '/' and not path:find('%c') and path or ''
end

-- A missing document has a suggested path for the editor. An existing
-- symlink or non-file must never turn into a create or overwrite request.
local function source(group)
  if type(group) ~= 'table' then
    return nil, 'Choose a workspace first.'
  end
  local fallback
  for _, root in ipairs(designer.roots({ dir = folder(group.dir), home = folder(group.home) })) do
    local directory = vim.fs.joinpath(root.dir, 'Dashboard')
    local path = vim.fs.joinpath(directory, 'explore.md')
    local dir, _, dir_err = uv.fs_lstat(directory)
    if (dir and dir.type ~= 'directory') or (not dir and dir_err ~= 'ENOENT') then
      return nil, 'Dashboard must be a workspace directory, without symlinks.'
    end
    if dir then
      local st, _, err = uv.fs_lstat(path)
      if st then
        if st.type ~= 'file' or files.resolve(root, path) ~= path then
          return nil, 'Dashboard/explore.md must be a regular workspace file.'
        end
        return { path = path, root = root, exists = true }
      elseif err ~= 'ENOENT' then
        return nil, 'Could not inspect Dashboard/explore.md.'
      end
    end
    fallback = fallback or { path = path, root = root }
  end
  if fallback then
    return fallback
  end
  return nil, 'This workspace needs a working folder.'
end

function M.path(group)
  local src, err = source(group)
  return src and src.path, err
end

local function encode(value)
  return (value:gsub('[^%w_.~-]', function(c)
    return ('%%%02X'):format(c:byte())
  end))
end

local function relative(path)
  path = vim.trim(path)
  return path ~= ''
    and not path:match('^[/~]')
    and not path:match('^%a[%w+.-]*:')
    and not path:find('[%c\\$]')
end

-- Let the same Markdown grammar handle fenced examples, inline code,
-- escaping and link ordering for both [[Page#Heading|Label]] and [Label](url).
local function wiki(raw)
  local page, alias = raw:match('^([^|]+)|(.+)$')
  local note, anchor = vim.trim(page or raw):match('^([^#]*)#?(.*)$')
  local label = vim.trim(alias or note:gsub('%.md$', ''))
  if not relative(note) or #note > 512 or label:find('[%c\\]') then
    return '[' .. label .. ']'
  end
  if not note:lower():match('%.md$') then
    note = note .. '.md'
  end
  local target = encode(note):gsub('%%2F', '/')
  return '[' .. label .. '](' .. target .. (anchor ~= '' and '#' .. encode(anchor) or '') .. ')'
end

-- Tree-sitter reads a nested label such as [Notes [v2]] as two
-- references. Escape the inner brackets before indexing the destination.
local function label_brackets(label)
  local body = label:sub(2, -2)
  if not body:find('[', 1, true) or body:find('\\', 1, true) or body:find('![', 1, true) then
    return label .. '('
  end
  return '[' .. body:gsub('([%[%]])', '\\%1') .. ']('
end

local function plain(s)
  local value = text.clean(s):gsub('!?(%b[])%b()', function(label)
    return label:sub(2, -2):gsub('\\([%[%]])', '%1')
  end)
  value = value:gsub('%*%*([^*]+)%*%*', '%1'):gsub('__([^_]+)__', '%1')
  return vim.trim(value:gsub('%*([^*]+)%*', '%1'):gsub('`([^`]+)`', '%1'):gsub('%s+', ' '))
end

-- Resource-only lines already have their own controls. Keep the link
-- label when the link forms part of a sentence.
local function description(raw)
  local rest = raw:gsub('!?%b[]%b()', ''):gsub('<https?://[^>]+>', ''):gsub('·', '')
  if not rest:find('[^%s|%-,]') then
    return ''
  end
  return plain(raw:gsub('!%b[]%b()', ''))
end

local function add(item, record, image)
  local records = image and item.images or item.links
  if #records >= (image and 8 or 24) then
    return
  end
  for _, prior in ipairs(records) do
    if prior.url == record.url and prior.path == record.path and prior.anchor == record.anchor then
      return
    end
  end
  records[#records + 1] = record
end

local function web(item, title, url)
  if #url <= 2048 and tasks.public_link(url) and not vim.uri_decode(vim.uri_decode(url)):find('%c') then
    add(item, { title = title, url = url })
    return true
  end
end

local function links(item, line, hits)
  for _, hit in ipairs(hits or {}) do
    local link, raw = hit.link, line:sub(hit.first + 1, hit.last)
    local title = text.fit(plain(link.title):gsub('\\([%[%]])', '%1'), 160)
    if link.url then
      -- Remote image syntax becomes a normal link. Never fetch it.
      web(item, title, link.url)
    elseif link.path then
      local raw_path = hit.destination
      if raw_path and relative(vim.uri_decode(raw_path)) then
        local anchor = raw_path:match('#([^#%s]+)$')
        anchor = anchor and vim.uri_decode(anchor)
        if raw:sub(1, 1) == '!' then
          if link.is_image and require('compos.media').check(link.path) then
            add(item, { title = title, path = link.path }, true)
          end
        elseif not anchor or not anchor:find('%c') then
          add(item, { title = title, path = link.path, anchor = anchor, line = link.line })
        end
      end
    end
  end
end

local function metadata(item, value)
  local key, arg = value:match('^([%a]+)%s*:%s*(.+)$')
  key = key and key:lower()
  if key == 'location' and not item.location then
    local lat, lon = arg:match('^([+-]?%d+%.?%d*)%s*,%s*([+-]?%d+%.?%d*)$')
    if
      lat
      and #lat <= 20
      and #lon <= 20
      and math.abs(tonumber(lat)) <= 90
      and math.abs(tonumber(lon)) <= 180
    then
      lat, lon = lat:gsub('^%+', ''), lon:gsub('^%+', '')
      item.location = { lat = tonumber(lat), lon = tonumber(lon) }
      web(item, 'Google Maps', 'https://www.google.com/maps/search/?api=1&query=' .. lat .. '%2C' .. lon)
      web(
        item,
        'OpenStreetMap',
        ('https://www.openstreetmap.org/?mlat=%s&mlon=%s#map=15/%s/%s'):format(lat, lon, lat, lon)
      )
      return true
    end
  elseif
    key == 'wikipedia'
    and not item.wikipedia
    and #arg <= 240
    and not arg:find('://', 1, true)
    and not arg:match('^%.+$')
  then
    local url = 'https://en.wikipedia.org/wiki/' .. encode(arg:gsub(' ', '_'))
    if web(item, 'Wikipedia', url) then
      item.wikipedia = arg
      return true
    end
  end
  return false
end

local function parse(group, src, body)
  if type(body) ~= 'string' or #body > M.max_bytes or body:find('[%z\1-\8\11\12\14-\31]') then
    return nil, 'Use a Markdown source of up to 32 KiB.'
  end
  body = body:gsub('\r\n', '\n'):gsub('^\239\187\191', ''):gsub('%[%[([^%[%]\r\n]+)%]%]', wiki)
  if #body > M.max_bytes then
    return nil, 'Expanded Markdown links exceed the 32 KiB limit.'
  end
  -- md_files resolves every local link before a view can cap its results.
  -- Bound work independently of byte size for inputs with many tiny links.
  local _, breaks = body:gsub('\n', '')
  local _, targets = body:gsub('%]%(', '')
  local _, autolinks = body:gsub('<https://', '')
  local line_count = breaks + (vim.endswith(body, '\n') and 0 or 1)
  if line_count > 2048 or targets + autolinks > 256 then
    return nil, 'Use at most 2,048 lines and 256 links or images in Explore.'
  end
  local _, brackets = body:gsub('%[', '')
  if brackets > 1024 then
    return nil, 'Too many brackets in the Explore document.'
  end
  body = body:gsub('(%b[])%(', label_brackets)
  if #body > M.max_bytes then
    return nil, 'Expanded labels exceed the 32 KiB limit.'
  end
  local ok, rows = pcall(markdown.index, src.root, src.path, body, { gallery = true })
  if not ok then
    return nil, 'Could not parse the Explore Markdown.'
  end
  local doc = { title = plain(group.name), summary = '', path = src.path, items = {} }
  local item, seen, paragraphs, previous, status = nil, {}, {}
  local function finish()
    if not item then
      doc.summary = table.concat(paragraphs, ' ')
    else
      if status or #paragraphs > 1 then
        item.subtitle = table.remove(paragraphs, 1) or ''
      end
      item.body = table.concat(paragraphs, '\n\n')
    end
    paragraphs, previous, status = {}, nil, nil
  end
  for i, line in ipairs(vim.split(body, '\n', { plain = true })) do
    local row = rows[i]
    if row and row.kind ~= 'code' then
      if row.kind == 'heading' and row.level == 1 and not item then
        doc.title = plain(row.section)
      elseif row.kind == 'section' and row.first == i then
        finish()
        local title = plain(row.section)
        if title == '' or #doc.items >= M.max_items then
          return nil, 'Give each ## item a title and use at most 100 items.'
        end
        local key = vim.fn.sha256(src.path .. '\n' .. title):sub(1, 20)
        seen[key] = (seen[key] or 0) + 1
        item = {
          id = 'explore:' .. key .. ':' .. seen[key],
          title = text.fit(title, 180),
          subtitle = '',
          line = i,
          images = {},
          links = {},
        }
        doc.items[#doc.items + 1] = item
        links(item, line, row.hits)
      else
        if item then
          links(item, line, row.hits)
        end
        local raw = vim.trim(line)
        local value = description(raw)
        local meta = item and raw:match('^%*?%*?%a+') and metadata(item, value)
        if value ~= '' and not meta then
          local emphasis = #paragraphs == 0 and raw:match('^%*%*') ~= nil
          if previous == row.first then
            paragraphs[#paragraphs] = paragraphs[#paragraphs] .. ' ' .. value
          else
            paragraphs[#paragraphs + 1] = value
          end
          if emphasis then
            status = true
          end
          previous = not emphasis and row.first or nil
        else
          previous = nil
        end
      end
    end
  end
  finish()
  if #doc.items == 0 then
    return nil, 'Add at least one ## item to Dashboard/explore.md.'
  end
  doc.title = doc.title ~= '' and text.fit(doc.title, 180) or 'Explore'
  return doc
end

function M.parse(group, path, body)
  local src, err = source(group)
  if not src or path ~= src.path then
    return nil, err or 'Choose Dashboard/explore.md inside the workspace.'
  end
  return parse(group, src, body)
end

function M.load(group)
  local src, err = source(group)
  if not src or not src.exists then
    return nil, err or 'Create Dashboard/explore.md to add items.'
  end
  local body, problem = designer.read_file(src.root, src.path, M.max_bytes)
  if not body then
    return nil, problem
  end
  return parse(group, src, body)
end

return M
