-- One browser viewport in a dedicated, read-only window. The controller owns
-- TabLeave/TabEnter and resize events. No placements survive a hidden tab.
local api, uv = vim.api, vim.uv
local media = require('compos.media')
local Screen = {}
Screen.__index = Screen

local function shown(s)
  return not s.closed
    and api.nvim_win_is_valid(s.win)
    and api.nvim_win_get_buf(s.win) == s.buf
    and api.nvim_win_get_tabpage(s.win) == api.nvim_get_current_tabpage()
end

local function round(v)
  return math.floor(v + 0.5)
end

-- Use the size already measured by image.nvim. Requiring its terminal utility
-- again under another module name also registers an extra resize handler.
local function geometry(win)
  local info = vim.fn.getwininfo(win)[1] or {}
  local cols = math.max(1, (info.width or 0) - (info.textoff or 0))
  local rows = math.max(1, info.height or 0) -- excludes the winbar
  local term = package.loaded['image/utils/term'] or package.loaded['image.utils.term']
  local size = term and term.get_size and term.get_size()
  local x, y = size and size.cell_width or 0, size and size.cell_height or 0
  if not (x >= 1 and x <= 128 and y >= 1 and y <= 256) then
    x, y = 8, 16
  end
  return cols, rows, x * cols, y * rows
end

function Screen:size()
  local _, _, w, h = geometry(self.win)
  local scale = math.min(math.max(1, 320 / w, 200 / h), 2560 / w, 1600 / h)
  return { width = math.max(320, round(w * scale)), height = math.max(200, round(h * scale)) }
end

function Screen:graphical()
  return not self.closed and self.graphics and media.native() ~= nil
end

local function content(s, key, lines, reset)
  if key == s.body then
    return
  end
  local bo = vim.bo[s.buf]
  local view = not reset and api.nvim_win_call(s.win, vim.fn.winsaveview) or {}
  local ro, mod = bo.readonly, bo.modifiable
  bo.readonly, bo.modifiable = false, true
  local ok, err = pcall(api.nvim_buf_set_lines, s.buf, 0, -1, false, lines)
  bo.modified, bo.modifiable, bo.readonly = false, mod, ro
  if not ok then
    error(err)
  end
  s.body = key
  -- Keep text navigation local, even if a newer browser snapshot arrives.
  api.nvim_win_call(s.win, function()
    if reset then
      view = { lnum = 1, col = 0, topline = 1, leftcol = 0 }
    end
    vim.fn.winrestview(view)
  end)
end

local function dispose(slot)
  if not slot then
    return
  end
  if slot.img then
    pcall(slot.img.clear, slot.img)
  end
  if slot.path then
    uv.fs_unlink(slot.path)
  end
end

local function cancel(s)
  if s.job then
    pcall(s.job.kill, s.job, 15)
  end
  s.job, s.latest = nil, nil
end

function Screen:clear()
  cancel(self)
  dispose(self.front)
  self.front = nil
end

function Screen:close()
  self.closed = true
  self:clear()
  self.body = nil
end

local function text(s, frame)
  s:clear()
  local body = type(frame.text) == 'string' and frame.text or ''
  if body == '' then
    body = 'No visible page text'
  end
  body = body:sub(1, 256 * 1024):gsub('\r\n?', '\n'):gsub('[%z\1-\8\11-\31\127]', '')
  if s.body ~= body then
    content(s, body, vim.split(body, '\n', { plain = true }))
  end
end

local function dimension(bytes, pos)
  local a, b, c, d = bytes:byte(pos, pos + 3)
  return ((a * 256 + b) * 256 + c) * 256 + d
end

local function decode(png)
  if type(png) ~= 'string' or #png > 4 * math.ceil(16 * 1024 * 1024 / 3) then
    return
  end
  local ok, bytes = pcall(vim.base64.decode, png)
  if
    not ok
    or type(bytes) ~= 'string'
    or #bytes < 45
    or not vim.startswith(bytes, '\137PNG\r\n\26\n\0\0\0\13IHDR')
    or not vim.endswith(bytes, '\0\0\0\0IEND\174B\96\130')
  then
    return
  end
  local w, h = dimension(bytes, 17), dimension(bytes, 21)
  if w < 1 or h < 1 or w > 5120 or h > 3200 then
    return
  end
  return bytes, w, h
end

