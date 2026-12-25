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
  local sel = s.restore or s.selected
  s.memory.last = s.group.id
  local keep = sel
    and (sel.kind == 'task' or sel.kind == 'chat' or sel.kind == 'group' or sel.kind == 'explore_item')
  s.memory.groups[s.group.id] = {
    tab = s.restore_tab or s.tab,
    selected = keep and { kind = sel.kind, id = sel.id } or nil,
  }
end

-- Filters, filenames and pane choices stay in this dashboard session only.
-- Preserve a pending restoration when stepping past a still-loading group.
function M.switch(s, target, requested)
  M.remember(s)
  s.workspace_views = s.workspace_views or {}
  if s.group and not s.workspace_layout then
    local win = s.page and vim.api.nvim_tabpage_is_valid(s.page) and vim.api.nvim_tabpage_get_win(s.page)
    local item = s.tab == 'Explore' and require('compos.explore').item(s)
    local photo = item and item.images[s.explore.photo]
    s.workspace_views[s.group.id] = {
      tab = s.restore_tab or s.tab,
      selected = s.restore or s.selected,
      pane = win and vim.b[vim.api.nvim_win_get_buf(win)].compos_pane or nil,
      zoom = s.zoom,
      show_detail = s.show_detail,
      filter = s.filter,
      expanded = s.expanded,
      show_hidden = s.show_hidden,
      chat_pinned = s.chat_pinned,
      active_chat_id = s.active_chat_id,
      listing = s.explore and s.explore.listing,
      photo = photo and photo.path,
      anchor = s.workspace_anchor or (s.md_doc and require('compos.md_context').anchor(s, s.md_doc.pane)),
    }
  end
  if not target or requested then
    return {}
  end
  local disk = s.memory.groups[target.id]
  return s.workspace_views[target.id]
    or (type(disk) == 'table' and { tab = disk.tab, selected = disk.selected } or {})
end

local open = { todo = true, inbox = true, doing = true, waiting = true, blocked = true, review = true }
function M.compute(s)
  local jobs = require('compos.config').is_jobs_workspace(s)
  local visible_chats, attached_hidden = {}, 0
  local starred, normal = {}, {}
  for _, c in ipairs(s.chats or {}) do
    if s.hide_attached and c.attached then
      attached_hidden = attached_hidden + 1
    elseif c.starred then
      starred[#starred + 1] = c
    else
      normal[#normal + 1] = c
    end
  end
  vim.list_extend(visible_chats, starred)
  vim.list_extend(visible_chats, normal)
  s.attached_hidden = attached_hidden
  local bins = {
    Pending = {},
    Applied = {},
    Review = {},
    Blocked = {},
    Tasks = {},
    Open = {},
    Closed = {},
    All = {},
    Files = s.files,
    Agents = visible_chats,
    Projects = s.groups,
  }
  jobs = jobs or vim.iter(s.tasks):any(function(t)
    return t.project == 'applications'
  end)
  local stalled = {}
  for _, row in ipairs(s.inbox_rows or {}) do
    if row.kind == 'stopped' and s.group and row.group == s.group.id then
      stalled[row.id] = true
    end
  end
  for _, t in ipairs(s.tasks) do
    t.stalled = t.state == 'doing' and stalled[t.id] or nil
    local category = require('compos.jobs').bucket(t, jobs)
    -- Filed questions keep the Tasks shortcut and appear under Blocked too.
    if t.state == 'blocked' and category ~= 'Blocked' then
      table.insert(bins.Blocked, t)
    end
    table.insert(bins[category], t)
    table.insert(bins.All, t)
    if open[t.state] and t.state ~= 'review' and category ~= 'Open' then
      table.insert(bins.Open, t)
    end
  end
  s.jobs = jobs
  s.tabs = jobs and { 'Pending', 'Applied', 'Review', 'Tasks', 'Agents', 'Files', 'Blocked', 'Closed', 'All' }
    or { 'Open', 'Review', 'Agents', 'Files', 'Closed', 'All', 'Blocked' }
  require('compos.dashboard').extend(s, bins)
  bins.Overview = {}
  bins.Graph = {}
  if jobs then
    table.insert(s.tabs, 'Overview')
    table.insert(s.tabs, 'Graph')
  else
    table.insert(s.tabs, 1, 'Overview')
    local research_idx
    for i, name in ipairs(s.tabs) do
      if name == 'Research' then
        research_idx = i
        break
      end
    end
    table.insert(s.tabs, (research_idx or 1) + 1, 'Graph')
  end
  if s.explore or s.tab == 'Explore' then
    bins.Explore = s.explore and s.explore.doc and s.explore.doc.items or {}
    table.insert(s.tabs, 'Explore')
  end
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
  s.counts.NeedsYou = s.inbox_count or 0
  s.counts.Inbox = #(s.inbox_rows or {})
  if s.tab == 'Explore' then
    s.rows = bins.Explore
    return
  end
  local q = s.filter:lower()
  if s.tab == 'Overview' or s.tab == 'Graph' then
    s.rows = {}
    return
  end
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
