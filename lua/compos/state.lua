local uv = vim.uv
local M = {}
local function location()
  local root = vim.fs.joinpath(vim.fn.stdpath('state'), 'compos.nvim')
  local name = vim.fn.sha256(require('compos.rpc').socket()):sub(1, 24)
  return root, vim.fs.joinpath(root, name .. '.json')
end

function M.load()
  local _, path = location()
  if vim.fn.filereadable(path) == 1 then
    local ok, st = pcall(function()
      return vim.json.decode(table.concat(vim.fn.readfile(path), '\n'))
    end)
    if ok and type(st) == 'table' and type(st.groups) == 'table' then
      return st
    end
  end
  return { groups = {} }
end

-- Save just navigation. The daemon remains authoritative for all work.
function M.save(st)
  local dir, path = location()
  if vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, 'p', 448)
  end
  local name = path .. '.' .. uv.os_getpid() .. '.tmp'
  local fd = uv.fs_open(name, 'w', 384)
  if not fd then
    return false
  end
  local content = vim.json.encode(st)
  local n = uv.fs_write(fd, content, 0)
  uv.fs_close(fd)
  if n == #content and uv.fs_rename(name, path) then
    return true
  end
  uv.fs_unlink(name)
  return false
end

function M.remember(s)
  if not s.group then
    return
  end
  local sel = s.selected
  s.memory.last = s.group.id
  s.memory.groups[s.group.id] = {
    tab = s.tab,
    selected = sel and sel.kind ~= 'file' and sel.kind ~= 'card' and { kind = sel.kind, id = sel.id } or nil,
  }
end

local open = { todo = true, inbox = true, doing = true, waiting = true, blocked = true, review = true }
function M.compute(s)
  local jobs = s.group and s.group.name == 'Job Applications'
  local bins = {
    Pending = {},
    Applied = {},
    Review = {},
    Tasks = {},
    Open = {},
    Closed = {},
    All = {},
    Files = s.files,
    Agents = s.chats,
    Projects = s.groups,
  }
  for _, t in ipairs(s.tasks) do
    local app = t.project == 'applications'
    jobs = jobs or app
    local category
    if app and t.applied then
      category = 'Applied'
    elseif t.state == 'cancelled' then
      category = 'Closed'
    elseif t.state == 'review' or (app and t.state == 'done') then
      category = 'Review'
    elseif open[t.state] then
      category = app and 'Pending' or 'Tasks'
    else
      category = 'Closed'
    end
    table.insert(bins[category], t)
    table.insert(bins.All, t)
    if open[t.state] and t.state ~= 'review' then
      table.insert(bins.Open, t)
    end
  end
  s.jobs = jobs
  s.tabs = jobs and { 'Pending', 'Applied', 'Review', 'Tasks', 'Agents', 'Files', 'Closed', 'All' }
    or { 'Open', 'Review', 'Agents', 'Files', 'Closed', 'All' }
  require('compos.dashboard').extend(s, bins)
  if s.narrow or #s.groups == 0 then
    table.insert(s.tabs, 1, 'Projects')
  end
  if not vim.tbl_contains(s.tabs, s.tab) then
    s.tab = jobs and 'Pending' or 'Open'
  end
  s.counts = {}
  for tab, rows in pairs(bins) do
    s.counts[tab] = #rows
  end
  local q = s.filter:lower()
  if s.tab == 'Files' then
    s.rows = require('compos.file_tree').visible(s.files, q)
    return
  end
  s.rows = {}
  for _, r in ipairs(bins[s.tab]) do
    local hay = {
      r.title or r.name or '',
      r.state or '',
      r.project or '',
      r.source or '',
      r.status or '',
      r.notes or '',
      r.summary or '',
      r.topic or '',
    }
    if q == '' or table.concat(hay, ' '):lower():find(q, 1, true) then
      s.rows[#s.rows + 1] = r
    end
  end
end
return M
