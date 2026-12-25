-- Local synthetic rasters only. This test never contacts a terminal or the Compos daemon.
local api, uv = vim.api, vim.uv
local media = require('compos.media')
local ns = api.nvim_get_namespaces()['compos.media']
local other = api.nvim_create_namespace('media-test-other')
local board = api.nvim_get_current_win()
local buf = api.nvim_create_buf(false, true)
local win = api.nvim_open_win(buf, false, { split = 'right', win = board, width = 32 })
local body = vim.split('title\n\n\n\n\n\n\n\n\n\nfooter', '\n')
api.nvim_buf_set_lines(buf, 0, -1, false, body)
api.nvim_buf_set_extmark(buf, other, 0, 0, { virt_text = { { 'other' } } })
local function marks()
  return api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
end
local function wait(fn)
  assert(vim.wait(3500, fn, 10), 'timed out waiting for preview')
end
local function expect_rows(top, height)
  wait(function()
    return #marks() == height
  end)
  local rows = marks()
  assert(rows[1][2] == top - 1 and rows[height][2] == top + height - 2)
  assert(rows[1][4].virt_text[1][1] == '▀')
  assert(#rows[1][4].virt_text == api.nvim_win_get_width(win))
  return rows
end
local function no_preview()
  assert(#marks() == 0)
  assert(#api.nvim_buf_get_extmarks(buf, other, 0, -1, {}) == 1)
  assert(api.nvim_get_current_win() == board)
end
assert(not media.show(win, buf, 'https://example.test/image.png', 2, 8))
assert(not media.show(win, buf, 'relative.png', 2, 8))
assert(not media.show(win, buf, '/tmp/not-an-image.svg', 2, 8))
if vim.fn.executable('magick') ~= 1 then
  assert(not media.available())
  print('No ImageMagick. Refusal checks passed.')
  return
end
local root = assert(uv.fs_mkdtemp(vim.fn.tempname() .. ' media.XXXXXX'))
root = assert(uv.fs_realpath(root))
local image = root .. '/[preview] $x.png'
local photo = root .. '/sample.jpg'
local function fixture(path, format, color)
  local output = vim.system({ 'magick', '-size', '64x32', 'xc:' .. color, format .. ':-' }):wait()
  assert(output.code == 0, output.stderr)
  local fd = assert(uv.fs_open(path, 'wx', 384))
  assert(uv.fs_write(fd, output.stdout, 0) == #output.stdout)
  uv.fs_close(fd)
end
fixture(image, 'png', 'red')
fixture(photo, 'jpeg', 'blue')
assert(uv.fs_symlink(image, root .. '/link.png'))
assert(not media.show(win, buf, root .. '/link.png', 2, 8))
assert(not media.show(win, buf, image, 0, 8))
assert(not media.show(win, buf, image, 2, 0))
assert(not media.show(win, buf, image, 100, 2))
local big = root .. '/oversize.png'
local fd = assert(uv.fs_open(big, 'wx', 384))
assert(uv.fs_ftruncate(fd, 17 * 1024 * 1024))
uv.fs_close(fd)
local valid, warning = media.check(big)
assert(not valid and warning:find('16 MiB'))
assert(not media.show(win, buf, big, 2, 8))
assert(media.check(image))

-- Even if the final inode stays identical, a new symlink ancestor must
-- invalidate the selection before both the next redraw and the queued read.
local folder, moved = root .. '/figures', root .. '/elsewhere'
local nested = folder .. '/plot.png'
assert(uv.fs_mkdir(folder, 448))
assert(uv.fs_copyfile(image, nested))
assert(media.show(win, buf, nested, 2, 8))
assert(uv.fs_rename(folder, moved))
assert(uv.fs_symlink(moved, folder))
local allowed, changed = media.check(nested)
assert(not allowed and changed:find('symbolic link'))
wait(function()
  return #marks() > 0
end)
assert(marks()[1][4].virt_text[1][1]:find('unavailable'))
assert(not media.show(win, buf, nested, 2, 8))
no_preview()
assert(uv.fs_unlink(folder))

local disguised = root .. '/wrong.png'
vim.fn.writefile({ '<svg><image href="https://example.invalid/image.png"/></svg>' }, disguised)
assert(media.show(win, buf, disguised, 2, 8))
wait(function()
  return #marks() == 1
end)
assert(marks()[1][4].virt_text[1][1]:find('unavailable'))
local ok, mode = media.show(win, buf, image, 2, 8)
assert(ok and mode == 'blocks')
local before = expect_rows(2, 8)
local function page_bytes()
  local fd = assert(uv.fs_open(image, 'r', 0))
  local bytes = assert(uv.fs_read(fd, uv.fs_fstat(fd).size, 0))
  uv.fs_close(fd)
  return bytes
end
assert(vim.deep_equal(api.nvim_buf_get_lines(buf, 0, -1, false), body))
assert(media.show(win, buf, image, 2, 8))
assert(vim.deep_equal(marks(), before), 'unnecessary redraw')
api.nvim_win_set_width(win, 24)
assert(media.show(win, buf, photo, 3, 6))
local after = expect_rows(3, 6)
assert(not vim.deep_equal(before[1][4].virt_text[16], after[1][4].virt_text[12]))
media.clear(win)
media.clear(win)
no_preview()

-- Render a snapshot from memory. Never try to decode a PDF as a local image.
assert(not media.show(win, buf, 'document.pdf', 2, 8, '%PDF-'))
assert(media.show(win, buf, 'document.pdf', 2, 8, page_bytes()))
expect_rows(2, 8)
media.clear(win)
no_preview()

-- Reserve two same-row thumbnails. Positions count text cells from
-- column zero even in a window with a line-number gutter.
local function expect_strip(top, height, widths)
  wait(function()
    return #marks() == height * vim.tbl_count(widths)
  end)
  local found = {}
  for _, mark in ipairs(marks()) do
    local col = mark[4].virt_text_win_col
    local pixels = mark[4].virt_text
    assert(widths[col] and pixels[1][1] == '▀', vim.inspect(mark))
    local cells = vim.fn.strdisplaywidth('▀')
    assert(#pixels == math.floor(widths[col] / cells))
    assert(mark[2] >= top - 1 and mark[2] < top + height - 1)
    found[col] = found[col] or {}
    assert(not found[col][mark[2]], 'Two slots overlap')
    found[col][mark[2]] = mark[1]
  end
  for col in pairs(widths) do
    assert(vim.tbl_count(found[col]) == height)
  end
  return found
end
vim.wo[win].number = true
local room = api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff
local left = { slot = 'left', path = image, top = 2, height = 3, col = 1, width = 7 }
local right = { slot = 'right', path = photo, top = 2, height = 3, col = 10, width = 1000 }
assert(media.sync(win, buf, { left, right }))
local pairing = expect_strip(2, 3, { [1] = 7, [10] = room - 10 })
vim.cmd.redraw()
local info = vim.fn.getwininfo(win)[1]
local first_cell = info.wincol + info.textoff
local row = vim.fn.screenpos(win, left.top, 1).row
assert(vim.fn.screenstring(row, first_cell + 1) == '▀')
assert(vim.fn.screenstring(row, first_cell + 8) == ' ')
assert(vim.fn.screenstring(row, first_cell + 10) == '▀')
assert(media.sync(win, buf, { right, left }))
assert(vim.deep_equal(pairing, expect_strip(2, 3, { [1] = 7, [10] = room - 10 })))
assert(not media.show_slot(win, 'overlap', buf, image, 3, 4, nil, 6, 6))
for _, invalid in ipairs({ -1, 1.5, math.huge, 0 / 0, false, '0' }) do
  assert(not media.show_slot(win, 'bad', buf, image, 5, 2, nil, invalid, 4))
  assert(not media.show_slot(win, 'bad', buf, image, 5, 2, nil, 1, invalid))
end
assert(not media.show_slot(win, 'bad', buf, image, 5, 2, nil, room - 1, 7))
assert(not media.show_slot(win, 'bad', buf, image, 5, 2, nil, 0, 0))
assert(vim.deep_equal(pairing, expect_strip(2, 3, { [1] = 7, [10] = room - 10 })))

-- A new caption keeps thumbnail marks in place. When a line is inserted
-- before them the marks move, so even identical requests must re-anchor.
local function caption(label)
  api.nvim_buf_set_lines(buf, -2, -1, false, { label })
end
caption('changed footer')
assert(media.sync(win, buf, { left, right }))
assert(vim.deep_equal(pairing, expect_strip(2, 3, { [1] = 7, [10] = room - 10 })))
api.nvim_buf_set_lines(buf, 1, 1, false, { 'shift' })
assert(media.sync(win, buf, { left, right }))
assert(not vim.deep_equal(pairing, expect_strip(2, 3, { [1] = 7, [10] = room - 10 })))
api.nvim_buf_set_lines(buf, 1, 2, false, {})
caption('footer')
assert(media.sync(win, buf, { left, right }))
pairing = expect_strip(2, 3, { [1] = 7, [10] = room - 10 })

-- Updating a column or width drops that placement only. Reflow can reuse
-- space released by a later entry, regardless of the caller's order.
left.col = 2
assert(media.sync(win, buf, { left, right }))
local moved_pair = expect_strip(2, 3, { [2] = 7, [10] = room - 10 })
assert(vim.deep_equal(pairing[10], moved_pair[10]))
left.width, right.col, right.width = 4, 7, 6
assert(media.sync(win, buf, { right, left }))
expect_strip(2, 3, { [2] = 4, [7] = 6 })
left.col, right.col = right.col, left.col
right.width = 4
assert(media.sync(win, buf, { right, left }))
expect_strip(2, 3, { [2] = 4, [7] = 4 })
media.clear(win, 'left')
expect_strip(2, 3, { [2] = 4 })
assert(media.show_slot(win, 'left', buf, disguised, 2, 3, nil, 7, 4))
wait(function()
  return #marks() == 4
end)
local warning_marks = vim.tbl_filter(function(mark)
  return mark[4].virt_text_win_col == 7
end, marks())
assert(#warning_marks == 1 and vim.fn.strdisplaywidth(warning_marks[1][4].virt_text[1][1]) <= 4)
media.clear(win)
vim.wo[win].number = false
local ambiwidth = vim.o.ambiwidth
vim.o.ambiwidth = 'double'
assert(media.sync(win, buf, { { top = 2, height = 3, col = 4, width = 7, png = page_bytes() } }))
expect_strip(2, 3, { [4] = 7 })
vim.o.ambiwidth = ambiwidth
media.clear(win)
assert(vim.deep_equal(api.nvim_buf_get_lines(buf, 0, -1, false), body))
no_preview()

-- A cursor motion may supersede a process that has already read its input.
local system = vim.system
local captured, killed
vim.system = function(argv, opts, cb)
  assert(argv[1] == 'magick' and vim.tbl_contains(argv, 'png:-[0]'))
  assert(not table.concat(argv, ' '):find(root, 1, true) and opts.stdin:sub(1, 4) == '\137PNG')
  captured = cb
  return {
    kill = function()
      killed = true
    end,
  }
end
-- A replacement at the original path can arrive after the decoder has
-- already received valid bytes. Never display the superseded snapshot.
local volatile = root .. '/volatile.png'
assert(uv.fs_copyfile(image, volatile))
captured = nil
assert(media.show(win, buf, volatile, 2, 1))
wait(function()
  return captured ~= nil
end)
local incoming = root .. '/incoming.png'
assert(uv.fs_copyfile(image, incoming) and uv.fs_rename(incoming, volatile))
captured({ code = 0, stdout = string.rep('x', 6 * api.nvim_win_get_width(win)) })
wait(function()
  return #marks() == 1
end)
assert(marks()[1][4].virt_text[1][1]:find('unavailable'))
captured, killed = nil, false
assert(media.show(win, buf, image, 2, 8))
wait(function()
  return captured ~= nil
end)
vim.system = system
-- An in-flight decode belongs to the old changedtick, even if the file and
-- requested placement are identical. Its late callback must be ignored.
caption('changed during decode')
assert(media.show(win, buf, image, 2, 8))
assert(killed)
captured({ code = 1 })
expect_rows(2, 8)
assert(media.show(win, buf, photo, 4, 4))
expect_rows(4, 4)
caption('footer')
media.clear(win)
no_preview()

-- Exercise the same image.nvim interface the real terminal uses without
-- writing protocol sequences to stdout in a headless test.
local original = {
  api.nvim_list_uis,
  uv.guess_handle,
  vim.env.TERM_PROGRAM,
  vim.env.TMUX,
  vim.env.STY,
  package.loaded.image,
}
api.nvim_list_uis = function()
  return { {} }
end
uv.guess_handle = function()
  return 'tty'
end
vim.env.TERM_PROGRAM = 'rex'
vim.env.TMUX, vim.env.STY = nil, nil
local private, placed, removed
package.loaded.image = {
  from_file = function(path, opts)
    assert(path ~= image and not path:find(root, 1, true) and vim.fn.getfperm(path) == 'rw-------')
    assert(opts.window == win and opts.buffer == buf and opts.y == 1 and opts.height == 8)
    assert(opts.overlap == opts.height, 'partial scroll should crop the figure instead of hiding it')
    private = path
    return {
      render = function()
        placed = true
      end,
      clear = function()
        removed = true
      end,
    }
  end,
}
ok, mode = media.show(win, buf, image, 2, 8)
assert(ok and mode == 'kitty')
wait(function()
  return placed
end)
no_preview()
vim.cmd.tabnew()
assert(removed and not uv.fs_stat(private))
vim.cmd.quit()
-- image.nvim obtains x through screenpos(row, byte_column), which
-- clamps a blank anchor to column zero. The board pads thumbnail rows.
local placed_at, cleared = {}, {}
local drawable = api.nvim_win_get_width(win)
local pad = string.rep(' ', drawable)
api.nvim_buf_set_lines(buf, 1, 2, false, { pad })
vim.cmd.redraw()
package.loaded.image.from_file = function(path, opts)
  local col = opts.x
  assert(opts.window == win and opts.buffer == buf and opts.y == 1 and opts.height == 3)
  assert(opts.overlap == 3 and vim.fn.getfperm(path) == 'rw-------')
  assert(vim.fn.screenpos(win, opts.y + 1, col + 1).col == vim.fn.getwininfo(win)[1].wincol + col)
  local placement = { path = path, width = opts.width }
  return {
    render = function()
      placed_at[col] = placement
    end,
    clear = function()
      cleared[path] = true
    end,
  }
end
left.col, left.width, right.col, right.width = 1, 7, 11, 100
assert(media.sync(win, buf, { left, right }))
wait(function()
  return placed_at[1] and placed_at[11]
end)
local west, east = placed_at[1], placed_at[11]
assert(west.path ~= east.path and west.width == 7 and east.width == drawable - 11)
assert(media.sync(win, buf, { right, left }))
assert(not next(cleared), 'unchanged thumbnail was cleared')
caption('Caption changed')
assert(media.sync(win, buf, { left, right }))
assert(placed_at[1] == west and placed_at[11] == east and not next(cleared))

-- Switching one photo replaces only that snapshot, even if the board
-- updates a caption in the same render.
left.path = photo
caption('Next photo')
assert(media.sync(win, buf, { left, right }))
wait(function()
  return placed_at[1] ~= west
end)
assert(cleared[west.path] and placed_at[11] == east and not cleared[east.path])
west = placed_at[1]
left.path = image
assert(media.sync(win, buf, { left, right }))
wait(function()
  return placed_at[1] ~= west
end)
west = placed_at[1]
-- A new inode at the same source path invalidates an otherwise unchanged
-- placement. The adjacent thumbnail still uses its original handle.
local replacement = root .. '/replacement.jpg'
assert(uv.fs_copyfile(photo, replacement))
assert(uv.fs_rename(replacement, photo))
caption('New source')
assert(media.sync(win, buf, { left, right }))
wait(function()
  return placed_at[11] ~= east
end)
assert(cleared[east.path] and placed_at[1] == west and not cleared[west.path])
east = placed_at[11]
left.width = 8
assert(media.sync(win, buf, { left, right }))
wait(function()
  return placed_at[1] ~= west
end)
assert(cleared[west.path] and not uv.fs_stat(west.path))
assert(placed_at[1].width == 8 and placed_at[11] == east and uv.fs_stat(east.path))
api.nvim_buf_set_lines(buf, 1, 2, false, { '' })
assert(media.sync(win, buf, { left, right }))
assert(cleared[east.path] and not uv.fs_stat(east.path))
expect_strip(2, 3, { [1] = 8, [11] = drawable - 11 })
media.clear(win)
caption('footer')
no_preview()

vim.env.TERM_PROGRAM = 'kitty'
assert(select(2, media.available()) == 'kitty')
package.loaded.image.from_file = function()
  error('unexpected renderer failure')
end
assert(media.show(win, buf, photo, 2, 8))
expect_rows(2, 8)
api.nvim_list_uis, uv.guess_handle, vim.env.TERM_PROGRAM, vim.env.TMUX, vim.env.STY, package.loaded.image =
  unpack(original, 1, 6)
api.nvim_win_close(win, true)
no_preview()
assert(vim.fn.delete(root, 'rf') == 0)
print('Local media adapter tests passed')
