-- Real static charts through ImageMagick and the normal media placement path.
-- Only the terminal-facing image.nvim adapter is stubbed.
local api, uv = vim.api, vim.uv
local app, media = require('compos.app_media'), require('compos.media')
local svg = require('compos.support.app_svg')
local ns = api.nvim_get_namespaces()['compos.app_media']
local win, buf = api.nvim_get_current_win(), api.nvim_create_buf(false, true)
api.nvim_win_set_buf(win, buf)
local lines = {}
for i = 1, 45 do
  lines[i] = string.rep(' ', 60)
end
api.nvim_buf_set_lines(buf, 0, -1, false, lines)
local function wait(fn)
  assert(vim.wait(5000, fn, 10), 'timed out waiting for figure')
end
local function chart(color)
  return {
    tag = 'svg',
    class = 'chart',
    attrs = { { 'viewBox', '0 0 80 40' }, { 'width', '100%' } },
    children = {
      { tag = 'title', text = 'Latency' },
      { tag = 'defs', children = { { tag = 'filter', attrs = { { 'id', 'chart-lift' } } } } },
      {
        tag = 'path',
        class = color,
        attrs = {
          { 'd', 'M0,20L80,20' },
          { 'stroke-width', '2' },
          { 'fill', 'none' },
          { 'filter', 'url(#chart-lift)' },
        },
      },
    },
  }
end
local line = chart('chart-k1')
local xml, w, h, title = svg.compile(line)
assert(w == 80 and h == 40 and title == 'Latency')
assert(xml:find('stroke="#') and xml:find('stroke-opacity="1"', 1, true))
assert(not xml:find('url', 1, true) and not xml:find('filter', 1, true))
assert(svg.compile(line, 192):find('width="192" height="96"', 1, true))
local diagram = {
  tag = 'svg',
  attrs = { viewBox = '0 0 100 50', ['aria-label'] = 'A route' },
  children = {
    {
      tag = 'g',
      attrs = { transform = 'translate(15 0)', fill = 'currentColor' },
      children = {
        {
          tag = 'circle',
          attrs = { { 'cx', '5' }, { 'cy', '12' }, { 'r', '4' }, { 'fill', 'var(--ok-fg)' } },
        },
        { tag = 'text', attrs = { x = '1', y = '30' }, text = 'Queue & API' },
      },
    },
  },
}
assert(svg.compile(diagram):find('Queue &amp; API', 1, true))
local fig = assert(app.measure(line, 40, 6))
assert(fig.width == 24 and fig.height == 6 and fig.alt == 'Latency')
assert(app.measure(diagram, 40, 8).alt == 'A route')
assert(not app.measure(line, 1, 10))
assert(not app.measure({ tag = 'svg', text = '<svg></svg>' }, 40, 10))

local function unsupported(node)
  assert(not app.measure({ tag = 'svg', attrs = { viewBox = '0 0 80 20' }, children = { node } }, 30, 10))
end
unsupported({ tag = 'image', attrs = { href = 'file:///etc/passwd' } })
unsupported({ tag = 'foreignObject', children = { { tag = 'button', text = 'Click' } } })
unsupported({ tag = 'script', text = 'no' })
unsupported({ tag = 'use', attrs = { href = 'https://example.invalid/' } })
unsupported({ tag = 'path', attrs = { d = 'M0 1" style="background' } })
unsupported({ tag = 'rect', attrs = { fill = 'url(https://example.invalid/)' } })
unsupported({ tag = 'g', attrs = { transform = 'scale(10000000000000)' } })
unsupported({ tag = 'text', text = string.rep('x', 2048) })
local nested = { tag = 'g' }
nested.children = { nested }
unsupported(nested)
local forbidden = chart('chart-k1')
forbidden.children[3].attrs =
  { { 'href', 'file:///nope' }, { 'onload', 'command' }, { 'style', 'url(https://example.invalid)' } }
local closed = svg.compile(forbidden)
assert(closed and not closed:find('href') and not closed:find('command') and not closed:find('url'))
forbidden.children = { { tag = 'text', text = [[@secret "quoted" \path %[fx] <tag>]] } }
closed = svg.compile(forbidden)
assert(closed and not closed:find('@secret') and not closed:find('<tag>') and not closed:find('%[', 1, true))
for _, path in ipairs({
  'https://example.invalid/photo.png',
  'file://remote/test.png',
  '//remote/test.png',
  'data:image/png;base64,AAAA',
  'relative.png',
  '/tmp/invalid.svg',
}) do
  assert(not app.measure({ tag = 'img', file = path }, 20))
end
assert(not app.available())
if vim.fn.executable('magick') ~= 1 then
  print('Checked document shapes and text fallback without ImageMagick')
  return
end

