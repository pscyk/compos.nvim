-- An ordinary scratch buffer keeps native insert, normal, search and Visual
-- operations available for a multiline question or an edited suggestion.
local api = vim.api
local M = {}

function M.open(opts, done)
  local source = api.nvim_get_current_win()
  local buf = api.nvim_create_buf(false, true)
  local bo = vim.bo[buf]
  bo.buftype, bo.bufhidden, bo.swapfile, bo.modeline = 'nofile', 'wipe', false, false
  bo.undofile = false
  local lines = vim.split(opts.text or '', '\n', { plain = true })
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  bo.modified = false
  bo.modifiable = opts.editable == true
  local width =
    math.max(1, math.min(vim.o.columns - 6, math.max(58, math.min(api.nvim_win_get_width(source) - 6, 98))))
  local height = math.max(
    1,
    math.min(vim.o.lines - 5, math.floor(vim.o.lines * 0.65), opts.prompt and 4 or math.max(5, #lines + 2))
  )
  local function fit(value)
    return ' ' .. require('compos.view_text').fit(value, math.max(1, width - 2)) .. ' '
  end
  local footer = opts.action and ((opts.editable and 'Ctrl-S ' or 'Enter ') .. opts.action .. '   q cancel')
    or 'q close'
  local win = api.nvim_open_win(buf, true, {
    relative = 'editor',
    style = 'minimal',
    border = 'rounded',
    title = fit(opts.title),
    footer = fit(footer),
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2) - 1),
  })
  vim.wo[win].winhighlight = 'FloatBorder:ComposMint,FloatTitle:ComposAccent,FloatFooter:ComposMuted'
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].conceallevel = 0
  if opts.diff then
    local ns = api.nvim_create_namespace('compos.inline.diff')
    for i, line in ipairs(lines) do
      local hl = ({ ['+'] = 'DiffAdd', ['-'] = 'DiffDelete', ['@'] = 'Title' })[line:sub(1, 1)]
      if hl then
        api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { line_hl_group = hl })
      end
    end
  end
  local finished = false
  local function finish(accept)
    if finished then
      return
    end
    local value
    if accept then
      value = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
      if not value:find('%S') then
        return
      end
    end
    finished = true
    if api.nvim_win_is_valid(win) then
      if api.nvim_get_current_win() == win then
        vim.cmd.stopinsert()
      end
      api.nvim_win_close(win, true)
    end
    if done then
      done(api.nvim_get_current_win() == source and value or nil)
    end
  end
  api.nvim_create_autocmd('WinClosed', {
    pattern = tostring(win),
    once = true,
    callback = function()
      if not finished and done then
        finished = true
        done(nil)
      end
    end,
  })
  local function map(mode, lhs, accept)
    vim.keymap.set(mode, lhs, function()
      finish(accept)
    end, { buffer = buf, silent = true, nowait = true })
  end
  map('n', 'q', false)
  map('n', '<Esc>', false)
  if done then
    map('n', '<CR>', true)
    if opts.editable then
      map({ 'i', 'n' }, '<C-s>', true)
    end
  end
  if opts.prompt then
    vim.cmd.startinsert()
  end
  return win
end

return M
