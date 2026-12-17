-- Only Compos windows opt in to these groups. Preserve the user's colorscheme.
local M = {
  winhighlight = table.concat({
    'Normal:ComposNormal',
    'NormalNC:ComposNormal',
    'EndOfBuffer:ComposEnd',
    'WinSeparator:ComposSeparator',
    'CursorLine:ComposCursor',
    'StatusLine:ComposStatus',
    'StatusLineNC:ComposStatusDim',
  }, ','),
}

local function colors()
  local paper, bar, border = '#10171c', '#182229', '#324955'
  local mint, cyan, white = '#72e2c2', '#62d4e8', '#f2f4f8'
  local text, dim, muted = '#d7e2e8', '#a2bac6', '#829ba9'
  local groups = {
    Normal = { fg = text, bg = paper },
    End = { fg = paper, bg = paper },
    Separator = { fg = border, bg = paper },
    Rule = { fg = border },
    Cursor = { bg = '#20343e' },
    Active = { bg = '#1b2a33' },
    Status = { fg = text, bg = bar },
    StatusKey = { fg = mint, bg = bar, bold = true },
    StatusDim = { fg = muted, bg = bar },
    BarAlert = { fg = '#eda0aa', bg = bar, bold = true },
    StatusActive = { fg = paper, bg = mint, bold = true },
    Accent = { fg = mint, bold = true },
    Title = { fg = white, bold = true },
    Section = { fg = dim, bold = true },
    Tab = { fg = paper, bg = mint, bold = true },
    Dim = { fg = dim },
    Muted = { fg = muted },
    Mint = { fg = mint },
    Cyan = { fg = cyan },
    Blue = { fg = '#8cb6ff' },
    Violet = { fg = '#cbb9e9' },
    Warn = { fg = '#ebd2a2' },
    Error = { fg = '#eda0aa' },
    Link = { fg = '#91e7f4', underline = true },
    Code = { fg = '#b3f6c0' },
  }
  -- Keep the controls legible over SSH and in terminals without true color.
  local indexed = {
    [paper] = 233,
    [bar] = 235,
    [border] = 239,
    ['#20343e'] = 237,
    ['#1b2a33'] = 236,
    [text] = 252,
    [white] = 255,
    [dim] = 250,
    [muted] = 246,
    [mint] = 115,
    [cyan] = 80,
    ['#8cb6ff'] = 111,
    ['#cbb9e9'] = 183,
    ['#ebd2a2'] = 223,
    ['#eda0aa'] = 211,
    ['#91e7f4'] = 117,
    ['#b3f6c0'] = 157,
  }
  for name, opts in pairs(groups) do
    opts.ctermfg, opts.ctermbg = indexed[opts.fg], indexed[opts.bg]
    opts.default = true
    vim.api.nvim_set_hl(0, 'Compos' .. name, opts)
  end
end

local ready
function M.setup()
  if ready then
    return
  end
  local group = vim.api.nvim_create_augroup('ComposHighlights', { clear = true })
  vim.api.nvim_create_autocmd('ColorScheme', { group = group, callback = colors })
  colors()
  ready = true
end

return M
