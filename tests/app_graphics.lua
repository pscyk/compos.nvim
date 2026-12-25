-- Optional integration: real app windows, real image.nvim and ImageMagick.
-- Simulate only the terminal. No UI, account, network or daemon is needed.
local api, uv = vim.api, vim.uv
assert(#api.nvim_list_uis() == 0, 'Run this test headlessly')
local plugin = vim.env.COMPOS_IMAGE_NVIM or vim.fn.stdpath('data') .. '/lazy/image.nvim'
if not uv.fs_stat(plugin .. '/lua/image/init.lua') or vim.fn.executable('magick') ~= 1 then
  assert(not vim.env.COMPOS_IMAGE_NVIM, 'Check COMPOS_IMAGE_NVIM and ImageMagick 7')
  print('Skipping native graphics integration without image.nvim and ImageMagick 7')
  return
end
vim.opt.runtimepath:prepend(plugin)
package.loaded['image/utils/tmux'] = { is_tmux = false }
package.loaded['image/utils/term'] = {
  get_size = function()
    return { cell_width = 8, cell_height = 16, screen_cols = vim.o.columns, screen_rows = vim.o.lines }
  end,
  get_tty = function() end,
}
package.loaded['image/backends/kitty/helpers'] =
  { write_graphics = function() end, write_graphics_at = function() end }
local image = require('image')
image.setup({ backend = 'kitty', processor = 'magick_cli' })
require('compos.media').native = function()
  return image
end

local panes = require('compos.app_panes')
local s = {
  page = api.nvim_get_current_tabpage(),
  id = 'graphics',
  opts = { graphics = true },
  owned = { [api.nvim_get_current_win()] = true },
  panes = {},
  windows = {},
  buffers = {},
  hidden = {},
  visible = function(self)
    return self.page == api.nvim_get_current_tabpage()
  end,
}
local function pane(i, name, blocks)
  local rect = { i - 1, 0, 1, 1 }
  return {
    id = i,
    uid = name,
    name = name,
    mode = 'demo-mode',
    ro = true,
    text = name,
    blocks = blocks,
    rect = rect,
  }
end
local photo = assert(uv.fs_realpath('examples/phuket/Dashboard/images/cliffs.jpg'))
local stroke = { { 'fill', 'none' }, { 'stroke-width', '2' }, { 'd', 'M0 35L40 10L80 45L120 30' } }
-- stylua: ignore
local snapshot = {
  active = 1,
  windows = {
    pane(1, 'Issues', { { tag = 'c-prose', text = 'Timeout' } }),
    pane(2, 'Issue', {
      { tag = 'c-action', text = 'Resolve', click = 'resolve' },
      { tag = 'img', file = photo, attrs = { { 'alt', 'Cliffs' } } },
    }),
    pane(3, 'Metrics', {
      { tag = 'c-prose', text = 'Peak  41' },
      { tag = 'svg', class = 'chart', attrs = { { 'viewBox', '0 0 120 60' } },
        children = { { tag = 'title', text = 'Events' }, { tag = 'path', class = 'chart-k1', attrs = stroke } },
      },
    }),
  },
}

local function draw(why)
  panes.apply(s, snapshot, why)
  assert(#api.nvim_tabpage_list_wins(s.page) == 3)
  assert(
    vim.wait(5000, function()
      local imgs = image.get_images()
      return #imgs == 2 and imgs[1].is_rendered and imgs[2].is_rendered
    end, 10),
    'expected one photo and one chart'
  )
  for id, label in ipairs({ 'Timeout', 'Resolve', 'Peak' }) do
    local win = s.windows[id]
    local buf = api.nvim_win_get_buf(win)
    assert(api.nvim_win_get_config(win).relative == '')
    local body = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
    assert(body:find(label, 1, true), 'text replaced by an image')
    local imgs = image.get_images({ window = win, buffer = buf })
    assert(#imgs == (id == 1 and 0 or 1))
    if imgs[1] then
      local fig = s.panes[win].view.figures[1]
      local expected = vim.fn.screenpos(win, fig.line, fig.col + 1)
      local area = imgs[1].rendered_geometry
      assert(area.x == expected.col - 1 and area.y == expected.row - 1, 'misplaced image')
      assert(area.width <= fig.width and area.height <= fig.height, 'figure escaped reserved cells')
      assert(area.height < vim.fn.getwininfo(win)[1].height, 'whole-pane screenshot')
    end
  end
  assert(s.panes[s.windows[2]].view.actions[1].click == 'resolve', 'native action was lost')
end
draw('open')
local width = api.nvim_win_get_width(s.windows[2])
api.nvim_win_set_width(s.windows[2], width + 4)
draw('resize')
assert(api.nvim_win_get_width(s.windows[2]) ~= width)
vim.cmd('tabnew')
assert(#image.get_images() == 0, 'hidden placements remain')
api.nvim_set_current_tabpage(s.page)
draw('poll')
s.opts.graphics = false
panes.apply(s, snapshot, 'poll')
assert(#image.get_images() == 0, 'graphics remained after switching to text')
for id, caption in pairs({ [2] = 'Cliffs', [3] = 'Events' }) do
  assert(table.concat(s.panes[s.windows[id]].view.lines, '\n'):find(caption, 1, true))
end
print('Photo and chart placed in native app splits across resize and tab switches')
