-- Flagship center dashboard for Overview and global ALL OPS command mode.
-- Snapshot-only and strictly bounded to Neovim display cells (no RPC, no I/O
-- beyond existing workspace containment checks in dashboard_view/media).
local text = require('compos.view_text')
local files = require('compos.files')
local M = {}

local function present(v)
  return type(v) == 'string' and v:find('%S') ~= nil
end

local function clean(v, fallback)
  return present(v) and text.clean(v) or (fallback or '')
end

local function chat_title(c)
  local title = clean(c.title, 'Untitled chat')
  return title:gsub('^%*chat:.-:(%d+)%*$', 'Chat %1')
end

local function matches(selection, kind, id)
  return selection and selection.kind == kind and selection.id == id
end

local function entry(kind, id, label, extra)
  local e = { kind = kind, id = id, label = label }
  if extra then
    for k, v in pairs(extra) do
      e[k] = v
    end
  end
  return e
end

local function section(f, title, right, right_face)
  f:pair({ title:upper(), 'Section' }, right and { right, right_face or 'Muted' } or nil)
end

local function chat_badge(c)
  local st = clean(c.state, 'idle'):lower()
  if st == 'working' or st == 'running' then
    return '●', st, 'Cyan'
  elseif st == 'waiting' then
    return '◷', st, 'Violet'
  elseif st == 'blocked' or st == 'failed' then
    return '!', st, 'Error'
  elseif st == 'done' then
    return '✓', st, 'Mint'
  elseif st == 'archived' then
    return '◇', st, 'Muted'
  elseif st == 'stopped' then
    return '■', st, 'Muted'
  end
  return '○', st, 'Muted'
end

