-- Synthetic screenshots, no terminal writes or browser sessions.
local api, uv = vim.api, vim.uv
local screens = require('compos.live_screen')
local media = require('compos.media')
local win = api.nvim_get_current_win()
local buf = api.nvim_create_buf(false, true)
api.nvim_win_set_buf(win, buf)
local info = vim.fn.getwininfo(win)[1]
local screen = screens.new(win, buf)
assert(not screen:graphical())
assert(screen:size().width == info.width * 8 and screen:size().height == info.height * 16)
local function body()
  return api.nvim_buf_get_lines(buf, 0, -1, false)
end
local function locked()
  assert(vim.bo[buf].readonly and not vim.bo[buf].modifiable and not vim.bo[buf].modified)
  assert(not pcall(api.nvim_buf_set_lines, buf, 0, -1, false, { 'overwrite' }))
end
locked()
local red =
  'iVBORw0KGgoAAAANSUhEUgAAAoAAAAFgAQMAAAARr1p/AAAAA1BMVEX/AAAZ4gk3AAAAMklEQVR42u3BMQEAAADCoPVPbQwfoAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAOBvb2AAAdIANWAAAAAASUVORK5CYII='
local blue =
  'iVBORw0KGgoAAAANSUhEUgAAAoAAAAFgAQMAAAARr1p/AAAAA1BMVEUAAP+KeNJXAAAAMklEQVR42u3BMQEAAADCoPVPbQwfoAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAOBvb2AAAdIANWAAAAAASUVORK5CYII='
local small = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABAQAAAAA3bvkkAAAACklEQVQI12NgAAAAAgAB4iG8MwAAAABJRU5ErkJggg=='
local a = { png = red, text = 'Packages\r\nGoogle\tinstalled\n履歴', width = 640, height = 352 }
local b = { png = blue, text = 'Available', width = 640, height = 352 }
local tiny = { png = small, text = 'Smaller', width = 1, height = 1 }
screen:paint(a)
assert(vim.deep_equal(body(), { 'Packages', 'Google\tinstalled', '履歴' }))
local tick = api.nvim_buf_get_changedtick(buf)
api.nvim_win_set_cursor(win, { 2, 3 })
screen:paint(a)
assert(tick == api.nvim_buf_get_changedtick(buf))
screen:paint({ text = 'Packages\nGoogle\tloaded\n履歴' })
assert(vim.deep_equal(api.nvim_win_get_cursor(win), { 2, 3 }))
locked()

-- The physical dimensions include fractional cell sizes, but the browser
-- takes integer logical pixels. Ignore the gutter and winbar in both.
local cell = {}
package.loaded['image/utils/term'] = {
  get_size = function()
    return cell
  end,
}
local function pixels(w, h)
  local i = vim.fn.getwininfo(win)[1]
  cell = { cell_width = w / (i.width - i.textoff), cell_height = h / i.height }
  return screen:size()
end
assert(vim.deep_equal(pixels(3200, 1600), { width = 2560, height = 1280 }))
assert(vim.deep_equal(pixels(160, 150), { width = 320, height = 300 }))
vim.wo[win].number, vim.wo[win].winbar = true, 'Live view'
info = vim.fn.getwininfo(win)[1]
assert(info.textoff > 0 and info.winbar == 1)
assert(vim.deep_equal(pixels(639.8, 352.1), { width = 640, height = 352 }))

local placements, paths, ids, calls, fails = {}, {}, {}, 0
local image = {}
function image.from_file(path, opts)
  paths[path] = true
  local img = { opts = opts, path = path, internal_id = calls + 1 }
  function img:render()
    calls = calls + 1
    ids[self.internal_id] = true
    placements[path] = self
    if fails then
      error('example rendering error')
    end
  end
  function img:clear()
    placements[path] = nil
  end
  return img
end
media.native = function()
  return image
end
local function current()
  assert(vim.tbl_count(placements) == 1, 'must present one frame')
  local path, img = next(placements)
  assert(uv.fs_stat(path) and bit.band(uv.fs_stat(path).mode, 511) == 384)
  for p in pairs(paths) do
    assert(p == path or not uv.fs_stat(p), 'old image retained')
  end
  return img
end
local function cleared()
  assert(not next(placements))
  for path in pairs(paths) do
    assert(not uv.fs_stat(path), 'PNG retained')
  end
