-- Graph tab view: Palantir ontology graph (PNG via html-preview when ready,
-- crisp Unicode connector fallback otherwise), 2-hop entity inspector,
-- cross-surface bridges, selectable entity directory, and Evidence Matrix.
local intel = require('compos.intel')
local text = require('compos.view_text')
local cards = require('compos.dashboard_view')
local M = {}

local cell_glyph = {
  yes = { '✓', 'ConfHigh' },
  no = { '✗', 'ConfLow' },
  partial = { '~', 'ConfMid' },
  unknown = { '?', 'Muted' },
}

local function matches(selection, kind, id)
  return selection and selection.kind == kind and selection.id == id
end

local function section(f, title, right, face)
  f:line()
  f:pair({ title, 'Section' }, right and { right, face or 'Muted' })
end

local function graph_png_bytes(graph_png)
  if type(graph_png) == 'string' then
    return graph_png
  end
  if type(graph_png) == 'table' and type(graph_png.png) == 'string' then
    return graph_png.png
  end
end

local function resolve_focus(index, s)
  if s.graph_focus and index.by_id[s.graph_focus] then
    return s.graph_focus
  end
  local sel = s.selected
  if sel and sel.id and index.by_id[sel.id] then
    if sel.kind == 'entity' or sel.kind == 'claim' or sel.kind == 'bridge' then
      return sel.id
    end
  end
  return intel.default_focus(index)
end

