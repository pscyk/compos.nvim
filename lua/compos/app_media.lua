-- Figures occupy reserved lines in ordinary app buffers. Local rasters and
-- rasterized shape trees share the existing image.nvim placement lifecycle.
local api, uv = vim.api, vim.uv
local media = require('compos.media')
local svg = require('compos.support.app_svg')
local text = require('compos.view_text')
local M = {}
local views = {}
local ns = api.nvim_create_namespace('compos.app_media')

function M.available()
  local ok, backend = media.available()
  return ok and backend == 'kitty'
end

local function file(path)
  if type(path) ~= 'string' or #path > 4096 or path:find('%c') then
    return
  end
  if path:match('^file:///[^/]') then
    local ok, value = pcall(vim.uri_to_fname, path)
    if not ok then
      return
    end
    path = value
  elseif path:sub(1, 2) == '~/' then
    path = uv.os_homedir() .. path:sub(2)
  end
  if path:match('^/[^/]') and media.check(path) then
    return path
  end
end

local function cell()
  local term = package.loaded['image/utils/term'] or package.loaded['image.utils.term']
  local cells = term and term.get_size and term.get_size()
  local w, h = cells and cells.cell_width or 0, cells and cells.cell_height or 0
  if w >= 1 and w <= 128 and h / w >= 0.5 and h / w <= 5 then
    return w, h / w
  end
  return 8, 2
end

function M.measure(block, cols, max_rows)
  local item, w, h, title = {}
  if block.tag == 'svg' then
    local compiled
    compiled, w, h, title = svg.compile(block)
    if not compiled then
      return
    end
    item.svg = block
  elseif block.tag == 'img' or block.tag == 'image' then
    local a = svg.attrs(block)
    item.path = file(block.file or block.path or block.src or a.src or a.path)
    if not item.path then
      return
    end
    w, h = tonumber(a.width or block.width), tonumber(a.height or block.height)
    if not (w and h and w > 0 and h > 0 and w <= 16384 and h <= 16384) then
      w, h = 16, 9
    end
    title = a.alt or a['aria-label'] or a.title or block.alt
  else
    return
  end
  item.alt = text.clean(title)
  if item.alt == '' then
    item.alt = item.path and vim.fs.basename(item.path) or 'Chart'
  end
  local _, aspect = cell()
  local width, rows = math.min(240, math.floor(cols)), math.min(90, math.floor(max_rows or 16))
  if width < 2 or rows < 1 then
    return
  end
  item.width = math.min(width, math.max(2, math.floor(rows * aspect * w / h)))
  item.height = math.min(rows, math.max(1, math.ceil(item.width / aspect * h / w)))
  return item
end

local function valid(win, buf)
  return api.nvim_win_is_valid(win)
    and api.nvim_win_get_buf(win) == buf
    and api.nvim_win_get_tabpage(win) == api.nvim_get_current_tabpage()
end

local function forget(s)
  if api.nvim_buf_is_valid(s.buf) then
    for _, f in ipairs(s.items) do
      if f.mark then
        pcall(api.nvim_buf_del_extmark, s.buf, ns, f.mark)
      end
    end
  end
end

local function cancel(s)
  if s.job then
    pcall(s.job.kill, s.job, 15)
  end
  s.job, s.drawing = nil, nil
end

function M.clear(win)
  local s = views[win]
  if not s then
    return
  end
  views[win] = nil
  cancel(s)
  forget(s)
  for _, f in ipairs(s.items) do
    media.clear(win, f.slot)
  end
end

-- MSVG selects ImageMagick's own parser. Only the static output of the
-- shape serializer travels on stdin. No app-supplied filenames or arguments.
-- stylua: ignore
local args = {
  'magick','-limit','thread','1','-limit','width','2048','-limit','height','2048',
  '-limit','memory','128MiB','-limit','map','0','-limit','disk','0','-limit','time','6',
  '-background','none',
}
for _, font in ipairs({
  '/System/Library/Fonts/Supplemental/Arial.ttf',
  '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
  '/usr/share/fonts/TTF/DejaVuSans.ttf',
  '/usr/share/fonts/truetype/liberation2/LiberationSans-Regular.ttf',
}) do
  if uv.fs_stat(font) then
    vim.list_extend(args, { '-font', font })
    break
  end
