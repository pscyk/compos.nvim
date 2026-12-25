-- The same document supplies the wide rail and the narrow item picker.
-- This module only reserves cells. The controller owns all image placements.
local text = require('compos.view_text')
local media = require('compos.media')
local M = {}

local function clean(value, fallback)
  local label = vim.trim(text.clean(value))
  return label ~= '' and label or fallback or ''
end

local function position(i, n)
  return ('%02d / %02d'):format(i, n)
end

local function action(item, kind, i, label)
  return {
    kind = 'explore_' .. kind,
    id = kind == 'item' and item.id or ('%s/%s/%d'):format(item.id, kind, i),
    item_id = item.id,
    index = i,
    label = label,
    source_line = item.line,
  }
end

local function empty(f, state)
  f:line({ { 'Explore', 'Accent' } })
  f:rule()
  f:wrap(
    state.error or 'Build a collection of places, projects or research notes.',
    state.error and 'Warn' or 'Dim'
  )
  f:line()
  f:line({ { 'i  /  gD  ', 'Mint' }, { 'Draft a plan', 'Title' } })
  f:line({ { 'e         ', 'Mint' }, { 'Edit or create the source', 'Title' } })
end

local function selection(s)
  local state = s.explore or {}
  local items = state.doc and state.doc.items or {}
  local index = math.max(1, math.min(#items, state.index or 1))
  return state, items, index
end

function M.list(f, s)
  local state, items, index = selection(s)
  if #items == 0 then
    return empty(f, state)
  end
  local doc = state.doc
  f:pair({ clean(doc.title, 'Explore'), 'Title' }, f.width >= 23 and { position(index, #items), 'Mint' })
  f:rule()
  local summary = clean(doc.summary)
  if summary ~= '' then
    f:wrap(text.fit(summary, f.width * 3), 'Dim')
    f:line()
  end
  local generous = f.height - #f.lines >= #items * 2
  for i, item in ipairs(items) do
    local title = clean(item.title, 'Untitled')
    local selected = i == index
    local number = (' %02d '):format(i)
    local entry = action(item, 'item', i, title)
    f:line({
      { number, selected and 'Accent' or 'Muted' },
      ' ',
      { title, selected and 'Title' or 'Dim' },
    }, entry, selected)
    local subtitle = clean(item.subtitle)
    if subtitle ~= '' and (selected or generous) and f.width >= 14 then
      f:line({ string.rep(' ', #number + 1), { subtitle, selected and 'Dim' or 'Muted' } }, nil, selected)
      entry.last = #f.lines
    end
  end
  if #f.lines + 2 <= f.height then
    f:line()
    f:line({ { 'j/k ', 'Mint' }, { 'pick   ', 'Muted' }, { 'Enter ', 'Mint' }, { 'open', 'Muted' } })
  end
end

local function photo_title(image, index)
  return clean(image.title, image.path and vim.fs.basename(image.path) or 'Photo ' .. index)
end

local function reserve(f, height)
  -- image.nvim uses screenpos(), which clamps a blank row to column zero.
  -- Reserve ASCII cells through every thumbnail's horizontal origin.
  local blank = string.rep(' ', f.width)
  for _ = 1, height do
    f:line({ blank })
  end
end

local function figure(f, slot, path, height, col, width)
  local image = { slot = slot, path = path, top = #f.lines + 1, height = height, col = col, width = width }
  f.figures = f.figures or {}
  f.figures[#f.figures + 1] = image
  f.figure = f.figure or image
end

local function strip(f, item, selected, count, height)
  local images = item.images
  local first = math.max(1, math.min(selected - math.floor(count / 2), #images - count + 1))
  local width = math.floor((f.width + 1) / count) - 1
  local runs, bytes = {}, #f.pad
  for tile = 1, count do
    local i = first + tile - 1
    local image = images[i]
    local col = #f.pad + (tile - 1) * (width + 1)
    local title = photo_title(image, i)
    local ok = media.check(image.path)
    if ok then
      figure(f, 'explore-thumb-' .. i, image.path, height, col, width)
    end
    local number = (' %02d '):format(i)
    local label = text.fit(ok and title or 'Missing', width - #number - 1)
    local caption = ' ' .. label .. string.rep(' ', width - #number - 1 - text.width(label))
    runs[#runs + 1] = { number, i == selected and 'BadgeMint' or 'ZoomPill' }
    runs[#runs + 1] = { caption, i == selected and 'Title' or ok and 'Dim' or 'Warn' }
    if tile < count then
      runs[#runs + 1] = ' '
    end

    -- Several actions share a caption row. Mouse x uses cells, Vim uses bytes.
    local e = action(item, 'photo', i, title)
    e.thumbnail, e.path = true, image.path
    e.top, e.height, e.col, e.width = #f.lines + 1, height, col, width
    e.line, e.first, e.last = e.top + height, bytes, bytes + #number + #caption
    f.entries[#f.entries + 1] = e
    bytes = e.last + 1
  end
  reserve(f, height)
  f:line(runs)
end

local function gallery(f, item, photo)
  local images = item.images or {}
  if #images == 0 then
    f:line({ { 'No photo  ', 'Muted' }, { 'e ', 'Mint' }, { 'add a local PNG or JPEG', 'Dim' } })
    return
  end
  local i = math.max(1, math.min(#images, photo or 1))
  local image, room = images[i], f.height - #f.lines
  local available, reason = media.available()
  local count = math.min(#images, 6, math.floor((f.width + 1) / 17))
  local thumbs = available and count >= 2 and room >= 16 and math.min(6, math.max(3, math.floor(room / 6)))
    or 0
  -- Leave room for the caption, primary actions and the first line of notes.
  local height = math.min(math.floor(f.height * 0.45 + 0.5), room - thumbs - 6, 90)
  local label = photo_title(image, i)
  local entry = action(item, 'photo', i, label)
  entry.id, entry.path, entry.hero = entry.id .. '/hero', image.path, true
  if not available then
    f:wrap(clean(reason, 'Image preview unavailable'), 'Warn')
  elseif not media.check(image.path) then
    f:line({ { 'Photo unavailable  ', 'Warn' }, { 'e ', 'Mint' }, { 'check the local file', 'Dim' } })
  elseif height >= 3 and f.width >= 12 then
    entry.top, entry.height, entry.col, entry.width = #f.lines + 1, height, #f.pad, f.width
    figure(f, 'explore-hero', image.path, height, #f.pad, f.width)
    reserve(f, height)
  elseif f.width >= 12 then
    f:line({ { 'Enlarge the pane for a photo preview.', 'Muted' } })
  end
  local hint = #images > 1 and f.width >= 36 and '[f ]f   ' or ''
  f:pair({ label, 'Dim' }, { hint .. position(i, #images), 'Mint' }, entry)
  if thumbs > 0 then
    strip(f, item, i, count, thumbs)
  end
end

local function links(f, item)
  local actions = item.links or {}
  local hint = #actions > 0 and (f.width >= 54 and 'Enter open   gx links   ' or 'gx links   ') or ''
  f:line()
  f:pair({ #actions > 0 and 'RESOURCES' or 'NOTES', 'Section' }, { hint .. 'i ask   e edit', 'Muted' })
  for i, link in ipairs(actions) do
    local target = link.url and link.url:match('^https?://([^/?#]+)') or 'Local file'
    local label = clean(link.title, link.path and vim.fs.basename(link.path) or target)
    local entry = action(item, 'link', i, label)
    entry.url, entry.path, entry.anchor = link.url, link.path, link.anchor
    local lead = link.url and '↗ ' or '› '
    -- Reserve the real host before fitting an untrusted link label.
    if link.url and text.width(target .. lead) + 5 > f.width then
      f:line({ { target, 'Link' } }, entry)
    else
      local tail = (link.url or f.width >= 36) and { target, 'Muted' }
      f:pair({ label, 'Link' }, tail, entry, false, { lead, 'Cyan' })
    end
  end
end

function M.detail(f, s)
  local state, items, index = selection(s)
  local item = items[index]
  if not item then
    return empty(f, state)
  end
  if state.error then
    f:wrap(state.error, 'Warn')
  end
  local title = clean(item.title, 'Untitled')
  local count = position(index, #items)
  if text.width(title .. count) + 2 <= f.width then
    f:pair({ title, 'Title' }, { count, 'Accent' })
  else
    f:wrap(title, 'Title')
  end
  local subtitle, place = clean(item.subtitle), item.location
  if subtitle ~= '' or place then
    local coords = place and ('%.4f, %.4f'):format(place.lat, place.lon)
    if text.width(subtitle .. (coords or '')) + 1 > f.width then
      f:wrap(subtitle, 'Dim')
      if coords and f.width >= #coords then
        f:line({ { coords, 'Muted' } })
      end
    else
      f:pair({ subtitle, 'Dim' }, coords and { coords, 'Muted' })
    end
  end
  f:rule()
  gallery(f, item, state.photo)
  links(f, item)
  if clean(item.body) ~= '' then
    if item.links and #item.links > 0 then
      f:line()
    end
    f:wrap(item.body)
  end
end

return M