end
assert(screen:graphical())
screen:paint(a)
local im = current()
assert(im.opts.window == win and im.opts.buffer == buf)
assert(im.opts.x == 0 and im.opts.y == 0 and im.opts.render_offset_top == -1)
assert(im.opts.width == info.width - info.textoff and im.opts.height == info.height)
assert(im.ignore_global_max_size and #body() == info.height)
assert(vim.deep_equal(api.nvim_win_get_cursor(win), { 1, 0 }))
tick = api.nvim_buf_get_changedtick(buf)
screen:paint(a)
assert(current() == im and calls == 1)
for i = 1, 64 do
  screen:paint(i % 2 == 1 and b or a)
end
assert(calls == 65 and current() ~= im)
assert(vim.tbl_count(ids) == 2, 'retained more than two terminal IDs')
assert(tick == api.nvim_buf_get_changedtick(buf), 'image-only updates rewrote the buffer')
locked()

-- A changed viewport must reposition even a repeated PNG.
vim.wo[win].number, vim.wo[win].winbar = false, ''
pixels(640, 352)
screen:paint(a)
assert(current().opts.width == api.nvim_win_get_width(win))
assert(current().opts.height == vim.fn.getwininfo(win)[1].height)
-- For 61 x 22 cells, image.nvim's aspect rounding would request 62 columns
-- and an asynchronous conversion unless the renderer accounts for roundoff.
local split = api.nvim_open_win(api.nvim_create_buf(false, true), false, { split = 'right', win = win })
api.nvim_win_set_width(win, 61)
pixels(488, 352)
screen:paint({
  png = 'iVBORw0KGgoAAAANSUhEUgAAAegAAAFgAQMAAABKfXj6AAAAA1BMVEUA/wA0XsCoAAAALElEQVR42u3BMQEAAADCoPVPbQ0PoAAAAAAAAAAAAAAAAAAAAAAAAAAAAD4NVUAAAfrSDdkAAAAASUVORK5CYII=',
})
local narrow = current()
assert(math.ceil(352 * (narrow.image_width / narrow.image_height) / 8) == 61)
api.nvim_win_close(split, true)
screen:clear()
cleared()
local tab = api.nvim_get_current_tabpage()
vim.cmd('tabnew')
screen:paint(a)
cleared()
api.nvim_set_current_tabpage(tab)
pixels(640, 352)
screen:paint(a)
current()
for _, png in ipairs({
  '!',
  vim.base64.encode('<svg/>'),
  red:sub(1, -5),
  vim.base64.encode(
    vim.base64.decode(red):sub(1, 16) .. string.rep('\255', 8) .. vim.base64.decode(red):sub(25)
  ),
}) do
  screen:paint({ png = png, text = 'Readable text' })
  assert(body()[1] == 'Readable text')
  cleared()
end
screen:paint(a)
fails = true
screen:paint(b)
fails = false
assert(body()[1] == 'Available')
cleared()
locked()

-- Simulate a delayed resize and a burst of frames. At most one child process
-- may run. Late completions after cancellation must never repaint a screen.
local system = vim.system
local jobs = {}
vim.system = function(_, _, callback)
  local child = {
    done = callback,
    kill = function(self)
      self.killed = true
    end,
  }
  jobs[#jobs + 1] = child
  return child
end
screen:paint(a)
im = current()
screen:paint(tiny)
for _ = 1, 60 do
  screen:paint(tiny)
end
screen:paint(b)
assert(#jobs == 1 and current() == im)
local resized = { code = 0, stdout = vim.base64.decode(red) }
jobs[1].done(resized)
assert(vim.wait(500, function()
  return not screen.job
end))
assert(current() ~= im and screen.front.png == blue)
screen:paint(tiny)
screen:clear()
assert(jobs[2].killed)
jobs[2].done(resized)
vim.wait(20)
cleared()
vim.system = system
if vim.fn.executable('magick') == 1 then
  screen:paint(tiny)
  assert(vim.wait(5000, function()
    return not screen.job
  end, 5))
  current()
end
screen:close()
screen:close()
screen:paint(a)
assert(not screen:graphical())
cleared()
local plain = screens.new(win, buf, { graphics = false })
assert(not plain:graphical())
plain:paint(b)
assert(body()[1] == 'Available')
plain:close()
locked()
print('Read-only live viewport, text, frame lifecycle and resize passed.')