end
vim.list_extend(args, { 'MSVG:-', '-strip', '-depth', '8', 'PNG32:-' })

local function present(s)
  local ready, pending = {}
  for _, f in ipairs(s.items) do
    if f.path or f.chart.png then
      f.png = f.chart and f.chart.png
      ready[#ready + 1] = f
    elseif f.chart.failed then
      if not f.mark then
        f.mark = api.nvim_buf_set_extmark(s.buf, ns, f.top - 1, 0, {
          virt_text = { { text.fit(f.alt, f.width), 'ComposMuted' } },
          virt_text_win_col = f.col,
          strict = false,
        })
      end
    elseif not pending then
      pending = f.chart
    end
  end
  local ok, err = media.sync(s.win, s.buf, ready)
  -- A single job per pane, shared by all identical charts in that pane.
  if pending and not s.job then
    s.drawing = pending
    local function done(result)
      if views[s.win] ~= s or s.drawing ~= pending then
        return
      end
      s.drawing, s.job = nil, nil
      if not valid(s.win, s.buf) or api.nvim_buf_get_changedtick(s.buf) ~= s.tick or not M.available() then
        return M.clear(s.win)
      end
      local png = result.stdout
      if result.code == 0 and png and #png <= 5 * 1024 * 1024 and vim.startswith(png, '\137PNG\r\n\26\n') then
        pending.png = png
      else
        pending.failed = true
      end
      present(s)
    end
    local started, job =
      pcall(vim.system, args, { stdin = pending.xml, timeout = 8000 }, vim.schedule_wrap(done))
    if started then
      s.job = job
    else
      done({ code = 1 })
    end
  end
  return ok, err
end

function M.sync(win, buf, figures)
  local s = views[win]
  if not valid(win, buf) then
    if s and s.buf == buf then
      M.clear(win)
    end
    return false
  end
  if not figures or #figures == 0 or not M.available() then
    M.clear(win)
    return not figures or #figures == 0
  end
  if s and s.buf ~= buf then
    M.clear(win)
    s = nil
  end
  s = s or { win = win, buf = buf, items = {}, charts = {} }
  views[win] = s
  forget(s)
  s.items, s.tick = {}, api.nvim_buf_get_changedtick(buf)
  -- Cache only diagrams still in the current projection. A change in the
  -- visual shape invalidates the PNG, while a cursor or caption change does not.
  local charts = {}
  local cell_width = cell()
  for i = 1, math.min(#figures, 8) do
    local f = figures[i]
    local item = {
      slot = 'app:' .. i,
      top = f.line,
      col = f.col or 0,
      width = f.width,
      height = f.height,
      alt = text.clean(f.alt),
    }
    if f.svg then
      local xml = svg.compile(f.svg, cell_width * f.width)
      if xml then
        charts[xml] = charts[xml] or s.charts[xml] or { xml = xml }
        item.chart = charts[xml]
      end
    else
      item.path = file(f.path)
    end
    if not item.path and not item.chart then
      item.chart = { failed = true }
    end
    s.items[i] = item
  end
  s.charts = charts
  if s.drawing and not charts[s.drawing.xml] then
    cancel(s)
  end
  return present(s)
end

api.nvim_create_autocmd({ 'WinClosed', 'TabLeave', 'BufHidden', 'BufWipeout' }, {
  group = api.nvim_create_augroup('ComposAppMedia', { clear = true }),
  callback = function(ev)
    for win, s in pairs(views) do
      if
        ev.event == 'TabLeave'
        or (ev.event == 'WinClosed' and tonumber(ev.match) == win)
        or (ev.event:sub(1, 3) == 'Buf' and ev.buf == s.buf)
      then
        M.clear(win)
      end
    end
  end,
})

return M
