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
assert(media.show(win, buf, image, 2, 8))
wait(function()
  return captured ~= nil
end)
vim.system = system
assert(media.show(win, buf, photo, 4, 4))
assert(killed)
captured({ code = 1 })
expect_rows(4, 4)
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
