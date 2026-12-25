-- A Compos buffer has a stable daemon ID. A Compos window is a placement
-- of one such buffer, and may change to a different buffer on a list move.
local api = vim.api
local layout = require('compos.app_layout')
local actions = require('compos.app_actions')
local edit = require('compos.app_edit')
local media = require('compos.app_media')
local render = require('compos.app_render')
local text = require('compos.view_text')
local M = {}
local default_status = api.nvim_get_option_info2('statusline', {}).default

local function safe(v)
  return text.clean(v):gsub('%%', '%%%%')
end

local function usable(b)
  return b and api.nvim_buf_is_valid(b) and api.nvim_buf_is_loaded(b)
end

function M.dirty(s)
  for _, rec in pairs(s.buffers) do
    if usable(rec.buf) and vim.bo[rec.buf].modified then
      return rec
    end
  end
end

function M.here(s)
  if not s:visible() then
    return
  end
  local p = s.panes[api.nvim_get_current_win()]
  if p and p.buf == api.nvim_get_current_buf() then
    return p
  end
end

local function shortcuts(s, p, width)
  local hints = {}
  local help = p.rec.readonly and 'g.  actions' or ':w  save'
  if s.snapshot and s.snapshot.prompt then
    help = ':ComposPrompt'
  elseif p.view then
    local remaining = width - #help - 2
    local function show(label)
      local size = text.width(label) + 2
      if size <= remaining then
        hints[#hints + 1] = label
        remaining = remaining - size
      end
    end
    if next(p.view.rows) then
      show('[r ]r rows')
    end
    if p.view.tabs then
      show('[t ]t tabs')
    end
    local controls = actions.has_controls(p.view)
    if controls then
      show('[a ]a controls')
    end
    if controls or next(p.view.rows) then
      show('Enter open')
    end
    if p.view.hints[1] then
      -- Never truncate a package command into a different, shorter key.
      local first = p.view.hints[1]
      show(text.width(first) + 2 <= remaining and first or ':ComposKey {key}')
    end
  end
  if #help + 2 > width then
    return ''
  end
  return ' %#ComposStatusKey#' .. help .. '%#ComposStatusDim#  ' .. safe(table.concat(hints, '  '))
end

local function ours(value)
  return vim.startswith(value, ' %#ComposStatusKey#')
end

function M.clear_bars(win)
  local wo = vim.wo[win]
  if vim.startswith(wo.winbar, '%#ComposStatus#') then
    wo.winbar = ''
  end
  if ours(wo.statusline) then
    wo.statusline = ''
  end
end

function M.header(s, p)
  if not layout.valid(s, p.win) or api.nvim_win_get_buf(p.win) ~= p.buf then
    return
  end
  local row, win = p.row, p.win
  local width = api.nvim_win_get_width(win)
  local label = type(row.list) == 'table' and 'LIST'
    or type(row.blocks) == 'table' and 'PAGE'
    or (type(row.render) == 'string' and row.render:upper())
    or 'READ'
  local alert = p.rec.conflict and 'REMOTE CHANGE' or (s.error and 'STALE') or nil
  local tag = alert or (p.rec.readonly and label or 'EDIT')
  -- A shared or plugin-managed status line can replace local shortcuts
  -- on its own timer. Leave it alone and use the pane's winbar instead.
  local wo = vim.wo[win]
  local custom = vim.o.laststatus ~= 2
    or package.loaded.lualine
    or vim.go.statusline ~= default_status
    or (wo[0].statusline ~= '' and not ours(wo.statusline))
  local space = width - text.width(tag) - 8
  local title =
    text.fit(row.name:gsub('^%*([^*]+)%*', '%1'), math.max(4, custom and math.floor(space / 2) or space))
  local keys = shortcuts(s, p, custom and space - text.width(title) or width)
  local header = ('%%#ComposStatus# %s %s%%=%s%%#Compos%s# %s '):format(
    safe(title),
    p.rec.readonly and '' or '%m',
    custom and keys or '',
    alert and 'BarAlert' or win == api.nvim_get_current_win() and 'StatusActive' or 'StatusDim',
    safe(tag)
  )
  if wo.winbar ~= header then
    wo.winbar = header
  end
  if not custom and wo.statusline ~= keys then
    wo.statusline = keys
  elseif custom and ours(wo.statusline) then
    wo.statusline = ''
  end
end

local function buffer(s, row)
  local rec = s.buffers[row.uid]
  if rec and usable(rec.buf) and rec.readonly == row.ro then
    return rec
  end
  if rec and usable(rec.buf) and vim.bo[rec.buf].modified then
    return rec
  end
  local buf = api.nvim_create_buf(true, true)
  rec = { buf = buf, base = row, readonly = row.ro }
  s.buffers[row.uid] = rec
  local bo = vim.bo[buf]
  bo.bufhidden, bo.swapfile, bo.undofile, bo.modeline = 'hide', false, false, false
  local label = row.name:gsub('[^%w_%-%. ]', '_')
  api.nvim_buf_set_name(buf, ('compos://%s/%d/%s'):format(s.id, buf, label))
  vim.b[buf].compos_app = { name = row.name, uid = row.uid, mode = row.mode, frame = s.id }
  if row.ro then
    bo.buftype, bo.modifiable, bo.readonly, bo.undolevels = 'nofile', false, true, -1
    bo.filetype = 'compos-app'
  else
    edit.attach(buf, function(body, done)
      return s:write(rec, body, done)
    end, s.timeout + 500)
    local ok, err = edit.replace(buf, row.text, true)
    assert(ok, err)
    bo.filetype = type(row.path) == 'string' and vim.filetype.match({ filename = row.path }) or 'compos-edit'
  end
  actions.attach(s, buf, row.ro)
  return rec
end

local function configure(p)
  local wo = vim.wo[p.win]
  if p.rec.readonly then
    wo.number, wo.relativenumber, wo.list = false, false, false
    wo.signcolumn, wo.statuscolumn = 'no', ''
    wo.foldcolumn, wo.foldenable = '0', false
    wo.cursorline = true
    wo.wrap = false
    wo.winhighlight = require('compos.style').winhighlight
  end
end

local function keep_cursor(win, fn)
  local view = api.nvim_win_call(win, vim.fn.winsaveview)
  fn()
  api.nvim_win_call(win, function()
    vim.fn.winrestview(view)
  end)
end

local function app_view(s, p, changed, follow)
  local row, win, buf, rec = p.row, p.win, p.buf, p.rec
  local info = vim.fn.getwininfo(win)[1]
  local width = math.max(4, info.width - info.textoff)
  local height = math.max(1, info.height)
  if rec.readonly then
    local graphics = s.opts.graphics and media.available()
    if
      changed
      or not rec.view
      or rec.width ~= width
      or rec.height ~= height
      or rec.graphics ~= graphics
      or not vim.deep_equal(row, rec.base)
    then
      local frame = render.render(row, width, { height = height, graphics = graphics })
      keep_cursor(win, function()
        frame:paint(buf)
      end)
      rec.view, rec.width, rec.height, rec.graphics = frame, width, height, graphics
      rec.base = row
    end
    p.view = rec.view
    if changed or follow then
      local line = math.min(#rec.view.lines, math.max(1, rec.view.cursor or 1))
      api.nvim_win_set_cursor(win, { line, 0 })
    end
    media.sync(win, buf, rec.view.figures or {})
  else
    if
      row.ro
      or rec.base.version ~= row.version
      or rec.base.text ~= row.text
      or rec.base.name ~= row.name
      or rec.base.path ~= row.path
      or rec.base.mode ~= row.mode
    then
      local ok
      keep_cursor(win, function()
        ok = not row.ro and edit.replace(buf, row.text, false)
      end)
      if ok then
        rec.base, rec.conflict = row, nil
      else
        rec.conflict = row
      end
    else
      -- A layout change can give unchanged text a new window ID while
      -- the Neovim buffer has local edits. Keep its original edit baseline.
      rec.base, rec.conflict = row, nil
    end
    if changed and type(row.point) == 'number' then
      local pos = math.min(row.point, #row.text)
      local prefix = row.text:sub(1, pos)
      local _, n = prefix:gsub('\n', '')
      api.nvim_win_set_cursor(
        win,
        { math.min(n + 1, api.nvim_buf_line_count(buf)), #(prefix:match('[^\n]*$') or '') }
      )
    end
  end
end

local function attach(s, win, row, follow)
  local prev = s.panes[win]
  local rec = buffer(s, row)
  local changed = not prev or prev.buf ~= rec.buf or api.nvim_win_get_buf(win) ~= rec.buf
  if changed then
    actions.highlight(prev, false)
    media.clear(win)
    api.nvim_win_set_buf(win, rec.buf)
  end
  local p = changed and { win = win, buf = rec.buf, rec = rec } or prev
  p.row = row
  s.panes[win] = p
  if changed then
    configure(p)
  end
  app_view(s, p, changed, follow)
end

function M.apply(s, snapshot, why)
  if not s:visible() then
    return
  end
  local prior = api.nvim_get_current_win()
  local focus = s.panes[prior]
  local restore = why == 'open' or why == 'command' or why == 'refresh'
  for win, p in pairs(s.panes) do
    if not layout.valid(s, win) or api.nvim_win_get_buf(win) ~= p.buf then
      actions.highlight(p, false)
      media.clear(win)
      layout.hide(s, win)
      s.panes[win] = nil
    end
  end
  s.snapshot = snapshot
  layout.reconcile(s, snapshot.windows, restore)
  local visible = {}
  for _, row in ipairs(snapshot.windows) do
    local win = s.windows[row.id]
    if layout.valid(s, win) then
      visible[win] = true
      local follow = (why == 'key' or why == 'click' or why == 'answer') and snapshot.active == row.id
      attach(s, win, row, follow)
    end
  end
  for win, p in pairs(s.panes) do
    if not visible[win] then
      actions.highlight(p, false)
      media.clear(win)
      s.panes[win] = nil
    end
  end
  local dest = why == 'open' or why == 'command' or why == 'answer' or why == 'key' or why == 'click'
  local win = dest and s.windows[snapshot.active] or focus and s.windows[focus.row.id]
  if s.owned[prior] or not api.nvim_win_is_valid(prior) then
    if layout.valid(s, win) and win ~= api.nvim_get_current_win() then
      api.nvim_set_current_win(win)
    end
  end
  for w, p in pairs(s.panes) do
    M.header(s, p)
    actions.highlight(p, w == api.nvim_get_current_win())
  end
  -- Preview buffers can be numerous. Release only unmodified, hidden
  -- generated pages. An actual editing buffer retains undo and local changes.
  for id, rec in pairs(s.buffers) do
    if not usable(rec.buf) then
      s.buffers[id] = nil
    elseif rec.readonly and not vim.bo[rec.buf].modified and #vim.fn.win_findbuf(rec.buf) == 0 then
      s.buffers[id] = nil
      api.nvim_buf_delete(rec.buf, { force = false })
    end
  end
end

function M.target(p)
  local cursor = api.nvim_win_get_cursor(p.win)
  local row = vim.tbl_extend('force', {}, p.row)
  if p.view then
    row.index = p.view.index[cursor[1]]
    row.point = p.view.offsets[cursor[1]]
  else
    row.point = api.nvim_buf_get_offset(p.buf, cursor[1] - 1) + cursor[2]
  end
  return row
end

return M