local function place(s, frame, bytes, cols, rows, w, h)
  local image = media.native()
  if not image or not bytes then
    return text(s, frame)
  end
  if rows ~= s.body then
    local lines = {}
    for i = 1, rows do
      lines[i] = ''
    end
    content(s, rows, lines, true)
  end
  local side = s.front and 3 - s.front.side or 1
  local slot =
    { side = side, cols = cols, rows = rows, w = w, h = h, png = frame.png, path = media.png_file(bytes) }
  if not slot.path then
    return text(s, frame)
  end
  local ok = pcall(function()
    slot.img = assert(image.from_file(slot.path, {
      id = ('compos-live:%d:%d:%d'):format(s.win, s.buf, side),
      window = s.win,
      buffer = s.buf,
      namespace = 'compos-live',
      x = 0,
      y = 0,
      width = cols,
      height = rows,
      max_width_window_percentage = 100,
      max_height_window_percentage = 100,
      render_offset_top = -1,
      overlap = rows,
    }))
    -- Kitty retains image data after a placement is cleared. Reuse the two
    -- terminal IDs originally allocated to this screen by image.nvim.
    if slot.img.internal_id then
      s.ids[side] = s.ids[side] or slot.img.internal_id
      slot.img.internal_id = s.ids[side]
    end
    -- Ignore thumbnail caps on this placement only. image.nvim rounds the
    -- aspect-corrected column count up. Bias the measured height by a millionth
    -- of one pixel so 81.00000000000001 columns never trigger an 82-column
    -- transform and cache a copy of every frame.
    slot.img.ignore_global_max_size = true
    slot.img.image_width, slot.img.image_height = w, h + 1e-6
    slot.img:render()
  end)
  if not ok then
    dispose(slot)
    return text(s, frame)
  end
  -- Replace only after successful presentation. The old frame remains on
  -- screen while its replacement is prepared, including on Retina displays.
  dispose(s.front)
  s.front = slot
end

function Screen:paint(frame)
  if not shown(self) then
    return self:clear()
  end
  if not frame.png or not self:graphical() then
    return text(self, frame)
  end
  local cols, rows, w, h = geometry(self.win)
  local old = self.front
  if
    old
    and old.png == frame.png
    and old.cols == cols
    and old.rows == rows
    and old.w == w
    and old.h == h
    and old.img.is_rendered ~= false
  then
    cancel(self)
    return
  end
  if self.job then
    -- Never build a queue of screenshots during fast typing or scrolling.
    self.latest = frame
    return
  end
  local bytes, iw, ih = decode(frame.png)
  if not bytes or w > 5120 or h > 3200 then
    return text(self, frame)
  end
  if iw == round(w) and ih == round(h) then
    return place(self, frame, bytes, cols, rows, w, h)
  end
  -- Usually the browser renders at exactly the terminal's pixel dimensions.
  -- For a scaled viewport, bound the conversion to one cancellable process
  -- without creating image.nvim transform-cache entries on every frame.
  local target = ('%dx%d!'):format(round(w), round(h))
  local ok, job
  -- stylua: ignore
  local args = {
    'magick', '-limit', 'thread', '1', '-limit', 'memory', '384MiB',
    '-limit', 'map', '0', '-limit', 'disk', '0', 'png:-[0]', '-strip',
    '-scale', target, '-depth', '8', '-define', 'png:compression-level=1', 'PNG24:-',
  }
  ok, job = pcall(
    vim.system,
    args,
    { stdin = bytes, timeout = 5000 },
    vim.schedule_wrap(function(result)
      if self.job ~= job then
        return
      end
      local latest = self.latest
      self.job, self.latest = nil, nil
      if not shown(self) then
        return self:clear()
      end
      local new_cols, new_rows, new_w, new_h = geometry(self.win)
      if cols == new_cols and rows == new_rows and w == new_w and h == new_h then
        place(self, frame, result.code == 0 and result.stdout, cols, rows, w, h)
      end
      if latest then
        self:paint(latest)
      end
    end)
  )
  if not ok then
    return text(self, frame)
  end
  self.job = job
end

local function new(win, buf, opts)
  local bo = vim.bo[buf]
  bo.undolevels, bo.readonly, bo.modifiable = -1, true, false
  local s =
    setmetatable({ win = win, buf = buf, ids = {}, graphics = not opts or opts.graphics ~= false }, Screen)
  s:graphical() -- measure cells before the controller requests its initial viewport
  return s
end

return { new = new }