local function upcoming_meetings(s, limit)
  local agenda = s.meetings and s.meetings.agenda
  if type(agenda) ~= 'table' or #agenda == 0 then
    return {}
  end
  local now = os.time() - 3600
  local list = {}
  for _, ev in ipairs(agenda) do
    if type(ev) == 'table' and (tonumber(ev.start) or 0) >= now then
      list[#list + 1] = ev
    end
  end
  table.sort(list, function(a, b)
    local x, y = tonumber(a.start) or 0, tonumber(b.start) or 0
    if x ~= y then
      return x < y
    end
    return tostring(a.id or '') < tostring(b.id or '')
  end)
  if limit and #list > limit then
    return vim.list_slice(list, 1, limit)
  end
  return list
end

local function format_meeting_time(ts)
  ts = tonumber(ts)
  if not ts then
    return ''
  end
  local ok, formatted = pcall(os.date, '%b %d %H:%M', ts)
  return ok and formatted or ''
end

function M.hud_height(frame_height)
  return math.max(10, math.min(28, math.floor((tonumber(frame_height) or 30) * 0.58)))
end

local function reserve_hud(f, png)
  if type(png) ~= 'string' or #png > 16 * 1024 * 1024 or not vim.startswith(png, '\137PNG\r\n\26\n') then
    return false
  end
  local ok_media, media = pcall(require, 'compos.media')
  if not ok_media or not media.available() then
    return false
  end
  local height = M.hud_height(f.height)
  if height >= f.height then
    height = math.max(4, f.height - 4)
  end
  local desc = {
    slot = 'hud',
    path = nil,
    top = #f.lines + 1,
    height = height,
    png = png,
  }
  f.figures = f.figures or {}
  f.figures[#f.figures + 1] = desc
  if not f.figure then
    f.figure = desc
  end
  for _ = 1, height do
    f:line()
  end
  return true
end

function M.figures(s)
  local idx = s and s.intel
  local out, seen = {}, {}
  local function add(fig)
    if type(fig) == 'table' and type(fig.path) == 'string' and not seen[fig.path] then
      seen[fig.path] = true
      out[#out + 1] = fig
    end
  end
  if idx and type(idx.figures) == 'table' then
    for _, fig in ipairs(idx.figures) do
      add(fig)
    end
  end
  if #out == 0 then
    local ok, research = pcall(require, 'compos.research')
    if ok and type(research.figures) == 'function' then
      for _, r in ipairs(s and s.reports or {}) do
        for _, fig in ipairs(research.figures(r)) do
          add({
            path = fig.path,
            caption = fig.caption,
            report = r.id,
            title = r.title,
          })
        end
      end
    end
  end
  -- Also pick up local workspace images on Day 1 without requiring a report.
  local ok_r, research = pcall(require, 'compos.research')
  if ok_r and type(research.raster) == 'function' then
    for _, file in ipairs(s and s.files or {}) do
      if type(file) == 'table' and not file.dir and research.raster(file.path) then
        add({ path = file.path, caption = file.name, title = file.name })
      end
    end
  end
  return out
end

function M.selected_figure(s)
  local figs = M.figures(s)
  local pin = s.pinned_visual
  if
    pin
    and pin.path
    and s.group
    and (not pin.group or pin.group == s.group.id)
    and files.resolve(s.group, pin.path) == pin.path
  then
    local pos = 0
    for i, fig in ipairs(figs) do
      if fig.path == pin.path then
        pos = i
        break
      end
    end
    return {
      kind = 'pinned',
      path = pin.path,
      caption = pin.caption,
      report = pin.report,
      title = pin.title,
      idx = pos > 0 and pos or 1,
      total = math.max(1, #figs),
    }
  end
  if #figs > 0 then
    local idx = ((tonumber(s.figure_idx) or 1) - 1) % #figs + 1
    local fig = figs[idx]
    return {
      kind = 'report',
      path = fig.path,
      caption = fig.caption,
      report = fig.report,
      title = fig.title,
      idx = idx,
      total = #figs,
    }
  end
  local graph = s.graph_png
  if graph and type(graph.png) == 'string' and vim.startswith(graph.png, '\137PNG\r\n\26\n') then
    return {
      kind = 'graph',
      png = graph.png,
      caption = 'Live Ontology Graph · gG to inspect relations',
      title = 'Ontology Graph',
      idx = 1,
      total = 1,
    }
  end
end

local function telemetry_strip(f, s, idx)
  local working, waiting, blocked_chat = 0, 0, 0
  for _, c in ipairs(s.chats or {}) do
    local st = clean(c.state):lower()
    if st == 'working' or st == 'running' then
      working = working + 1
    elseif st == 'waiting' then
      waiting = waiting + 1
    elseif st == 'blocked' or st == 'failed' then
      blocked_chat = blocked_chat + 1
    end
  end
  local counts = s.counts or {}
  local inbox_n = s.inbox_count or 0
  local reports_n = #(s.reports or {})
  local stats = idx and idx.stats or {}
  local verified = stats.verified or 0
  local disputed = stats.disputed or 0
  local next_ev = upcoming_meetings(s, 1)[1]

  local chips = {
    {
      ('Agents %d● %d◷'):format(working, waiting),
      blocked_chat > 0 and 'Error' or working > 0 and 'Cyan' or 'Dim',
    },
    {
      ('Inbox %d!'):format(inbox_n),
      inbox_n > 0 and 'Warn' or 'Muted',
    },
    {
      s.jobs and ('Jobs %d/%d'):format(counts.Pending or 0, counts.Applied or 0)
        or ('Open %d · Rev %d'):format(counts.Open or 0, counts.Review or 0),
      (counts.Review or 0) > 0 and 'Warn' or 'Dim',
    },
  }
  if reports_n > 0 or verified > 0 or disputed > 0 then
    chips[#chips + 1] = { ('Reports %d'):format(reports_n), 'Cyan' }
    chips[#chips + 1] =
      { ('%d✓ %d✗'):format(verified, disputed), disputed > 0 and 'ConfLow' or 'ConfHigh' }
  end
  if next_ev then
    local when = format_meeting_time(next_ev.start)
    if when ~= '' then
      chips[#chips + 1] = { 'Next ' .. when, 'Violet' }
    end
  end

  local row, used = {}, 0
  local sep = '  │  '
  local sep_w = text.width(sep)
  for _, chip in ipairs(chips) do
    local cw = text.width(chip[1])
    local add = (#row > 0 and sep_w or 0) + cw
    if #row > 0 and used + add > f.width then
      f:line(row)
      row, used = {}, 0
      add = cw
    end
    if #row > 0 then
      row[#row + 1] = { sep, 'Rule' }
      used = used + sep_w
    end
    row[#row + 1] = { chip[1], chip[2] }
    used = used + cw
  end
  if #row > 0 then
    f:line(row)
  end
end

local function active_ops(f, s)
  local chats = s.chats or {}
  local active_n = 0
  local ranked = {}
  local priority = { blocked = 1, failed = 1, working = 2, running = 2, waiting = 3, observing = 4, idle = 5 }
  for i, c in ipairs(chats) do
    local st = clean(c.state):lower()
    if st == 'working' or st == 'running' then
      active_n = active_n + 1
    end
    ranked[#ranked + 1] = { c = c, p = priority[st] or 6, i = i }
  end
  table.sort(ranked, function(a, b)
    if a.p ~= b.p then
      return a.p < b.p
    end
    return a.i < b.i
  end)
  section(f, 'Active Operations', active_n > 0 and (active_n .. ' working') or tostring(#chats))
  if #ranked == 0 then
    f:line({ { '  No active agents · C to start a chat', 'Muted' } })
    return
  end
  local limit = math.min(#ranked, 6)
  for i = 1, limit do
    local c = ranked[i].c
    local glyph, st_label, face = chat_badge(c)
    local title = chat_title(c)
    local is_sel = matches(s.selected, 'chat', c.id)
    local is_docked = s.chat and s.chat.id == c.id
    local lead = is_docked and ('▸ ' .. glyph .. ' ') or ('  ' .. glyph .. ' ')
    local right = f.width >= 26 and { st_label, face } or nil
    f:pair(
      { title, is_sel and 'Title' or is_docked and 'Accent' or nil },
      right,
      entry('chat', c.id, title),
      is_sel,
      { lead, is_docked and 'Mint' or face }
    )
    if
      f.width >= 34
      and present(c.message)
      and (st_label == 'working' or st_label == 'waiting' or st_label == 'blocked')
    then
      f:line({ { '    ' .. text.fit(clean(c.message), math.max(0, f.width - 4)), 'Muted' } }, nil, is_sel)
    end
  end
  if #ranked > limit then
    f:line({ { ('  … %d more in Agents'):format(#ranked - limit), 'Muted' } })
  end
end

local function visual_hero(f, s, idx)
  local hero = M.selected_figure(s)
  local cards = require('compos.dashboard_view')
  if not hero then
    local stats = idx and idx.stats or {}
    local en, cl, br, co =
      stats.entities or 0, stats.claims or 0, stats.bridges or 0, stats.contradictions or 0
    local has_intel = en > 0 or cl > 0
    section(f, 'Visual Intel', has_intel and 'gG graph' or nil)
    if has_intel then
      local function plural(n, one, many)
        return ('%d %s'):format(n, n == 1 and one or many)
      end
      f:line({
        {
          ('  %s · %s · %s · %s'):format(
            plural(en, 'entity', 'entities'),
            plural(cl, 'claim', 'claims'),
            plural(br, 'bridge', 'bridges'),
            plural(co, 'conflict', 'conflicts')
          ),
          'Dim',
        },
      })
      f:line({ { '  Press gG to open the Ontology Graph & Evidence Matrix', 'Muted' } })
    else
      f:line({ { '  No report figures yet · Press D in Research to generate one', 'Muted' } })
    end
    return
  end
  local tag
  if hero.kind == 'pinned' then
    tag = f.width >= 48 and ('★ PINNED · P unpin · [%d/%d]'):format(hero.idx, hero.total) or '★ PINNED'
  elseif hero.kind == 'graph' then
    tag = f.width >= 40 and 'LIVE GRAPH · gG' or 'GRAPH'
  else
    tag = f.width >= 52 and ('[%d/%d] · [f/]f · P pin · z zoom'):format(hero.idx, hero.total)
      or ('[%d/%d]'):format(hero.idx, hero.total)
  end
  section(f, 'Visual Intel', tag, hero.kind == 'pinned' and 'Bridge' or 'Muted')
  if present(hero.title) and f.width >= 24 then
    f:line({ { '  ' .. clean(hero.title), 'PanelHeader' } })
  end
  local caption = hero.caption
  if not cards.reserve_figure(f, hero.path, caption, s.group, 'primary', hero.png) then
    if caption then
      f:wrap(caption, 'Dim', '  ')
    end
  end
end

local function intel_briefing(f, s, idx)
  local claims = idx and idx.claims or {}
  local bridges = idx and idx.bridges or {}
  local hint = f.width >= 46 and 'K dossier · X red-team' or nil
  section(f, 'Intelligence Briefing', hint)
  if #claims == 0 and #bridges == 0 then
    f:line({ { '  No structured claims or bridges yet · gG for Graph', 'Muted' } })
    return
  end
  local cards = require('compos.dashboard_view')
  local claim_limit = math.min(#claims, 4)
  for i = 1, claim_limit do
    local c = claims[i]
    local st = clean(c.status, 'unverified'):lower()
    local glyph = st == 'verified' and '✓' or st == 'disputed' and '✗' or '?'
    local gface = st == 'verified' and 'ConfHigh' or st == 'disputed' and 'ConfLow' or 'ConfMid'
    local badge = st == 'disputed' and { ' DISPUTED ', 'ConflictBadge' }
      or (f.width >= 28 and { st:upper(), gface } or nil)
    local is_sel = matches(s.selected, 'claim', c.id)
    local label = clean(c.text, 'Claim')
    f:pair(
      { label, st == 'disputed' and 'Title' or nil },
      badge,
      entry('claim', c.id, label, { report = c.report }),
      is_sel,
      { '  ' .. glyph .. ' ', gface }
    )
    if type(c.confidence) == 'number' and f.width >= 26 then
      local face = st == 'disputed' and 'ConfLow'
        or (c.confidence >= 0.75 and 'ConfHigh' or c.confidence >= 0.45 and 'ConfMid' or 'ConfLow')
      cards.confidence_bar(f, '  conf', c.confidence, 1, face)
    end
    if present(c.counter) then
      f:wrap('✗ Counter: ' .. clean(c.counter), 'ConflictBg', '    ')
    end
  end
  local bridge_limit = math.min(#bridges, 4)
  if bridge_limit > 0 then
    if claim_limit > 0 then
      f:line()
    end
    for i = 1, bridge_limit do
      local b = bridges[i]
      local is_sel = matches(s.selected, 'bridge', b.id)
      local label = clean(b.label or b.name, 'Entity bridge')
      local right
      if f.width >= 38 and type(b.surfaces) == 'table' and #b.surfaces >= 2 then
        right = { b.surfaces[1] .. ' ↔ ' .. b.surfaces[2], 'Muted' }
      elseif f.width >= 24 and present(b.via) then
        right = { b.via, 'Muted' }
      end
      f:pair(
        { label, 'Bridge' },
        right,
        entry('bridge', b.id, label, { target = b.a }),
        is_sel,
        { '  ⟁ ', 'Bridge' }
      )
    end
  end
end

local function priority_attention(f, s)
  local urgent = {}
  for _, t in ipairs(s.tasks or {}) do
    if t.state == 'blocked' or t.state == 'review' or t.stalled then
      urgent[#urgent + 1] = t
    end
  end
  local events = upcoming_meetings(s, 2)
  section(
    f,
    'Priority Attention',
    #urgent > 0 and tostring(#urgent) or nil,
    #urgent > 0 and 'Warn' or 'Muted'
  )
  if #urgent == 0 and #events == 0 then
    f:line({ { '  No blockers, reviews or upcoming meetings', 'Muted' } })
    return
  end
  local limit = math.min(#urgent, 4)
  for i = 1, limit do
    local t = urgent[i]
    local is_sel = matches(s.selected, 'task', t.id)
    local stuck = t.state == 'blocked' or t.stalled
    local label = clean(t.title, 'Untitled task')
    local badge = stuck and (t.stalled and 'stopped' or 'blocked') or 'review'
    f:pair(
      { label, is_sel and 'Title' or nil },
      f.width >= 24 and { badge, stuck and 'Error' or 'Warn' } or nil,
      entry('task', t.id, label),
      is_sel,
      { stuck and '  ! ' or '  ◐ ', stuck and 'Error' or 'Warn' }
    )
  end
  for _, ev in ipairs(events) do
    local ev_id = ev.id and ('event-' .. vim.fn.sha256(tostring(ev.id))) or ''
    local label = clean(ev.title, 'Meeting')
    local when = format_meeting_time(ev.start)
    local is_sel = ev_id ~= '' and matches(s.selected, 'meeting_jump', ev_id)
    f:pair(
      { label, is_sel and 'Title' or nil },
      when ~= '' and f.width >= 26 and { when, 'Violet' } or nil,
      ev_id ~= '' and entry('meeting_jump', ev_id, label) or nil,
      is_sel,
      { '  ◈ ', 'Violet' }
    )
  end
end

local function workspace_artifacts(f, s)
  local rows, seen = {}, {}
  local ok_r, research = pcall(require, 'compos.research')
  local ok_d, documents = pcall(require, 'compos.documents')
  for _, r in ipairs(s.reports or {}) do
    if r.id and not seen['report:' .. r.id] then
      seen['report:' .. r.id] = true
      rows[#rows + 1] = {
        kind = 'report_jump',
        id = r.id,
        title = clean(r.title, r.id),
        badge = r.image and '▧ REPORT' or '▤ REPORT',
        face = 'Cyan',
      }
    end
  end
  for _, file in ipairs(s.files or {}) do
    if type(file) == 'table' and not file.dir and file.path and not seen[file.path] then
      local is_img = ok_r and type(research.raster) == 'function' and research.raster(file.path)
      local doc_kind = ok_d and type(documents.kind) == 'function' and documents.kind(file)
      local is_md = type(file.name) == 'string' and file.name:lower():match('%.md$')
      if is_img or doc_kind or is_md then
        seen[file.path] = true
        rows[#rows + 1] = {
          kind = 'artifact',
          id = file.id or file.path,
          path = file.path,
          title = clean(file.name, file.path),
          badge = is_img and 'IMAGE' or doc_kind and doc_kind:upper() or 'DOC',
          face = is_img and 'Bridge' or doc_kind == 'pdf' and 'Violet' or 'Dim',
        }
      end
    end
  end
  if #rows == 0 then
    return
  end
  f:line()
  section(f, 'Workspace Artifacts', tostring(#rows))
  local limit = math.min(#rows, 4)
  for i = 1, limit do
    local item = rows[i]
    local is_sel = matches(s.selected, item.kind, item.id)
    f:pair(
      { item.title, is_sel and 'Title' or nil },
      f.width >= 26 and { item.badge, item.face } or nil,
      entry(item.kind, item.id, item.title, { path = item.path }),
      is_sel,
      { '  ◈ ', item.face }
    )
  end
end

local function all_ops(f, s, has_hud)
  local groups = s.groups or {}
  local inbox_rows = s.inbox_rows or {}
  local needs, tech = s.inbox_count or 0, math.max(0, #inbox_rows - (s.inbox_count or 0))
  local by_group = {}
  for _, row in ipairs(inbox_rows) do
    local gid = row.group or ''
    local bucket = by_group[gid] or { needs = 0, tech = 0 }
    if row.technical then
      bucket.tech = bucket.tech + 1
    else
      bucket.needs = bucket.needs + 1
    end
    by_group[gid] = bucket
  end
  if has_hud then
    f:line()
  else
    local strip = {
      { '◉ ALL OPS', 'PanelHeader' },
      { '  │  ', 'Rule' },
      { ('%d spaces'):format(#groups), 'Cyan' },
      { '  │  ', 'Rule' },
      { ('%d need you'):format(needs), needs > 0 and 'Warn' or 'Muted' },
    }
    if tech > 0 and f.width >= 42 then
      strip[#strip + 1] = { '  │  ', 'Rule' }
      strip[#strip + 1] = { ('%d technical'):format(tech), 'Error' }
    end
    f:line(strip)
    f:line()
  end
  section(f, 'Workspace Command Roster', tostring(#groups))
  if #groups == 0 then
    f:line({ { '  No workspaces · Press o to add a folder', 'Muted' } })
  else
    for _, g in ipairs(groups) do
      local active = s.group and s.group.id == g.id
      local is_sel = matches(s.selected, 'group', g.id)
      local counts = by_group[g.id]
      local badge
      if counts and (counts.needs > 0 or counts.tech > 0) then
        local bits = {}
        if counts.needs > 0 then
          bits[#bits + 1] = counts.needs .. '!'
        end
        if counts.tech > 0 then
          bits[#bits + 1] = counts.tech .. '×'
        end
        badge = { table.concat(bits, ' '), counts.tech > 0 and 'Error' or 'Warn' }
      elseif active and f.width >= 26 then
        badge = { 'active', 'Mint' }
      end
      local title = clean(g.name, 'Untitled workspace')
      f:pair(
        { title, is_sel and 'Title' or active and 'Accent' or nil },
        f.width >= 22 and badge or nil,
        entry('group', g.id, title),
        is_sel or active,
        { active and '  ▸ ' or '    ', active and 'Mint' or 'Muted' }
      )
    end
  end
  if #inbox_rows > 0 or not has_hud then
    f:line()
    section(f, 'Global Attention Queue', tostring(#inbox_rows))
    if #inbox_rows == 0 then
      f:line({ { '  Nothing waiting across workspaces', 'Muted' } })
    else
      local limit = math.min(#inbox_rows, has_hud and 6 or 10)
      for i = 1, limit do
        local row = inbox_rows[i]
        local is_sel = matches(s.selected, 'inbox_jump', row.key)
        local label = clean(row.title, 'Untitled')
        local ws = clean(row.workspace)
        local prefix = (f.width >= 40 and ws ~= '') and (ws .. ' · ') or ''
        f:pair(
          { prefix .. label, is_sel and 'Title' or nil },
          f.width >= 24 and { clean(row.label, 'Alert'), row.face or 'Warn' } or nil,
          entry('inbox_jump', row.key, label),
          is_sel,
          { row.technical and '  × ' or '  ! ', row.face or 'Warn' }
        )
      end
      if #inbox_rows > limit then
        f:line({ { ('  … %d more · Press gb for full inbox'):format(#inbox_rows - limit), 'Muted' } })
      end
    end
  end
  if not has_hud and s.group then
    f:line()
    section(f, 'Active Workspace Telemetry', clean(s.group.name))
    telemetry_strip(f, s, s.intel)
  end
  if f.height >= 16 then
    f:line()
    f:line({ { 'Enter open · gO workspace Overview · gG Graph · gb inbox · z zoom', 'Muted' } })
  end
end

function M.board(f, s)
  local hud = type(s.hud_png) == 'table' and s.hud_png or nil
  local mode_match = hud and (hud.all_ops == nil or hud.all_ops == (s.all_ops == true))
  local hud_bytes = mode_match and hud.png or nil
  local has_hud = hud_bytes and reserve_hud(f, hud_bytes) or false
  if s.all_ops then
    return all_ops(f, s, has_hud)
  end
  local idx = s.intel
  if has_hud then
    f:line()
  else
    telemetry_strip(f, s, idx)
    if f.height >= 16 then
      f:rule()
    else
      f:line()
    end
  end
  active_ops(f, s)
  -- Show standalone hero only when HUD PNG is unavailable AND a real raster exists.
  if not has_hud and M.selected_figure(s) then
    f:line()
    visual_hero(f, s, idx)
  end
  local urgent = {}
  for _, t in ipairs(s.tasks or {}) do
    if t.state == 'blocked' or t.state == 'review' or t.stalled then
      urgent[#urgent + 1] = t
    end
  end
  local has_attention = #urgent > 0 or #upcoming_meetings(s, 1) > 0
  if has_attention or not has_hud then
    f:line()
    priority_attention(f, s)
  end
  local claims = idx and idx.claims or {}
  local bridges = idx and idx.bridges or {}
  if #claims > 0 or #bridges > 0 then
    f:line()
    intel_briefing(f, s, idx)
  end
  workspace_artifacts(f, s)
  if f.height >= 18 then
    f:line()
    f:line({
      { 'gG Graph · gp Pin Chat · gA All Ops · [a/]a Chat · [f/]f Fig · z Zoom · ? Keys', 'Muted' },
    })
  end
end

return M
