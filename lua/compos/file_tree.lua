-- The board keeps its own expansion state. A separate Snacks picker can
-- browse the same folder without taking over the board or changing its cwd.
local files = require('compos.files')
local M = {}
local picker

local function explorer()
  if picker == nil then
    local ok, snacks = pcall(require, 'snacks')
    picker = ok and { opts = snacks.picker.config.get({ source = 'explorer' }) } or false
  end
  return picker
end

local function decorate(row)
  local p = explorer()
  if not p then
    row.icon = row.dir and (row.open and '▾' or '▸') or '·'
    return
  end
  local icons = p.opts.icons.files
  if row.dir then
    row.icon = vim.trim(row.open and icons.dir_open or icons.dir)
  else
    local icon, hl = Snacks.util.icon(row.name, 'file', { fallback = icons })
    row.icon, row.icon_hl = vim.trim(icon), hl
  end
end

local function badges(rows)
  local tree = require('snacks.explorer.tree')
  local git = require('snacks.picker.source.git')
  local icons = picker.opts.icons.git
  for _, row in ipairs(rows) do
    local node = tree:node(row.path)
    local xy = node and node.status or (row.parent and row.parent.inherited)
    row.inherited = node and node.dir_status or (row.parent and row.parent.inherited)
    row.badge, row.tint = nil, nil
    if xy and xy ~= '!!' then
      local ok, status = pcall(git.git_status, xy)
      if ok then
        local kind = status.unmerged and 'unmerged' or status.staged and 'staged' or status.status
        row.badge = vim.trim(icons[kind] or xy)
        row.tint = ({ unmerged = 'Error', staged = 'Mint', added = 'Mint', untracked = 'Cyan' })[kind]
          or 'Warn'
      end
    end
  end
end

function M.reload(s, force)
  local root, err = files.resolve(s.group)
  s.files, s.hidden_count, s.error = {}, 0, nil
  if not root then
    s.error = err
    return
  end
  local rows = s.files
  local function visit(path, parent)
    local children, hidden, problem = files.children(path, s.show_hidden)
    s.hidden_count = s.hidden_count + hidden
    if problem then
      s.error = problem
    end
    for _, row in ipairs(children) do
      row.parent = parent
      row.open = row.dir and s.expanded[row.path] or false
      decorate(row)
      rows[#rows + 1] = row
      -- An expanded directory may have been replaced by a symlink.
      if row.open and files.resolve(s.group, row.path) == row.path then
        visit(row.path, row)
      end
    end
  end
  visit(root)
  if not explorer() or not Snacks.git.get_root(root) then
    return
  end
  badges(rows)
  local generation = s.generation
  require('snacks.explorer.git').update(root, {
    ttl = 4,
    force = force,
    untracked = true,
    on_update = function()
      if s.generation == generation and s.tab == 'Files' and s:active() then
        badges(s.files)
        s:draw('board')
      end
    end,
  })
end

-- Preserve parents on filtering. Compute guide elbows from visible siblings,
-- so the final matching leaf always ends its branch.
function M.visible(rows, query)
  local visible, last = {}, {}
  local result = {}
  for i = #rows, 1, -1 do
    local row = rows[i]
    if visible[row] or query == '' or row.name:lower():find(query, 1, true) then
      visible[row] = true
      if row.parent then
        visible[row.parent] = true
      end
      local parent = row.parent or rows
      row.last = not last[parent]
      last[parent] = true
    end
  end
  for _, row in ipairs(rows) do
    if visible[row] then
      result[#result + 1] = row
    end
  end
  return result
end

function M.guides(row)
  if explorer() then
    return Snacks.picker.format.tree(row, picker)[1][1]
  end
  local line = ''
  while row and row.parent do
    line = (line == '' and (row.last and '└╴' or '├╴') or row.last and '  ' or '│ ') .. line
    row = row.parent
  end
  return line
end

function M.toggle(s)
  local row = s.file
  s.expanded[row.path] = not row.open or nil
  s.filter, s.notice = '', nil
  M.reload(s)
  s:render()
end

function M.horizontal(s, right)
  local row = s.file
  if not row then
    return
  end
  if row.dir and row.open ~= right then
    return M.toggle(s)
  end
  local target = row.parent
  if right then
    target = vim.iter(s.rows):find(function(r)
      return r.parent == row
    end)
  end
  if target then
    s:select({ kind = 'file', id = target.id })
    s:render()
  end
end

return M