local root = assert(uv.fs_realpath(assert(uv.fs_mkdtemp(vim.fn.tempname() .. '.XXXXXX'))))
local file = root .. '/local photo.png'
local system = vim.system
local sample = system({ 'magick', '-size', '64x32', 'xc:orange', 'PNG32:-' }):wait()
local fd = assert(uv.fs_open(file, 'wx', 384))
assert(uv.fs_write(fd, sample.stdout, 0) == #sample.stdout)
uv.fs_close(fd)
assert(uv.fs_symlink(file, root .. '/link.png'))
assert(not app.measure({ tag = 'img', file = root .. '/link.png' }, 40))
local local_image = assert(app.measure({ tag = 'img', file = file, attrs = { { 'alt', 'Photo' } } }, 40, 6))
assert(local_image.alt == 'Photo')
assert(app.measure({ tag = 'img', attrs = { { 'src', vim.uri_from_fname(file) } } }, 40).path == file)

local paths, active, renders, jobs = {}, {}, 0, {}
local function snapshot(path, opts)
  paths[path] = true
  return {
    render = function()
      assert(uv.fs_stat(path))
      active[path] = opts
      renders = renders + 1
    end,
    clear = function()
      active[path] = nil
    end,
  }
end
media.native = function()
  return { from_file = snapshot }
end
assert(app.available())
local suspend = false
vim.system = function(cmd, opts, done)
  if vim.tbl_contains(cmd, 'MSVG:-') then
    assert(opts.stdin:find('<svg', 1, true))
    local task = {
      done = done,
      kill = function(self)
        self.stopped = true
      end,
    }
    jobs[#jobs + 1] = task
    if suspend then
      return task
    end
  end
  return system(cmd, opts, done)
end
local function clean()
  assert(not next(active))
  for path in pairs(paths) do
    assert(not uv.fs_stat(path), 'leaked a snapshot')
  end
end
local function place(surface, row)
  local out = vim.deepcopy(surface)
  out.line, out.col = row, 2
  return out
end
local pair = { place(fig, 1), place(fig, 8), place(local_image, 15) }
assert(app.sync(win, buf, pair))
assert(app.sync(win, buf, pair))
assert(#jobs == 1)
wait(function()
  return vim.tbl_count(active) == 3
end)
for path, opts in pairs(active) do
  assert(opts.x == 2 and opts.window == win and opts.buffer == buf)
  if opts.y == 0 then
    -- MSVG defaults to transparent strokes. A fully transparent line graph
    -- can have a valid PNG signature while displaying no useful pixels.
    local check = system({ 'magick', path, '-alpha', 'extract', '-format', '%[fx:maxima]', 'info:' }):wait()
    assert(check.code == 0 and tonumber(check.stdout) > 0.5, 'the chart line is invisible')
  end
end
local before = renders
assert(app.sync(win, buf, pair))
assert(renders == before and #jobs == 1)
assert(app.sync(win, buf, { place(fig, 8) }))
wait(function()
  return vim.tbl_count(active) == 1
end)
assert(#jobs == 1)
local replacement = { place(app.measure(diagram, 40, 8), 1) }
assert(app.sync(win, buf, replacement))
wait(function()
  return #jobs == 2 and vim.tbl_count(active) == 1
end)
local tab = api.nvim_get_current_tabpage()
vim.cmd('tabnew')
clean()
assert(not app.sync(win, buf, replacement))
api.nvim_set_current_tabpage(tab)

suspend = true
assert(app.sync(win, buf, replacement))
local prior = jobs[#jobs]
assert(app.sync(win, buf, { place(fig, 1) }))
assert(prior.stopped)
prior.done(sample)
local current = jobs[#jobs]
current.done({ code = 1 })
wait(function()
  return #api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) == 1
end)
clean()
assert(app.sync(win, buf, replacement))
local stale = jobs[#jobs]
api.nvim_buf_set_lines(buf, 0, 1, false, { 'changed' })
stale.done(sample)
vim.wait(30)
clean()
assert(app.sync(win, buf, { place(fig, 1) }))
local hidden = jobs[#jobs]
local other = api.nvim_create_buf(false, true)
api.nvim_win_set_buf(win, other)
assert(hidden.stopped)
api.nvim_buf_set_lines(other, 0, -1, false, lines)
assert(app.sync(win, other, replacement))
local latest = jobs[#jobs]
assert(not app.sync(win, buf, pair))
hidden.done(sample)
vim.wait(30)
assert(not latest.stopped)
clean()
app.clear(win)
assert(latest.stopped)
assert(uv.fs_unlink(root .. '/link.png'))
assert(uv.fs_unlink(file))
assert(uv.fs_rmdir(root))
print('Native app image and chart rendering, sizing, cache and cleanup passed')
