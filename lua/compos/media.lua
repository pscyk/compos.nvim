-- Multi-slot previews per Compos window. Only private, bounded PNG snapshots
-- reach image.nvim. ImageMagick receives local raster bytes on stdin, so a
-- filename can never select a coder, a different file or a remote source.
local api, uv = vim.api, vim.uv
local M = {}
local ns = api.nvim_create_namespace('compos.media')
local active = {}
local max_bytes = 16 * 1024 * 1024
local codecs = { png = 'png', jpg = 'jpeg', jpeg = 'jpeg' }
local signatures = { png = '\137PNG\r\n\26\n', jpeg = '\255\216\255' }

local function native()
  if uv.guess_handle(1) ~= 'tty' or #api.nvim_list_uis() == 0 or vim.env.TMUX or vim.env.STY then
    return
  end
  local terminal = (vim.env.TERM_PROGRAM or ''):lower()
  local term = (vim.env.TERM or ''):lower()
  local is_rex = terminal == 'rex' or vim.env.REX_BLOCK ~= nil or vim.env.REX_SESSION ~= nil
  local is_ghostty = terminal == 'ghostty' or term == 'xterm-ghostty'
  local is_kitty = terminal == 'kitty' or term == 'xterm-kitty' or vim.env.KITTY_WINDOW_ID ~= nil
  if not (is_rex or is_ghostty or is_kitty) then
    return
  end
  -- Ensure image.nvim loads even when lazy-loaded with ft = { 'markdown' }.
  if not package.loaded.image then
    local ok_lazy, lazy = pcall(require, 'lazy')
    if ok_lazy and type(lazy.load) == 'function' then
      pcall(lazy.load, { plugins = { 'image.nvim' } })
    end
  end
  local ok, image = pcall(require, 'image')
  if ok and image.from_file and (not image.is_enabled or image.is_enabled()) then
    return image
  end
end

function M.available()
  if vim.fn.executable('magick') ~= 1 then
    return false, 'Install ImageMagick 7 to preview images'
  end
  return true, native() and 'kitty' or 'blocks'
end

local function current(p)
  local slots = active[p.win]
  return slots
    and slots[p.slot] == p
    and api.nvim_win_is_valid(p.win)
    and api.nvim_win_get_tabpage(p.win) == api.nvim_get_current_tabpage()
    and api.nvim_win_get_buf(p.win) == p.buf
    and api.nvim_buf_get_changedtick(p.buf) == p.tick
end

local function buf_in_use(buf)
  for _, slots in pairs(active) do
    for _, p in pairs(slots) do
      if p.buf == buf then
        return true
      end
    end
  end
  return false
end

local function drop_placement(p)
  if p.job then
    pcall(p.job.kill, p.job, 15)
  end
  if p.image then
    pcall(p.image.clear, p.image)
  end
  if p.tmp then
    uv.fs_unlink(p.tmp)
  end
  if api.nvim_buf_is_valid(p.buf) then
    for _, id in ipairs(p.extmarks or {}) do
      pcall(api.nvim_buf_del_extmark, p.buf, ns, id)
    end
  end
  p.extmarks = nil
end

function M.clear(win, slot)
  local slots = active[win]
  if not slots then
    return
  end
  if slot ~= nil then
    local p = slots[slot]
    if not p then
      return
    end
    slots[slot] = nil
    if not next(slots) then
      active[win] = nil
    end
    drop_placement(p)
    return
  end
  active[win] = nil
  local bufs = {}
  for _, p in pairs(slots) do
    bufs[p.buf] = true
    drop_placement(p)
  end
  for buf in pairs(bufs) do
    if api.nvim_buf_is_valid(buf) and not buf_in_use(buf) then
      api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    end
  end
end

