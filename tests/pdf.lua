-- Local fixtures only. No daemon, user documents, or terminal image plugin.
local uv, pdf = vim.uv, require('compos.pdf')
local root = assert(uv.fs_mkdtemp(vim.fn.tempname() .. ' pdf.XXXXXX'))
root = assert(uv.fs_realpath(root))
local path = root .. '/[a] ; sample.PDF'

local function read(file, page)
  local done, err, result
  local stop = pdf.read(file, page, function(e, value)
    assert(not vim.in_fast_event() and not done)
    done, err, result = true, e, value
  end)
  assert(not done and type(stop) == 'function')
  assert(
    vim.wait(15000, function()
      return done
    end, 10),
    'PDF callback timed out'
  )
  stop()
  assert((err ~= nil) ~= (result ~= nil))
  return result, err
end

-- A small, valid two-page document with distinct text and raster output.
-- Compute the offsets here so the tests need only the runtime dependencies.
local function fixture()
  local objects = {
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [4 0 R 6 0 R] /Count 2 /MediaBox [0 0 200 150] /Resources << /Font << /F1 3 0 R >> >> >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  }
  for _, title in ipairs({ 'First', 'Second' }) do
    local content = 'BT /F1 20 Tf 15 85 Td (' .. title .. ') Tj ET\n'
    objects[#objects + 1] = ('<< /Type /Page /Parent 2 0 R /Contents %d 0 R >>'):format(#objects + 2)
    objects[#objects + 1] = ('<< /Length %d >>\nstream\n%sendstream'):format(#content, content)
  end
  local data, offsets = '%PDF-1.4\n', { '0000000000 65535 f ' }
  for n, object in ipairs(objects) do
    offsets[#offsets + 1] = ('%010d 00000 n '):format(#data)
    data = data .. ('%d 0 obj\n%s\nendobj\n'):format(n, object)
  end
  return data
    .. ('xref\n0 %d\n%s\ntrailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n'):format(
      #offsets,
      table.concat(offsets, '\n'),
      #offsets,
      #data
    )
end
local sample = fixture()
local fd = assert(uv.fs_open(path, 'wx', 384))
assert(uv.fs_write(fd, sample, 0) == #sample)
uv.fs_close(fd)
assert(not read('https://example.invalid/demo.pdf'))
assert(not read('relative.pdf'))
assert(uv.fs_symlink(path, root .. '/link.pdf'))
assert(not read(root .. '/link.pdf'))
assert(not read(path, 1.5))
assert(not read(root))
local bad = root .. '/private-heading.pdf'
vim.fn.writefile({ 'Not a file' }, bad)
assert(not read(bad))

local original_path = vim.env.PATH
vim.env.PATH = root
local _, missing = read(path)
assert(missing:find('Poppler'))
vim.env.PATH = original_path
if
  vim.fn.executable('pdfinfo') == 1
  and vim.fn.executable('pdftoppm') == 1
  and vim.fn.executable('pdftotext') == 1
then
  local one = assert(read(path, 0))
  local two = assert(read(path, 99))
  assert(one.page == 1 and two.page == 2 and one.pages == 2 and two.pages == 2)
  assert(one.text:find('First') and not one.text:find('Second') and two.text:find('Second'))
  assert(one.png:sub(1, 8) == '\137PNG\r\n\26\n' and two.png ~= one.png)
  vim.fn.writefile({ '%PDF-1.7', 'private-heading invalid' }, bad)
  local _, err = read(bad)
  assert(not err:find('private'))
end

-- Retain the exact snapshot for each tool. A late or over-budget result
-- cannot update the next selection. Run these checks even without Poppler.
local system, executable = vim.system, vim.fn.executable
vim.fn.executable = function()
  return 1
end
local pending, killed
vim.system = function(argv, opts, cb)
  assert(opts.stdin == sample and opts.timeout <= 5000)
  assert(not table.concat(argv, ' '):find(root, 1, true))
  pending = { name = argv[1], done = cb, opts = opts }
  return {
    kill = function()
      killed = true
    end,
  }
end
local function start()
  pending, killed = nil, nil
  local result = {}
  local stop = pdf.read(path, 2, function(err, page)
    assert(not result.done)
    result.done, result.err, result.page = true, err, page
  end)
  assert(vim.wait(1200, function()
    return pending ~= nil
  end))
  return stop, result
end
local function complete(name, body, error_text)
  local x = pending
  pending = nil
  assert(x.name == name)
  x.opts.stdout(nil, body)
  x.opts.stderr(nil, error_text)
  x.done({ code = error_text and 1 or 0, signal = 0 })
  local returned
  vim.schedule(function()
    returned = true
  end)
  assert(vim.wait(500, function()
    return returned
  end))
end
local info = 'Title: Test\nPages: 1\nEncrypted: yes\nJavaScript: no\nPages: 2\nEncrypted: no\n'
local stop, cancelled = start()
stop()
stop()
complete('pdfinfo', info)
assert(killed and not cancelled.done and not pending)
local _, blocked = start()
complete('pdfinfo', nil, 'Incorrect password private')
assert(blocked.err:find('Encrypted') and not blocked.err:find('private'))
local _, oversized = start()
complete('pdfinfo', info .. string.rep('a', 70000))
assert(killed and oversized.err and not pending)
local _, text = start()
complete('pdfinfo', info)
complete('pdftotext', 'Simple\n')
complete('pdftoppm', nil, 'no image')
assert(text.page.text == 'Simple' and not text.page.png and text.page.page == 2)
local _, raster = start()
complete('pdfinfo', info)
complete('pdftotext', string.rep(' ', 128 * 1024 + 1))
complete('pdftoppm', '\137PNG\r\n\26\n' .. 'data')
assert(raster.page.png and raster.page.text == '')
local _, stale = start()
complete('pdfinfo', info)
complete('pdftotext', 'previous')
assert(uv.fs_rename(path, path .. '.moved'))
complete('pdftoppm', nil, 'no image')
assert(stale.err and not stale.page)
vim.system, vim.fn.executable = system, executable
assert(vim.fn.delete(root, 'rf') == 0)
print('PDF page preview passed')
