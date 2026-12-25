-- Only Compos windows opt in to these groups. Preserve the user's colorscheme.
local palette = {
  deep = '#0b1115',
  paper = '#10171c',
  surface = '#151f26',
  bar = '#182229',
  active = '#1b2a33',
  cursor = '#20343e',
  pill = '#22333d',
  card_border = '#233540',
  border = '#324955',
  conflict_bg = '#2a1920',
  diff_add = '#152824',
  text = '#d7e2e8',
  white = '#f2f4f8',
  dim = '#a2bac6',
  muted = '#829ba9',
  mint = '#72e2c2',
  cyan = '#62d4e8',
  blue = '#8cb6ff',
  violet = '#cbb9e9',
  warn = '#ebd2a2',
  bridge = '#f3c873',
  err = '#eda0aa',
  link = '#91e7f4',
  code = '#b3f6c0',
}

local M = {
  palette = palette,
  winhighlight = table.concat({
    'Normal:ComposNormal',
    'NormalNC:ComposNormal',
    'EndOfBuffer:ComposEnd',
    'WinSeparator:ComposSeparator',
    'CursorLine:ComposCursor',
    'StatusLine:ComposStatus',
    'StatusLineNC:ComposStatusDim',
    'WinBar:ComposZoomBar',
    'WinBarNC:ComposStatusDim',
  }, ','),
}

local function colors()
  local p = palette
  local groups = {
    -- Core obsidian surfaces & controls
    Normal = { fg = p.text, bg = p.paper },
    End = { fg = p.paper, bg = p.paper },
    Separator = { fg = p.border, bg = p.paper },
    Rule = { fg = p.border },
    Cursor = { bg = p.cursor },
    Active = { bg = p.active },
    Status = { fg = p.text, bg = p.bar },
    StatusKey = { fg = p.mint, bg = p.bar, bold = true },
    StatusDim = { fg = p.muted, bg = p.bar },
    BarAlert = { fg = p.err, bg = p.bar, bold = true },
    StatusActive = { fg = p.paper, bg = p.mint, bold = true },
    AppFocus = { fg = p.paper, bg = p.bridge, bold = true },
    Accent = { fg = p.mint, bold = true },
    Title = { fg = p.white, bold = true },
    Section = { fg = p.dim, bold = true },
    Tab = { fg = p.paper, bg = p.mint, bold = true },
    Dim = { fg = p.dim },
    Muted = { fg = p.muted },
    Mint = { fg = p.mint },
    Cyan = { fg = p.cyan },
    Blue = { fg = p.blue },
    Violet = { fg = p.violet },
    Warn = { fg = p.warn },
    Error = { fg = p.err },
    Link = { fg = p.link, underline = true },
    Code = { fg = p.code },

    -- Telemetry, surfaces & focus zoom pills
    ZoomBar = { fg = p.text, bg = p.bar },
    ZoomPill = { fg = p.dim, bg = p.pill },
    ZoomPillActive = { fg = p.paper, bg = p.mint, bold = true },
    ZoomAlert = { fg = p.err, bg = p.pill, bold = true },
    BadgeMint = { fg = p.paper, bg = p.mint, bold = true },
    BadgeWarn = { fg = p.paper, bg = p.warn, bold = true },
    BadgeError = { fg = p.paper, bg = p.err, bold = true },
    BadgeCyan = { fg = p.paper, bg = p.cyan, bold = true },
    PanelHeader = { fg = p.white, bg = p.surface, bold = true },
    Surface = { fg = p.text, bg = p.surface },
    Cell = { fg = p.white, bg = p.pill, underline = true, bold = true },

    -- Epistemic / OSINT intelligence semantics
    ConfHigh = { fg = p.mint, bold = true },
    ConfMid = { fg = p.warn, bold = true },
    ConfLow = { fg = p.err, bold = true },
    ConflictBg = { fg = p.text, bg = p.conflict_bg },
    ConflictBadge = { fg = p.paper, bg = p.err, bold = true },
    Bridge = { fg = p.bridge, bold = true },
    EntityTag = { fg = p.cyan, bg = p.bar, bold = true },
    Sparkline = { fg = p.cyan },
    GraphNode = { fg = p.white, bg = p.pill, bold = true },
    GraphEdge = { fg = p.border },
    DiffAdd = { fg = p.mint, bg = p.diff_add },
    DiffDel = { fg = p.err, bg = p.conflict_bg },
  }
  -- Keep the controls legible over SSH and in terminals without true color.
  local indexed = {
    [p.paper] = 233,
    [p.surface] = 234,
    [p.bar] = 235,
    [p.active] = 236,
    [p.cursor] = 237,
    [p.pill] = 237,
    [p.border] = 239,
    [p.conflict_bg] = 52,
    [p.diff_add] = 23,
    [p.text] = 252,
    [p.white] = 255,
    [p.dim] = 250,
    [p.muted] = 246,
    [p.mint] = 115,
    [p.cyan] = 80,
    [p.blue] = 111,
    [p.violet] = 183,
    [p.warn] = 223,
    [p.bridge] = 221,
    [p.err] = 211,
    [p.link] = 117,
    [p.code] = 157,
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