local function unicode_fallback(f, index, focus_id, note)
  if note then
    f:line({ { '  ' .. note, 'Muted' } })
  end
  local target = focus_id and index.by_id[focus_id]
  if target and target.kind == 'bridge' then
    target = index.by_id[target.a]
  end
  if not target then
    f:line({ { '  No entities indexed yet.', 'Muted' } })
    return
  end
  local rels = intel.relations(index, target.id)
  if f.width >= 54 and #rels >= 2 then
    -- Compact 2D boxed topology: left satellites ─ [TARGET] ─ right satellites.
    local left_r, right_r = {}, {}
    for i = 1, math.min(#rels, 6) do
      if i % 2 == 1 then
        right_r[#right_r + 1] = rels[i]
      else
        left_r[#left_r + 1] = rels[i]
      end
    end
    local box_w = math.min(20, math.floor((f.width - 14) / 3))
    local mid_w = math.min(22, math.max(12, f.width - 2 * box_w - 10))
    local function fitbox(s)
      local t = text.fit(text.clean(s), box_w - 2)
      return t .. string.rep(' ', math.max(0, box_w - 2 - text.width(t)))
    end
    local function sat_lines(r)
      if not r then
        return { string.rep(' ', box_w), string.rep(' ', box_w), string.rep(' ', box_w) }
      end
      local head = (r.node.kind or 'node'):upper()
      local line1 = '┌' .. string.rep('─', box_w - 2) .. '┐'
      local line2 = '│' .. fitbox(r.node.name) .. '│'
      local line3 = '└' .. fitbox(head) .. '┘'
      return { line1, line2, line3 }
    end
    local rows = math.max(#left_r, #right_r)
    local mid_row = math.ceil(rows / 2)
    local t_title = text.fit(text.clean(target.name), mid_w - 2)
    t_title = t_title .. string.rep(' ', math.max(0, mid_w - 2 - text.width(t_title)))
    local t_kind = text.fit('TARGET · ' .. (target.kind or 'node'):upper(), mid_w - 2)
    t_kind = t_kind .. string.rep(' ', math.max(0, mid_w - 2 - text.width(t_kind)))
    for i = 1, rows do
      local lb = sat_lines(left_r[i])
      local rb = sat_lines(right_r[i])
      local lr = left_r[i]
      local rr = right_r[i]
      local lhl = lr and (lr.edge.conflict and 'ConfLow' or lr.edge.type == 'BRIDGE' and 'Bridge' or 'Cyan')
        or 'GraphEdge'
      local rhl = rr and (rr.edge.conflict and 'ConfLow' or rr.edge.type == 'BRIDGE' and 'Bridge' or 'Cyan')
        or 'GraphEdge'
      local lc = lr
          and (lr.edge.conflict and '┄✗┄' or lr.edge.type == 'BRIDGE' and '┄⟁┄' or '───')
        or '   '
      local rc = rr
          and (rr.edge.conflict and '┄✗┄' or rr.edge.type == 'BRIDGE' and '┄⟁┄' or '───')
        or '   '
      local lconn = lr and (i == mid_row and lc or (i < mid_row and '──┐' or '──┘')) or '   '
      local rconn = rr and (i == mid_row and rc or (i < mid_row and '┌──' or '└──')) or '   '
      local top_mid = i == mid_row and ('┌' .. string.rep('─', mid_w - 2) .. '┐')
        or string.rep(' ', mid_w)
      local mid_mid = i == mid_row and ('│' .. t_title .. '│') or string.rep(' ', mid_w)
      local bot_mid = i == mid_row and ('└' .. t_kind .. '┘') or string.rep(' ', mid_w)
      local mid_hl = i == mid_row and 'Mint' or 'GraphEdge'
      f:line({
        '  ',
        { lb[1], lhl },
        { '   ', 'GraphEdge' },
        { top_mid, mid_hl },
        { '   ', 'GraphEdge' },
        { rb[1], rhl },
      })
      f:line({
        '  ',
        { lb[2], lhl },
        { lconn, lhl },
        { mid_mid, i == mid_row and 'Title' or mid_hl },
        { rconn, rhl },
        { rb[2], rhl },
      })
      f:line({
        '  ',
        { lb[3], lhl },
        { '   ', 'GraphEdge' },
        { bot_mid, mid_hl },
        { '   ', 'GraphEdge' },
        { rb[3], rhl },
      })
    end
    if #rels > 6 then
      f:line({ { ('  ┄ +%d more direct relations'):format(#rels - 6), 'Muted' } })
    end
    return
  end
  local tag = ' ' .. (target.kind or 'node'):upper() .. ' '
  f:line({
    { '  ▸ ', 'Mint' },
    { tag, 'EntityTag' },
    { ' ', '' },
    { text.clean(target.name), 'Title' },
    target.conflict and { '  ✗ DISPUTED', 'ConfLow' }
      or target.bridged and { '  ⟁ BRIDGED', 'Bridge' }
      or '',
  })
  local limit = math.min(#rels, 8)
  for i = 1, limit do
    local r = rels[i]
    local branch = i == limit and '  └─ ' or '  ├─ '
    local edge_hl = r.edge.conflict and 'ConfLow' or r.edge.type == 'BRIDGE' and 'Bridge' or 'GraphEdge'
    local conn = r.edge.conflict and '┄✗ ' or r.edge.type == 'BRIDGE' and '┄⟁ ' or '─ '
    local rel_label = r.edge.conflict and 'CONTRADICTS' or r.edge.type
    f:line({
      { branch, 'GraphEdge' },
      { conn .. rel_label .. '  ', edge_hl },
      { text.clean(r.node.name), r.edge.conflict and 'ConflictBg' or 'Cyan' },
      { '  ' .. (r.node.surface or ''), 'Muted' },
    })
  end
  if #rels > limit then
    f:line({ { ('     ┄ +%d more direct relations'):format(#rels - limit), 'Muted' } })
  elseif #rels == 0 then
    f:line({ { '  └─ isolated node (no relations yet)', 'Muted' } })
  end
end

local function inspector(f, index, focus_id)
  local node = focus_id and index.by_id[focus_id]
  if not node then
    return
  end
  if node.kind == 'bridge' then
    node = index.by_id[node.a] or node
  end
  section(f, 'FOCUSED INSPECTOR', 'K dossier · X red-team · G brief')
  local tag = ' ' .. (node.kind or 'node'):upper() .. ' '
  local right = node.conflict and { ' DISPUTED ', 'ConflictBadge' }
    or node.bridged and { ' ⟁ BRIDGE ', 'Bridge' }
    or { node.surface or '', 'Dim' }
  f:pair({ text.clean(node.name), 'Title' }, right, nil, false, { tag .. ' ', 'EntityTag' })
  local meta = {}
  if node.role and node.role ~= '' then
    meta[#meta + 1] = node.role
  end
  if node.org and node.org ~= '' then
    meta[#meta + 1] = node.org
  end
  if #meta > 0 then
    f:wrap(table.concat(meta, ' · '), 'Dim', '  ')
  end
  if node.summary and node.summary ~= '' then
    f:wrap(node.summary, nil, '  ')
  elseif node.kind == 'claim' and node.counter then
    f:wrap('✗ Counter: ' .. node.counter, 'ConflictBg', '  ')
  end
  local order, dist = intel.neighbors(index, node.id, 2)
  local h1, h2 = 0, 0
  for _, id in ipairs(order) do
    if dist[id] == 1 then
      h1 = h1 + 1
    elseif dist[id] == 2 then
      h2 = h2 + 1
    end
  end
  f:line({
    { ('  %d direct · %d 2-hop'):format(h1, h2), 'Muted' },
    node.degree and node.degree > 0 and { (' · deg %d'):format(node.degree), 'Muted' } or '',
  })
end

local function bridges(f, index, s, q)
  local list = {}
  for _, b in ipairs(index.bridges or {}) do
    local hay = (b.label .. ' ' .. table.concat(b.surfaces or {}, ' ') .. ' ' .. (b.via or '')):lower()
    if q == '' or hay:find(q, 1, true) then
      list[#list + 1] = b
    end
  end
  if #list == 0 then
    return
  end
  section(f, 'CROSS-SURFACE BRIDGES', tostring(#list), 'Bridge')
  for _, b in ipairs(list) do
    local on = matches(s.selected, 'bridge', b.id)
    local surf = table.concat(b.surfaces or {}, ' ↔ ')
    local tail = (b.via and b.via ~= '' and (b.via .. ' · ') or '') .. surf
    f:pair(
      { text.clean(b.label), on and 'Title' or 'Bridge' },
      f.width >= 36 and { tail, 'Dim' } or nil,
      { kind = 'bridge', id = b.id, label = b.label },
      on,
      { '  ⟁ ', 'Bridge' }
    )
  end
end

local function directory(f, index, s, focus_id, q)
  local list = {}
  for _, n in ipairs(index.entities or {}) do
    local hay = ((n.name or '') .. ' ' .. (n.kind or '') .. ' ' .. (n.org or '') .. ' ' .. (n.surface or '')):lower()
    if q == '' or hay:find(q, 1, true) then
      list[#list + 1] = n
    end
  end
  section(f, 'ENTITY DIRECTORY', tostring(#list))
  if #list == 0 then
    f:line({
      { q ~= '' and '  No matching entities.' or '  Add reports, tasks, or meetings to populate.', 'Muted' },
    })
    return
  end
  for _, n in ipairs(list) do
    local on = matches(s.selected, 'entity', n.id)
    local focused = n.id == focus_id
    local mark = n.conflict and '✗' or n.bridged and '⟁' or focused and '▸' or '·'
    local mark_hl = n.conflict and 'ConfLow' or n.bridged and 'Bridge' or focused and 'Mint' or 'Dim'
    local tag = (n.kind or 'topic'):upper()
    local right = f.width >= 40 and ('%s · %s · %d'):format(tag, n.surface or '', n.degree or 0)
      or f.width >= 26 and tag
      or nil
    f:pair(
      { text.clean(n.name), (on or focused) and 'Title' or nil },
      right and { right, n.conflict and 'ConfLow' or 'Muted' } or nil,
      { kind = 'entity', id = n.id, label = n.name },
      on,
      { '  ' .. mark .. ' ', mark_hl }
    )
  end
end

local function matrix(f, index, s, q)
  local m = index.matrix
  if not m or type(m.rows) ~= 'table' or #m.rows == 0 or #m.sources == 0 then
    return
  end
  local rows = {}
  for _, r in ipairs(m.rows) do
    if q == '' or (r.claim or ''):lower():find(q, 1, true) then
      rows[#rows + 1] = r
    end
  end
  if #rows == 0 then
    return
  end
  section(f, 'EVIDENCE MATRIX', #m.sources .. ' sources · <CR> diff')
  local legend = {}
  for i, src in ipairs(m.sources) do
    legend[#legend + 1] = ('S%d %s'):format(i, text.clean(src))
  end
  f:wrap(table.concat(legend, ' · '), 'Muted', '  ')
  local col_w = 3
  local cells_w = #m.sources * col_w
  local claim_w = math.max(8, f.width - cells_w - 4)
  local hdr = {
    '  ',
    { text.fit('Claim', claim_w) .. string.rep(' ', math.max(0, claim_w - text.width('Claim'))), 'Muted' },
  }
  for i = 1, #m.sources do
    hdr[#hdr + 1] = {
      ' '
        .. text.fit('S' .. i, col_w - 1)
        .. string.rep(' ', math.max(0, col_w - 1 - text.width(text.fit('S' .. i, col_w - 1)))),
      'Cyan',
    }
  end
  f:line(hdr)
  for _, r in ipairs(rows) do
    local on = matches(s.selected, 'matrix_row', r.id)
    local has_diff = type(r.diff) == 'table'
    local expanded = has_diff and s.matrix_diff_id == r.id
    local mark = has_diff and (expanded and '▾ ' or '▸ ') or '  '
    local label = text.fit(text.clean(r.claim), claim_w)
    local runs = {
      { mark, has_diff and 'Warn' or 'Muted' },
      {
        label .. string.rep(' ', math.max(0, claim_w - text.width(label))),
        on and 'Title' or has_diff and 'Warn' or nil,
      },
    }
    for j = 1, #m.sources do
      local g = cell_glyph[r.cells and r.cells[j]] or cell_glyph.unknown
      runs[#runs + 1] = { '  ' .. g[1], g[2] }
    end
    f:line(runs, {
      kind = 'matrix_row',
      id = r.id,
      report = r.report,
      has_diff = has_diff,
      label = r.claim,
    }, on)
    if expanded then
      cards.matrix_diff(f, r.diff, '    ')
    end
  end
end

function M.board(f, s)
  local index = s.intel or intel.build(s)
  local stats = index.stats or {}
  local focus_id = resolve_focus(index, s)
  local q = type(s.filter) == 'string' and s.filter:lower() or ''

  local summary = ('%d nodes · %d edges · %d⟁ · %d✗'):format(
    stats.entities or #(index.entities or {}),
    #(index.edges or {}),
    stats.bridges or #(index.bridges or {}),
    stats.contradictions or #(index.contradictions or {})
  )
  f:pair(
    { 'ONTOLOGY GRAPH', 'PanelHeader' },
    { summary, (stats.contradictions or 0) > 0 and 'ConfLow' or 'Dim' }
  )

  local png = graph_png_bytes(s.graph_png)
  local ok_media = png and require('compos.media').available()
  if ok_media then
    local target = focus_id and index.by_id[focus_id]
    local caption = target and ('Focus: ' .. text.clean(target.name) .. ' · z zoom · [a/]a chat') or nil
    local graph_rows = math.max(12, math.min(34, math.floor(f.height * 0.65)))
    cards.reserve_figure(f, nil, caption, s.group, 'graph', png, graph_rows)
  else
    local note
    if type(s.graph_png) == 'table' and s.graph_png.error then
      if s.graph_png.error == 'unavailable' then
        note = 'Unicode topology (run ./scripts/preview.sh or install html-preview for Retina SVG graph)'
      else
        note = 'Graph preview: ' .. s.graph_png.error
      end
    end
    f:line()
    unicode_fallback(f, index, focus_id, note)
  end

  inspector(f, index, focus_id)
  bridges(f, index, s, q)
  directory(f, index, s, focus_id, q)
  matrix(f, index, s, q)

  f:line()
  f:line({
    { 'K ', 'Mint' },
    { 'dossier  ', 'Dim' },
    { 'X ', 'Mint' },
    { 'red-team  ', 'Dim' },
    { 'G ', 'Mint' },
    { 'target brief  ', 'Dim' },
    { 'z ', 'Mint' },
    { 'zoom', 'Dim' },
  })
end

return M