-- image.nvim evicts placements when a tab is hidden. Drop our matching
-- entry too, so returning to that tab schedules a real render.
local group = api.nvim_create_augroup('ComposMedia', { clear = true })
api.nvim_create_autocmd('WinClosed', {
  group = group,
  callback = function(ev)
    M.clear(tonumber(ev.match))
  end,
})
api.nvim_create_autocmd({ 'TabLeave', 'BufHidden' }, {
  group = group,
  callback = function(ev)
    local clear = {}
    for win, slots in pairs(active) do
      if ev.event == 'TabLeave' then
        clear[#clear + 1] = { win }
      else
        for slot, p in pairs(slots) do
          if p.buf == ev.buf then
            clear[#clear + 1] = { win, slot }
          end
        end
      end
    end
    for _, item in ipairs(clear) do
      M.clear(item[1], item[2])
    end
  end,
})

local function overlay(p, row, chunks)
  local id = api.nvim_buf_set_extmark(p.buf, ns, p.top - 1 + row, 0, {
    virt_text = chunks,
    virt_text_win_col = 0,
    priority = 120,
  })
  p.extmarks = p.extmarks or {}
  p.extmarks[#p.extmarks + 1] = id
end

local function fail(p)
  if current(p) then
    overlay(p, 0, { { '  Image preview unavailable', 'ComposMuted' } })
  end
end

-- Two pixels per cell. Stack separate foreground/background groups, bounded
-- by the 216-color RGB cube instead of allocating a group per pixel pair.
local function paint(p, bytes)
  if #bytes ~= p.w * p.h * 6 then
    return fail(p)
  end
  local colors = {}
  local function color(i, layer)
    local r, g, b = bytes:byte(i, i + 2)
    r, g, b = math.floor((r + 25) / 51), math.floor((g + 25) / 51), math.floor((b + 25) / 51)
    local index = 16 + 36 * r + 6 * g + b
    local key = 'ComposMedia' .. layer .. index
    if not colors[key] then
      api.nvim_set_hl(0, key, {
        [layer] = string.format('#%02x%02x%02x', r * 51, g * 51, b * 51),
        ['cterm' .. layer] = index,
        default = true,
      })
      colors[key] = true
    end
    return key
  end
  for y = 0, p.h - 1 do
    local chunks = {}
    for x = 0, p.w - 1 do
      local offset = (2 * y * p.w + x) * 3 + 1
      chunks[#chunks + 1] = { '▀', { color(offset, 'fg'), color(offset + p.w * 3, 'bg') } }
    end
    overlay(p, y, chunks)
  end
end

local function display(p, bytes)
  local image = native()
  if not image or not vim.startswith(bytes, signatures.png) then
    return false
  end
  local tmp = vim.fn.tempname() .. '.png'
  local fd = uv.fs_open(tmp, 'wx', 384)
  if not fd then
    return false
  end
  local written = uv.fs_write(fd, bytes, 0)
  uv.fs_close(fd)
  p.tmp = tmp
  if written ~= #bytes then
    return false
  end
  p.image = image.from_file(tmp, {
    window = p.win,
    buffer = p.buf,
    namespace = 'compos',
    x = 0,
    y = p.top - 1,
    width = p.w,
    height = p.h,
    overlap = p.h, -- let image.nvim crop when the anchor scrolls offscreen
    max_height_window_percentage = 100,
    -- image.nvim normally starts below the Markdown link it follows.
    render_offset_top = -1,
  })
  if not p.image then
    return false
  end
  p.image:render()
  return true
end

local function convert(p, input)
  if not current(p) then
    return
  end
  -- stylua: ignore
  local args = {
    'magick', '-limit', 'thread', '1', '-limit', 'width', '8192', '-limit', 'height', '8192',
    '-limit', 'memory', '192MiB', '-limit', 'map', '0', '-limit', 'disk', '0', '-limit', 'time', '6',
    p.codec .. ':-[0]', '-auto-orient', '-strip', '-colorspace', 'sRGB',
  }
  if p.backend == 'kitty' then
    vim.list_extend(args, { '-thumbnail', '2560x1800>', '-depth', '8', 'PNG32:-' })
  else
    local size = ('%dx%d'):format(p.w, p.h * 2)
    -- stylua: ignore
    vim.list_extend(args, {
      '-thumbnail', size, '-background', '#10171c', '-alpha', 'remove', '-alpha', 'off',
      '-gravity', 'center', '-extent', size, '-depth', '8', 'rgb:-',
    })
  end
  local ok, job = pcall(
    vim.system,
    args,
    { stdin = input, timeout = 8000 },
    vim.schedule_wrap(function(result)
      if not current(p) then
        return
      end
      p.job = nil
      if result.code ~= 0 or not result.stdout then
        return fail(p)
      end
      if p.backend == 'blocks' then
        return paint(p, result.stdout)
      end
      local shown, rendered = pcall(display, p, result.stdout)
      if not shown or not rendered then
        if p.image then
          pcall(p.image.clear, p.image)
          p.image = nil
        end
        if p.tmp then
          uv.fs_unlink(p.tmp)
          p.tmp = nil
        end
        p.backend = 'blocks'
        convert(p, input)
      end
    end)
  )
  if not ok then
    return fail(p)
  end
  p.job = job
end

-- The caller checks containment in the workspace. Require a canonical path
-- here too, since an intermediate directory may have become a symlink.
function M.check(path)
  if type(path) ~= 'string' or path:sub(1, 1) ~= '/' or path:find('[%c]') then
    return nil, 'Use an absolute local file'
  end
  local codec = codecs[(path:match('%.(%w+)$') or ''):lower()]
  if not codec then
    return nil, 'Preview supports PNG and JPEG'
  end
  local stat = uv.fs_lstat(path)
  if not stat or stat.type ~= 'file' or stat.size < 8 or stat.size > max_bytes then
    return nil, 'Preview requires a regular image up to 16 MiB'
  end
  if uv.fs_realpath(path) ~= path then
    return nil, 'Image path changed or contains a symbolic link'
  end
  return true, nil, stat, codec
end

local function read(p)
  if not current(p) then
    return
  end
  if not M.check(p.path) then
    return fail(p)
  end
  local flags = uv.constants.O_RDONLY + (uv.constants.O_NONBLOCK or 0) + (uv.constants.O_NOFOLLOW or 0)
  local fd = uv.fs_open(p.path, flags, 0)
  if not fd then
    return fail(p)
  end
  local info = uv.fs_fstat(fd)
  if
    not info
    or info.type ~= 'file'
    or info.dev ~= p.dev
    or info.ino ~= p.ino
    or info.size ~= p.size
    or uv.fs_realpath(p.path) ~= p.path
  then
    uv.fs_close(fd)
    return fail(p)
  end
  uv.fs_read(fd, p.size, 0, function(err, data)
    uv.fs_close(fd)
    vim.schedule(function()
      if err or not data or #data ~= p.size or not vim.startswith(data, signatures[p.codec]) then
        return fail(p)
      end
      convert(p, data)
    end)
  end)
end

-- Call after painting the buffer. Reserve height ordinary lines starting at
-- top (one-based). Multiple slots may coexist on one window without clobbering
-- each other. Repeated dashboard polls are inexpensive.
function M.show_slot(win, slot, buf, path, top, height, png)
  slot = slot == nil and 'primary' or slot
  if type(slot) ~= 'string' or slot == '' then
    return nil, 'Invalid image slot'
  end
  local function refuse(reason)
    M.clear(win, slot)
    return nil, reason
  end
  if
    type(win) ~= 'number'
    or win <= 0
    or not api.nvim_win_is_valid(win)
    or api.nvim_win_get_buf(win) ~= buf
    or api.nvim_win_get_tabpage(win) ~= api.nvim_get_current_tabpage()
  then
    return refuse('Preview window changed')
  end
  -- A document page or rendered graph is already a private PNG in memory. Keep
  -- it on the same bounded rendering path, without reopening any file.
  local stat, codec
  if png then
    if type(png) ~= 'string' or #png > max_bytes or not vim.startswith(png, signatures.png) then
      return refuse('Invalid page image')
    end
    codec = 'png'
  else
    local valid, reason
    valid, reason, stat, codec = M.check(path)
    if not valid then
      return refuse(reason)
    end
  end
  if type(top) ~= 'number' or top < 1 or top % 1 ~= 0 or type(height) ~= 'number' or height % 1 ~= 0 then
    return refuse('Invalid image position')
  end
  local width = api.nvim_win_get_width(win) - (vim.fn.getwininfo(win)[1].textoff or 0)
  local rows = math.min(height, api.nvim_win_get_height(win), api.nvim_buf_line_count(buf) - top + 1, 90)
  if width < 2 or rows < 1 then
    return refuse('Reserve space for the image')
  end
  local tick = api.nvim_buf_get_changedtick(buf)
  local source = png or { stat.dev, stat.ino, stat.size, stat.mtime.sec, stat.mtime.nsec }
  local key = { buf, path or '', tick, source, top, width, rows }
  local slots = active[win]
  if slots then
    for _, existing in pairs(slots) do
      if existing.buf ~= buf then
        M.clear(win)
        slots = nil
        break
      end
    end
  end
  local prev = slots and slots[slot]
  if prev and vim.deep_equal(prev.key, key) then
    return true, prev.backend
  end
  M.clear(win, slot)
  local ok, backend = M.available()
  if not ok then
    return nil, backend
  end
  local p = {
    win = win,
    slot = slot,
    buf = buf,
    tick = tick,
    path = path,
    codec = codec,
    dev = stat and stat.dev,
    ino = stat and stat.ino,
    size = stat and stat.size,
    top = top,
    w = math.min(width, 240),
    h = rows,
    key = key,
    backend = backend,
    extmarks = {},
  }
  active[win] = active[win] or {}
  active[win][slot] = p
  if png then
    convert(p, png)
  else
    -- Avoid decoding every row the cursor crossed during a fast motion.
    vim.defer_fn(function()
      read(p)
    end, 40)
  end
  return true, backend
end

function M.show(win, buf, path, top, height, png)
  return M.show_slot(win, 'primary', buf, path, top, height, png)
end

-- Synchronize a window's active placements to a list of { slot, path, top, height, png }.
-- Drops unused slots, keeps unchanged slots flicker-free, and uses M.show for the
-- single primary slot so callers/tests stubbing M.show continue to work.
function M.sync(win, buf, figures)
  if type(figures) ~= 'table' or #figures == 0 then
    M.clear(win)
    return true
  end
  local desired, ordered = {}, {}
  for i, fig in ipairs(figures) do
    if type(fig) == 'table' then
      local slot = (type(fig.slot) == 'string' and fig.slot ~= '') and fig.slot
        or (i == 1 and 'primary' or ('slot' .. i))
      if not desired[slot] then
        desired[slot] = true
        ordered[#ordered + 1] = {
          slot = slot,
          path = fig.path,
          top = fig.top,
          height = fig.height,
          png = fig.png,
        }
      end
    end
  end
  if #ordered == 0 then
    M.clear(win)
    return true
  end
  local existing = active[win]
  if existing then
    local stale = {}
    for slot, p in pairs(existing) do
      if not desired[slot] or p.buf ~= buf then
        stale[#stale + 1] = slot
      end
    end
    for _, slot in ipairs(stale) do
      M.clear(win, slot)
    end
  end
  if #ordered == 1 and ordered[1].slot == 'primary' then
    local f = ordered[1]
    return M.show(win, buf, f.path, f.top, f.height, f.png)
  end
  local all_ok, last_err = true, nil
  for _, f in ipairs(ordered) do
    local ok, err = M.show_slot(win, f.slot, buf, f.path, f.top, f.height, f.png)
    if not ok then
      all_ok, last_err = false, err
    end
  end
  return all_ok, last_err
end

return M
