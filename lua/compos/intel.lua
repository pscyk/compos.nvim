-- Intelligence index and Retina 2x offline SVG/HUD renderer over the
-- snapshots a dashboard already holds. Pure and deterministic: zero RPC,
-- zero network, zero JS. Local figures embedded in the Overview HUD are
-- strictly workspace-contained, magic-header checked, and capped at 2 MiB.
local uv = vim.uv
local M = {}

local here = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')
M.default_helper = vim.fs.joinpath(here, 'support/html-preview')
-- Tests may override M.helper directly.
M.helper = M.default_helper

M.palette = {
  paper = '#10171c',
  deep = '#0b1115',
  surface = '#151f26',
  panel = '#182229',
  pill = '#22333d',
  card_border = '#233540',
  focus_fill = '#1b2a33',
  grid_fine = '#162129',
  grid = '#324955',
  mint = '#72e2c2',
  cyan = '#62d4e8',
  blue = '#8cb6ff',
  violet = '#cbb9e9',
  amber = '#ebd2a2',
  bridge = '#f3c873',
  red = '#eda0aa',
  conflict_bg = '#2a1920',
  text = '#d7e2e8',
  white = '#f2f4f8',
  dim = '#a2bac6',
  muted = '#829ba9',
}

M.max_nodes = 18
-- Raw bytes cap leaves headroom after base64 (+33%) and SVG markup so the
-- generated HUD stays safely under html-preview's 2 MiB stdin limit.
M.max_hud_image_bytes = 1350 * 1024
local caps = {
  reports = 100,
  tasks = 400,
  chats = 80,
  inbox = 200,
  events = 80,
  guests = 30,
  people = 200,
  groups = 50,
  files = 120,
}

---------------------------------------------------------------- helper lookup

function M.resolve_helper()
  if M.helper ~= M.default_helper then
    return type(M.helper) == 'string' and vim.fn.executable(M.helper) == 1 and M.helper or nil
  end
  local home = vim.env.HOME or ''
  local xdg_data = vim.env.XDG_DATA_HOME or (home ~= '' and vim.fs.joinpath(home, '.local/share') or '')
  local xdg_cache = vim.env.XDG_CACHE_HOME or (home ~= '' and vim.fs.joinpath(home, '.cache') or '')
  local candidates = {
    vim.env.COMPOS_HTML_PREVIEW,
    M.default_helper,
    xdg_data ~= '' and vim.fs.joinpath(xdg_data, 'compos.nvim/current/lua/compos/support/html-preview')
      or nil,
    xdg_cache ~= '' and vim.fs.joinpath(xdg_cache, 'compos.nvim/html-preview') or nil,
  }
  for i = 1, 4 do
    local p = candidates[i]
    if type(p) == 'string' and p ~= '' and vim.fn.executable(p) == 1 then
      return p
    end
  end
end

-- Clamp pixel output within html-preview's 4,194,304 px budget while keeping
-- MacBook Retina 2x crispness whenever the viewport fits.
function M.retina_size(width, height)
  local w = math.max(320, math.min(1600, math.floor(tonumber(width) or 960)))
  local h = math.max(200, math.min(1200, math.floor(tonumber(height) or 540)))
  local scale = math.min(2, math.sqrt(4000000 / (w * h)))
  local px_w = math.min(2048, math.max(320, math.floor(w * scale + 0.5)))
  local px_h = math.min(1536, math.max(200, math.floor(h * scale + 0.5)))
  return w, h, px_w, px_h
end

---------------------------------------------------------------- text helpers

local function str(v, max)
  if type(v) ~= 'string' then
    return ''
  end
  v = vim.trim((v:gsub('[%c]', ' '):gsub('%s+', ' ')))
  max = max or 200
  if #v > max then
    v = v:sub(1, max):gsub('[\194-\244][\128-\191]*$', '')
  end
  return v
end

local function lower(v)
  local ok, out = pcall(vim.fn.tolower, v)
  return ok and out or v:lower()
end

local function norm(v)
  v = lower(str(v, 200)):gsub('[^%w\128-\255]+', ' ')
  return vim.trim(v)
end

-- Canonical entity node ID shared by intel.build and Research detail views.
function M.entity_id(kind, name)
  local k = str(kind, 20)
  return 'ent:' .. (k ~= '' and k or 'topic') .. ':' .. norm(str(name, 120))
end

local suffixes = {
  inc = 1,
  llc = 1,
  ltd = 1,
  corp = 1,
  corporation = 1,
  co = 1,
  company = 1,
  gmbh = 1,
  plc = 1,
  limited = 1,
  pvt = 1,
  ag = 1,
}
local function org_norm(v)
  local words = vim.split(norm(v), ' ', { plain = true, trimempty = true })
  while #words > 1 and suffixes[words[#words]] do
    words[#words] = nil
  end
  if words[1] == 'the' and #words > 1 then
    table.remove(words, 1)
  end
  return table.concat(words, ' ')
end

local generic_domains = {}
for _, d in ipairs({
  'gmail',
  'googlemail',
  'outlook',
  'hotmail',
  'yahoo',
  'icloud',
  'proton',
  'protonmail',
  'live',
  'msn',
  'aol',
  'me',
  'example',
  'github',
  'linkedin',
  'twitter',
  'x',
  'medium',
  'substack',
  'wikipedia',
  'youtube',
  'arxiv',
  'doi',
  'notion',
  'zoom',
  'localhost',
}) do
  generic_domains[d] = true
end

local function domain_label(v)
  if type(v) ~= 'string' then
    return
  end
  local host = v:match('@([%w%.%-]+)%s*$')
    or v:match('^%a[%w+.-]*://([%w%.%-]+)')
    or v:match('^([%w%-]+%.[%w%.%-]+)$')
  if not host then
    return
  end
  local parts = vim.split(host:lower():gsub('^www%.', ''), '.', { plain = true, trimempty = true })
  local n = #parts
  if n < 2 then
    return
  end
  local sld = parts[n - 1]
  if n >= 3 and #parts[n] == 2 and ({ co = 1, com = 1, org = 1, net = 1, ac = 1, gov = 1, edu = 1 })[sld] then
    sld = parts[n - 2]
  end
  if sld == '' or generic_domains[sld] or #sld < 3 then
    return
  end
  return sld
end

local host_prefixes = { www = 1, boards = 1, ['job-boards'] = 1, jobs = 1, careers = 1, apply = 1, app = 1 }
local function public_host(url)
  if type(url) ~= 'string' or not url:match('^https://') then
    return
  end
  local host = url:match('^https://([%w%.%-]+)')
  if not host or host:match('^%d+%.%d+%.%d+%.%d+$') or host == 'localhost' then
    return
  end
  local parts = vim.split(host:lower(), '.', { plain = true, trimempty = true })
  while #parts > 2 and host_prefixes[parts[1]] do
    table.remove(parts, 1)
  end
  if #parts < 2 then
    return
  end
  local n = #parts
  local keep = 2
  if
    n >= 3
    and #parts[n] == 2
    and ({ co = 1, com = 1, org = 1, net = 1, ac = 1, gov = 1, edu = 1 })[parts[n - 1]]
  then
    keep = 3
  end
  local out = {}
  for i = math.max(1, n - keep + 1), n do
    out[#out + 1] = parts[i]
  end
  return table.concat(out, '.')
end

local bad_org_prefix = {
  todo = 1,
  fix = 1,
  update = 1,
  review = 1,
  add = 1,
  check = 1,
  ['follow up'] = 1,
  follow = 1,
  prepare = 1,
  draft = 1,
  write = 1,
  investigate = 1,
  test = 1,
  refactor = 1,
  build = 1,
  ship = 1,
  run = 1,
  verify = 1,
  note = 1,
  notes = 1,
  meeting = 1,
  task = 1,
  apply = 1,
  submit = 1,
  research = 1,
  debug = 1,
  read = 1,
  plan = 1,
  question = 1,
  blocked = 1,
  inbox = 1,
  audit = 1,
  deep = 1,
  explain = 1,
  publish = 1,
  recover = 1,
  compare = 1,
  select = 1,
  trace = 1,
  complete = 1,
  create = 1,
  open = 1,
  close = 1,
  sync = 1,
  clean = 1,
  migrate = 1,
  setup = 1,
  install = 1,
  deploy = 1,
  benchmark = 1,
  profile = 1,
  train = 1,
  eval = 1,
  evaluate = 1,
  summarize = 1,
  analyze = 1,
  analyse = 1,
}

local function parse_task_org(title, project)
  local t = str(title, 180)
  for _, sep in ipairs({ ' · ', ' — ', ' – ', ' - ', ' | ', ': ' }) do
    local a, b = t:find(sep, 1, true)
    if a then
      local head = vim.trim(t:sub(1, a - 1))
      local tail = vim.trim(t:sub(b + 1))
      local hnorm = org_norm(head)
      local first_word = hnorm:match('^(%S+)') or ''
      local words = select(2, hnorm:gsub('%S+', ''))
      if
        #head >= 2
        and #head <= 44
        and #tail >= 2
        and hnorm ~= ''
        and not bad_org_prefix[hnorm]
        and not bad_org_prefix[first_word]
        and (project == 'applications' or words <= 3)
        and not head:match('^%d+$')
        and not head:match('^[%p%s]+$')
        and not head:match('^[%a][%w+.-]*://')
      then
        return head
      end
      break
    end
  end
end

local function label_text(v, max)
  v = str(v, 400):gsub('%a[%w+.-]*://', '')
  v = vim.trim(v)
  if v == '' then
    return ''
  end
  max = max or 40
  if vim.fn.strchars(v) > max then
    v = vim.fn.strcharpart(v, 0, max - 1) .. '…'
  end
  return v
end

local function xml(v)
  return (
    tostring(v)
      :gsub('[%z\1-\8\11\12\14-\31\127]', ' ')
      :gsub('&', '&amp;')
      :gsub('<', '&lt;')
      :gsub('>', '&gt;')
      :gsub('"', '&quot;')
      :gsub("'", '&#39;')
  )
end
M.xml_escape = xml

local function list(v, max)
  local out = {}
  if type(v) == 'table' then
    for i = 1, math.min(#v, max) do
      if type(v[i]) == 'table' then
        out[#out + 1] = v[i]
      end
    end
  end
  return out
end

local function chat_name(c)
  return (str(c.title, 120):gsub('^%*chat:.-:(%d+)%*$', 'Chat %1'))
end

local function sorted_keys(tbl)
  local ks = {}
  for k in pairs(tbl) do
    ks[#ks + 1] = k
  end
  table.sort(ks)
  return ks
end

---------------------------------------------------------------- data URI safe

-- Strictly bounded, workspace-contained base64 data URI for embedding local
-- PNG/JPEG captures inside the zero-network Overview HUD.
function M.safe_data_uri(group, path)
  if type(path) ~= 'string' or path == '' then
    return nil
  end
  if not group or require('compos.files').resolve(group, path) ~= path then
    return nil
  end
  local ok = require('compos.media').check(path)
  if not ok then
    return nil
  end
  local flags = uv.constants.O_RDONLY + (uv.constants.O_NONBLOCK or 0) + (uv.constants.O_NOFOLLOW or 0)
  local fd = uv.fs_open(path, flags, 0)
  if not fd then
    return nil
  end
  local st = uv.fs_fstat(fd)
  local bytes
  if
    st
    and st.type == 'file'
    and st.size > 0
    and st.size <= M.max_hud_image_bytes
    and uv.fs_realpath(path) == path
  then
    bytes = uv.fs_read(fd, st.size, 0)
  end
  uv.fs_close(fd)
  if not bytes or #bytes ~= st.size then
    return nil
  end
  local mime
  if vim.startswith(bytes, '\137PNG\r\n\26\n') then
    mime = 'image/png'
  elseif vim.startswith(bytes, '\255\216\255') then
    mime = 'image/jpeg'
  else
    return nil
  end
  if vim.base64 and vim.base64.encode then
    return 'data:' .. mime .. ';base64,' .. vim.base64.encode(bytes)
  end
  return nil
end

-------------------------------------------------------------------- builder

local surface_rank = { research = 1, meetings = 2, people = 3, tasks = 4, chats = 5, files = 6, groups = 7 }
M.surface_rank = surface_rank

local status_rank = { disputed = 1, unverified = 2, verified = 3 }

local Builder = {}
Builder.__index = Builder

function Builder:node(id, kind, name, surface, extra)
  local base, n = id, 1
  while self.by_id[id] do
    n = n + 1
    id = base .. '~' .. n
  end
  local node = extra or {}
  node.id, node.kind, node.name, node.surface = id, kind, name ~= '' and name or kind, surface
  node.degree, node.edges = 0, {}
  self.by_id[id] = node
  self.nodes[#self.nodes + 1] = node
  return node
end

function Builder:edge(from, to, kind, opts)
  if not from or not to or from == to then
    return
  end
  local key = from.id .. '\0' .. to.id .. '\0' .. kind
  if self.seen[key] then
    return
  end
  self.seen[key] = true
  opts = opts or {}
  local edge = {
    id = 'e' .. (#self.edges + 1),
    from = from.id,
    to = to.id,
    type = kind,
    label = opts.label,
    conflict = opts.conflict or nil,
  }
  self.edges[#self.edges + 1] = edge
  from.degree, to.degree = from.degree + 1, to.degree + 1
  from.edges[#from.edges + 1], to.edges[#to.edges + 1] = edge, edge
  if edge.conflict then
    from.conflict, to.conflict = true, true
  end
  if kind == 'BRIDGE' then
    from.bridged, to.bridged = true, true
  end
  return edge
end

local function keys(node, text)
  local k = { name = norm(node.name), org = org_norm(node.org or ''), domains = {} }
  if node.kind == 'org' or node.kind == 'company' then
    k.org = k.org ~= '' and k.org or org_norm(node.name)
  end
  for _, d in ipairs(node.domains or {}) do
    k.domains[d] = true
  end
  if text then
    k.text = ' ' .. norm(text) .. ' '
  end
  return k
end

local function usable_name(key, kind)
  local words = select(2, key:gsub('%S+', ''))
  if kind == 'person' then
    return words >= 2 or #key >= 6
  end
  return #key >= 3
end

local function claim_entities(self, claim_node, text, report_id)
  local padded = ' ' .. norm(text) .. ' '
  local n = 0
  for _, e in ipairs(self.research_entities) do
    local key = self.keys[e.id].name
    if
      n < 6
      and e.reports[report_id]
      and usable_name(key, e.kind)
      and #key >= 4
      and padded:find(' ' .. key .. ' ', 1, true)
    then
      n = n + 1
      self:edge(e, claim_node, 'MENTIONED_IN')
    end
  end
end

local function source_name(report, ref)
  if type(ref) == 'number' then
    local src = report.sources and report.sources[ref]
    return src and (src.title or src.url) or ('Source ' .. ref), src
  end
  return str(ref, 80), nil
end

local function add_reports(self, s)
  local reports = list(s.reports, caps.reports)
  local claim_by_text = {}
  for _, r in ipairs(reports) do
    local rid = str(r.id, 200)
    if rid ~= '' then
      local rn = self:node('report:' .. rid, 'report', str(r.title, 120), 'research', {
        summary = str(r.summary, 600),
        topic = str(r.topic, 80),
        updated = str(r.updated, 40),
        report = rid,
      })
      self.report_nodes[rid] = rn
      -- Connect ordinary research reports to their topic, linked artifacts and source domains
      -- even when explicit entities[] / claims[] have not been authored yet.
      local rtopic = str(r.topic, 80)
      local rt_norm = lower(rtopic)
      if rtopic ~= '' and rt_norm ~= 'report' and rt_norm ~= 'research' then
        local tid = M.entity_id('topic', rtopic)
        local tnode = self.by_id[tid]
          or self:node(tid, 'topic', rtopic, 'research', {
            reports = {},
            report = rid,
          })
        tnode.reports = tnode.reports or {}
        tnode.reports[rid] = true
        self:edge(rn, tnode, 'TOPIC_OF')
      end
      for _, link in ipairs(list(r.links, 16)) do
        if type(link) == 'table' then
          local host = public_host(link.url)
          if host then
            local did = 'domain:' .. host
            local dnode = self.by_id[did]
              or self:node(did, 'domain', host, 'research', { host = host, report = rid })
            self:edge(rn, dnode, 'HOSTED_ON')
          elseif type(link.path) == 'string' and link.path ~= '' then
            local apath = str(link.path, 240)
            local aname = str(vim.fs.basename(apath), 120)
            if aname ~= '' then
              local aid = 'artifact:' .. apath
              local anode = self.by_id[aid]
              if not anode then
                local ext = (aname:match('%.(%w+)$') or ''):lower()
                anode = self:node(aid, 'artifact', aname, 'research', {
                  path = apath,
                  ext = ext ~= '' and ext or nil,
                  report = rid,
                  summary = 'Linked report artifact',
                })
                self.artifacts_count = self.artifacts_count + 1
              end
              self:edge(anode, rn, 'SOURCE_OF')
            end
          end
        end
      end
      for _, e in ipairs(list(r.entities, 60)) do
        local name, kind = str(e.name, 120), str(e.kind, 20)
        if name ~= '' then
          local id = M.entity_id(kind, name)
          local node = self.by_id[id]
          if not node then
            node = self:node(id, kind ~= '' and kind or 'topic', name, 'research', {
              role = str(e.role, 120) ~= '' and str(e.role, 120) or nil,
              org = str(e.org, 120) ~= '' and str(e.org, 120) or nil,
              summary = str(e.summary, 600) ~= '' and str(e.summary, 600) or nil,
              links = list(e.links, 8),
              reports = {},
              report = rid,
            })
            node.domains = {}
            for _, l in ipairs(node.links) do
              local d = domain_label(l.url)
              if d then
                node.domains[#node.domains + 1] = d
              end
            end
            self.keys[node.id] = keys(node)
            self.research_entities[#self.research_entities + 1] = node
          end
          node.reports[rid] = true
          node.report_list = node.report_list or {}
          if #node.report_list < 20 then
            node.report_list[#node.report_list + 1] = rid
          end
          self:edge(node, rn, 'MENTIONED_IN')
        end
      end
      for _, c in ipairs(list(r.claims, 40)) do
        local cid, text = str(c.id, 64), str(c.text, 1000)
        if cid ~= '' and text ~= '' then
          local status = status_rank[c.status] and c.status or 'unverified'
          local cn = self:node('claim:' .. rid .. '#' .. cid, 'claim', text, 'research', {
            claim_id = cid,
            text = text,
            confidence = type(c.confidence) == 'number' and c.confidence or nil,
            status = status,
            counter = str(c.counter, 1000) ~= '' and str(c.counter, 1000) or nil,
            report = rid,
            report_title = rn.name,
            sources = {},
            conflict = status == 'disputed' or nil,
          })
          self.claims[#self.claims + 1] = cn
          self:edge(cn, rn, 'MENTIONED_IN')
          for _, ref in ipairs(type(c.sources) == 'table' and c.sources or {}) do
            local name, src = source_name(r, ref)
            if name ~= '' then
              cn.sources[#cn.sources + 1] = {
                ref = ref,
                title = name,
                url = src and src.url,
                path = src and src.path,
              }
              local sid = 'src:' .. rid .. '#' .. tostring(ref)
              local sn = self.by_id[sid]
                or self:node(sid, 'source', name, 'research', { report = rid, url = src and src.url })
              self:edge(sn, cn, 'SOURCE_OF')
            end
          end
          claim_entities(self, cn, text, rid)
          if status == 'disputed' or cn.counter then
            cn.conflict = true
            if cn.counter then
              local counter = self:node('counter:' .. rid .. '#' .. cid, 'counter', cn.counter, 'research', {
                report = rid,
                text = cn.counter,
                conflict = true,
              })
              self:edge(counter, cn, 'CONTRADICTS', { conflict = true, label = 'counter' })
            end
            self.contradictions[#self.contradictions + 1] = {
              id = 'contra:' .. rid .. '#' .. cid,
              type = 'claim',
              claim = cn.id,
              report = rid,
              text = text,
              counter = cn.counter,
              status = status,
            }
          end
          local key = norm(text)
          claim_by_text[key] = claim_by_text[key] or {}
          table.insert(claim_by_text[key], cn)
        end
      end
    end
  end
  for _, key in ipairs(sorted_keys(claim_by_text)) do
    local group = claim_by_text[key]
    for i = 1, #group do
      for j = i + 1, #group do
        local a, b = group[i], group[j]
        if
          a.status ~= b.status
          and a.report ~= b.report
          and (a.status == 'verified' or b.status == 'verified')
        then
          self:edge(a, b, 'CONTRADICTS', { conflict = true, label = 'status' })
          self.contradictions[#self.contradictions + 1] = {
            id = 'contra:' .. a.id .. '|' .. b.id,
            type = 'status',
            claim = a.id,
            other = b.id,
            report = a.report,
            text = a.text,
            counter = ('%s in %s'):format(b.status, b.report_title),
            status = a.status,
          }
        end
      end
    end
  end
end

local function add_matrix_and_timeline(self, s)
  local reports = list(s.reports, caps.reports)
  local active = s.card and s.card.kind == 'report' and s.card.id
    or s.selected and s.selected.kind == 'card' and s.selected.id
  local chosen = {}
  for _, r in ipairs(reports) do
    if type(r.matrix) == 'table' and (not active or r.id == active) then
      chosen[#chosen + 1] = r
    end
  end
  if active and #chosen == 0 then
    for _, r in ipairs(reports) do
      if type(r.matrix) == 'table' then
        chosen[#chosen + 1] = r
      end
    end
  end
  local sources, position, rows = {}, {}, {}
  local mixed = #chosen > 1
  for _, r in ipairs(chosen) do
    local m = r.matrix
    local map = {}
    for i, name in ipairs(m.sources or {}) do
      local label = str(name, 80)
      if label ~= '' then
        if not position[label] and #sources < 8 then
          sources[#sources + 1] = label
          position[label] = #sources
        end
        map[i] = position[label]
      end
    end
    for i, row in ipairs(list(m.rows, 30)) do
      local cells = {}
      for from, to in pairs(map) do
        local v = row.cells and row.cells[from]
        cells[to] = (v == 'yes' or v == 'no' or v == 'partial') and v or 'unknown'
      end
      rows[#rows + 1] = {
        id = 'matrix:' .. str(r.id, 200) .. '#' .. i,
        kind = 'matrix_row',
        report = str(r.id, 200),
        report_title = str(r.title, 120),
        claim = str(row.claim, 600),
        cells = cells,
        diff = type(row.diff) == 'table' and row.diff or nil,
        mixed = mixed,
      }
      local yes, no
      for _, v in pairs(cells) do
        yes, no = yes or v == 'yes', no or v == 'no'
      end
      if row.diff or (yes and no) then
        self.contradictions[#self.contradictions + 1] = {
          id = 'contra:' .. rows[#rows].id,
          type = 'matrix',
          report = rows[#rows].report,
          text = rows[#rows].claim,
          counter = row.diff and str(row.diff.right_quote, 400) or 'Sources disagree',
        }
      end
    end
  end
  if #rows > 0 then
    for _, row in ipairs(rows) do
      for i = 1, #sources do
        row.cells[i] = row.cells[i] or 'unknown'
      end
    end
    self.matrix = { sources = sources, rows = rows, reports = #chosen }
  end
  for _, r in ipairs(reports) do
    for i, t in ipairs(list(r.timeline, 40)) do
      local date = str(t.date, 40)
      if date ~= '' then
        local y, m, d = date:match('^(%d%d%d%d)%-?(%d?%d?)%-?(%d?%d?)')
        local key = y and ('%s-%02d-%02d'):format(y, tonumber(m) or 0, tonumber(d) or 0) or 'zzzz-' .. date
        self.timeline[#self.timeline + 1] = {
          date = date,
          key = key,
          event = str(t.event, 400),
          source = str(t.source, 200) ~= '' and str(t.source, 200) or nil,
          report = str(r.id, 200),
          report_title = str(r.title, 120),
          order = i,
        }
      end
    end
    for _, f in ipairs(require('compos.research').figures(r)) do
      if not self.figure_seen[f.path] then
        self.figure_seen[f.path] = true
        self.figures[#self.figures + 1] = {
          path = f.path,
          caption = f.caption,
          report = str(r.id, 200),
          title = str(r.title, 120),
        }
      end
    end
  end
  table.sort(self.timeline, function(a, b)
    if a.key ~= b.key then
      return a.key < b.key
    end
    if a.report ~= b.report then
      return a.report < b.report
    end
    return a.order < b.order
  end)
end

local artifact_exts = { png = 1, jpg = 1, jpeg = 1, pdf = 1, html = 1, htm = 1, md = 1 }
local raster_exts = { png = 1, jpg = 1, jpeg = 1 }

local function add_files(self, s)
  local count = 0
  local function walk(entries, depth)
    if depth > 4 or type(entries) ~= 'table' or count >= 40 then
      return
    end
    for i = 1, math.min(#entries, caps.files) do
      local f = entries[i]
      if type(f) == 'table' then
        if f.dir and type(f.children) == 'table' then
          walk(f.children, depth + 1)
        elseif type(f.path) == 'string' and f.path ~= '' and not f.dir then
          local name = str(f.name ~= '' and f.name or vim.fs.basename(f.path), 120)
          local ext = (name:match('%.(%w+)$') or ''):lower()
          if artifact_exts[ext] and count < 40 then
            count = count + 1
            local id = 'artifact:' .. str(f.path, 240)
            if not self.by_id[id] then
              self:node(id, 'artifact', name, 'files', {
                path = f.path,
                ext = ext,
                summary = ext:upper() .. ' workspace artifact',
              })
              self.artifacts_count = self.artifacts_count + 1
            end
            if raster_exts[ext] and not self.figure_seen[f.path] then
              self.figure_seen[f.path] = true
              self.figures[#self.figures + 1] = {
                path = f.path,
                caption = name,
                title = name,
              }
            end
          end
        end
      end
      if count >= 40 then
        return
      end
    end
  end
  walk(s.files, 1)
end

local function add_work(self, s)
  local active_gid = s.group and str(s.group.id, 200) or ''
  local active_ws_node
  if active_gid ~= '' then
    active_ws_node = self:node('ws:' .. active_gid, 'workspace', str(s.group.name, 120), 'groups', {
      group = active_gid,
    })
  else
    local groups = list(s.groups, caps.groups)
    for _, g in ipairs(groups) do
      local id = str(g.id, 200)
      if id ~= '' then
        self:node('ws:' .. id, 'workspace', str(g.name, 120), 'groups', { group = id })
      end
    end
  end
  local inbox_by_id, ws_alerts = {}, {}
  local needs_you = 0
  for _, row in ipairs(list(s.inbox_rows, caps.inbox)) do
    local id = str(row.id, 200)
    local rg = str(row.group, 200)
    local in_ws = active_gid == '' or rg == '' or rg == active_gid
    if id ~= '' and in_ws then
      inbox_by_id[id] = (inbox_by_id[id] or 0) + 1
    end
    if in_ws then
      local k = str(row.kind, 24)
      if k == 'blocked' or k == 'stopped' or k == 'permission' or k == 'question' or k == 'review' then
        needs_you = needs_you + 1
        ws_alerts[#ws_alerts + 1] = row
      end
    end
  end
  self.needs_you = needs_you

  -- Agents with SPAWNED parent -> child edges.
  local chats = {}
  self.chat_nodes = {}
  local agent_sum = { total = 0, working = 0, waiting = 0, failed = 0, idle = 0 }
  for _, c in ipairs(list(s.chats, caps.chats)) do
    local id = str(c.id, 200)
    if id ~= '' then
      local st = lower(str(c.state, 20))
      if st == '' then
        st = 'idle'
      end
      agent_sum.total = agent_sum.total + 1
      if st == 'working' or st == 'running' then
        agent_sum.working = agent_sum.working + 1
      elseif st == 'waiting' or st == 'observing' then
        agent_sum.waiting = agent_sum.waiting + 1
      elseif st == 'failed' or st == 'blocked' then
        agent_sum.failed = agent_sum.failed + 1
      else
        agent_sum.idle = agent_sum.idle + 1
      end
      local node = self:node('chat:' .. id, 'agent', chat_name(c), 'chats', {
        state = st,
        model = str(c.model, 80) ~= '' and str(c.model, 80) or nil,
        connector = str(c.connector, 80) ~= '' and str(c.connector, 80) or nil,
        parent = str(c.parent, 200) ~= '' and str(c.parent, 200) or nil,
        task = str(c.task_id, 200) ~= '' and str(c.task_id, 200) or nil,
        companion = str(c.companion, 240) ~= '' and str(c.companion, 240) or nil,
        linked = str(c.linked, 240) ~= '' and str(c.linked, 240) or nil,
        chat = id,
      })
      chats[id] = node
      self.chat_nodes[#self.chat_nodes + 1] = node
    end
  end
  self.agents_summary = agent_sum
  -- Link agents to parent agents and native Compos companion/linked artifacts.
  local function link_artifact(chat_node, ref, edge_type)
    if not ref or ref == '' then
      return
    end
    local target = self.by_id['artifact:' .. ref]
    if not target then
      local base = lower(vim.fs.basename(ref))
      for _, n in ipairs(self.nodes) do
        if n.kind == 'artifact' and (n.path == ref or lower(n.name) == base) then
          target = n
          break
        end
      end
    end
    if not target then
      local name = str(vim.fs.basename(ref), 120)
      if name ~= '' then
        local ext = (name:match('%.(%w+)$') or ''):lower()
        target = self:node('artifact:' .. ref, 'artifact', name, 'files', {
          path = ref,
          ext = ext ~= '' and ext or nil,
          summary = 'Referenced workspace document',
        })
        self.artifacts_count = self.artifacts_count + 1
      end
    end
    if target then
      self:edge(chat_node, target, edge_type)
    end
  end
  for _, chat in ipairs(self.chat_nodes) do
    if chat.parent and chats[chat.parent] then
      self:edge(chats[chat.parent], chat, 'SPAWNED')
    end
    if chat.companion then
      link_artifact(chat, chat.companion, 'WORKING_ON')
    end
    if chat.linked then
      link_artifact(chat, chat.linked, 'LINKED_TO')
    end
  end

  -- Tasks + Day-1 ORG, DOMAIN, and BLOCKER mining.
  local task_sum =
    { total = 0, todo = 0, doing = 0, review = 0, blocked = 0, applied = 0, done = 0, open = 0 }
  local task_nodes = {}
  for _, t in ipairs(list(s.tasks, caps.tasks)) do
    local id = str(t.id, 200)
    if id ~= '' then
      local st = lower(str(t.state, 20))
      task_sum.total = task_sum.total + 1
      if t.applied == true then
        task_sum.applied = task_sum.applied + 1
      elseif st == 'done' then
        task_sum.done = task_sum.done + 1
      elseif st == 'blocked' or t.stalled then
        task_sum.blocked = task_sum.blocked + 1
        task_sum.open = task_sum.open + 1
      elseif st == 'review' then
        task_sum.review = task_sum.review + 1
        task_sum.open = task_sum.open + 1
      elseif st == 'doing' or st == 'waiting' then
        task_sum.doing = task_sum.doing + 1
        task_sum.open = task_sum.open + 1
      else
        task_sum.todo = task_sum.todo + 1
        task_sum.open = task_sum.open + 1
      end
      local text = table.concat({ str(t.title, 200), str(t.goal, 200), str(t.project, 80) }, ' ')
      local node = self:node('task:' .. id, 'task', str(t.title, 160), 'tasks', {
        state = st,
        applied = t.applied == true or nil,
        stalled = t.stalled or nil,
        project = str(t.project, 80),
        source = str(t.source, 300) ~= '' and str(t.source, 300) or nil,
        task = id,
        inbox = inbox_by_id[id],
      })
      task_nodes[id] = node
      node.domains = {}
      local d = domain_label(t.source)
      if d then
        node.domains[1] = d
      end
      self.keys[node.id] = keys(node, text)
      self.bridgeable[#self.bridgeable + 1] = node

      -- Parse "Company · Role" / "Company - Role" / "Company: Role" into ORG nodes.
      local org_name = parse_task_org(t.title, t.project)
      if org_name then
        local oid = M.entity_id('org', org_name)
        local onode = self.by_id[oid]
        if not onode then
          onode = self:node(oid, 'org', org_name, 'tasks', {
            org = org_name,
            domains = d and { d } or {},
            mined = true,
          })
          self.keys[onode.id] = keys(onode)
          self.bridgeable[#self.bridgeable + 1] = onode
        end
        self:edge(node, onode, 'ROLE_AT')
      end

      -- Extract public domains from task.source and task.notes into DOMAIN nodes.
      local seen_hosts = {}
      local function add_url(url)
        local host = public_host(url)
        if host and not seen_hosts[host] then
          seen_hosts[host] = true
          local did = 'domain:' .. host
          local dnode = self.by_id[did]
          if not dnode then
            dnode = self:node(did, 'domain', host, 'tasks', { host = host })
          end
          self:edge(node, dnode, 'HOSTED_ON')
        end
      end
      if type(t.source) == 'string' then
        add_url(t.source)
      end
      if type(t.notes) == 'string' then
        local n_urls = 0
        for url in t.notes:gmatch("https://[%w%._~:/%?#%[%]@!%$&'%(%)%*%+,;=%-]+") do
          n_urls = n_urls + 1
          if n_urls > 6 then
            break
          end
          add_url(url)
        end
      end

      -- Link assigned agents.
      local assignee = str(t.assignee, 200)
      if chats[assignee] then
        self:edge(node, chats[assignee], 'ASSIGNED_TO')
      end
      for _, chat in ipairs(self.chat_nodes) do
        if chat.task == id then
          self:edge(node, chat, 'ASSIGNED_TO')
        end
      end

      -- Crimson blocker edges on blocked/stalled tasks.
      if st == 'blocked' or t.stalled then
        local blabel = t.stalled and 'Stalled agent'
          or (str(t.status, 80) ~= '' and str(t.status, 80) or 'Blocked')
        local bnode = self:node('blocker:task:' .. id, 'blocker', blabel, 'tasks', {
          conflict = true,
          task = id,
          summary = str(t.status, 240),
        })
        self:edge(node, bnode, 'BLOCKED_BY', { conflict = true, label = 'blocked' })
      end
    end
  end
  -- Anchor isolated reports and workspace files to the active workspace hub so
  -- real workspaces never show 0-edge disconnected reports in Graph.
  if active_ws_node then
    local anchored_files = 0
    for _, n in ipairs(self.nodes) do
      if n.id ~= active_ws_node.id and n.degree == 0 then
        if n.kind == 'report' then
          self:edge(n, active_ws_node, 'IN_WORKSPACE')
        elseif n.kind == 'artifact' and anchored_files < 8 then
          anchored_files = anchored_files + 1
          self:edge(n, active_ws_node, 'IN_WORKSPACE')
        end
      end
    end
  end
  self.tasks_summary = task_sum

  -- Workspace inbox alerts as crimson NEEDS_YOU edges.
  for i = 1, math.min(#ws_alerts, 12) do
    local row = ws_alerts[i]
    local rid = str(row.id, 200)
    local target = task_nodes[rid] or chats[rid]
    if target then
      local k = str(row.kind, 24)
      local bnode = self.by_id['blocker:inbox:' .. rid]
        or self:node(
          'blocker:inbox:' .. rid,
          'blocker',
          str(row.title, 80) ~= '' and str(row.title, 80) or k,
          'tasks',
          {
            conflict = true,
            summary = ('Inbox alert (%s)'):format(k),
          }
        )
      self:edge(target, bnode, 'NEEDS_YOU', { conflict = true, label = k })
    end
  end
end

local function add_meetings(self, s)
  local m = type(s.meetings) == 'table' and s.meetings or nil
  if not m then
    return
  end
  local events = {}
  for _, ev in ipairs(list(m.agenda, caps.events)) do
    if type(ev.id) == 'string' or type(ev.id) == 'number' then
      events[#events + 1] = ev
    end
  end
  table.sort(events, function(a, b)
    local x, y = tonumber(a.start) or 0, tonumber(b.start) or 0
    if x ~= y then
      return x < y
    end
    return tostring(a.id) < tostring(b.id)
  end)
  local card_of = {}
  for _, ev in ipairs(events) do
    local en = self:node('event:' .. tostring(ev.id), 'meeting', str(ev.title, 160), 'meetings', {
      start = tonumber(ev.start),
      finish = tonumber(ev.finish),
      event = tostring(ev.id),
    })
    en.card = 'event-' .. vim.fn.sha256(tostring(ev.id))
    card_of[en.card] = en
    for _, a in ipairs(list(ev.attendees, caps.guests)) do
      local name, org = str(a.name, 120), str(a.organization, 120)
      local domain = domain_label(a.email)
      if name ~= '' then
        local gid = 'guest:' .. norm(name) .. (domain and ('@' .. domain) or '')
        local gn = self.by_id[gid]
        if not gn then
          gn = self:node(gid, 'person', name, 'meetings', {
            org = org ~= '' and org or nil,
            domains = domain and { domain } or {},
            guest = true,
          })
          self.keys[gn.id] = keys(gn)
          self.bridgeable[#self.bridgeable + 1] = gn
        end
        self:edge(gn, en, 'ATTENDS')
      end
    end
  end
  for _, row in ipairs(list(m.people, caps.people)) do
    local p = type(row.profile) == 'table' and row.profile or {}
    local name = str(p.name or row.title, 120)
    if name ~= '' then
      local org = str(p.organization, 120)
      local pn =
        self:node('person:' .. tostring(row.person or row.id or norm(name)), 'person', name, 'people', {
          org = org ~= '' and org or nil,
          domains = {},
          reviewed = #list(row.links, 20),
          links = list(row.links, 8),
        })
      for _, l in ipairs(pn.links) do
        local d = domain_label(l.url)
        if d then
          pn.domains[#pn.domains + 1] = d
        end
      end
      self.keys[pn.id] = keys(pn)
      self.bridgeable[#self.bridgeable + 1] = pn
      if p.meeting and card_of[p.meeting] then
        self:edge(pn, card_of[p.meeting], 'ATTENDS')
      end
    end
  end
end

local function same(a, b)
  local ka, kb = a.keys, b.keys
  local na, nb = ka.name, kb.name
  if na ~= '' and na == nb and usable_name(na, a.node.kind) then
    return 'name'
  end
  local function orgs(x, y)
    if x.org ~= '' and #x.org >= 3 and (x.org == y.org or (y.name == x.org and y.org ~= '')) then
      return true
    end
  end
  if orgs(ka, kb) or orgs(kb, ka) then
    return 'org'
  end
  if a.node.kind == 'org' and ka.org == kb.org and ka.org ~= '' and #ka.org >= 3 then
    return 'org'
  end
  if b.node.kind == 'org' and kb.org == ka.org and kb.org ~= '' and #kb.org >= 3 then
    return 'org'
  end
  for _, d in ipairs(sorted_keys(ka.domains)) do
    if kb.domains[d] then
      return 'domain'
    end
    if
      (b.node.kind == 'org' or b.node.surface ~= 'research')
      and (kb.org:gsub(' ', '') == d or nb:gsub(' ', '') == d)
    then
      return 'domain'
    end
  end
  for _, d in ipairs(sorted_keys(kb.domains)) do
    if ka.domains[d] then
      return 'domain'
    end
    if
      (a.node.kind == 'org' or a.node.surface ~= 'research')
      and (ka.org:gsub(' ', '') == d or na:gsub(' ', '') == d)
    then
      return 'domain'
    end
  end
  local function mention(x, y)
    if y.node.surface == 'tasks' and y.node.kind == 'task' and y.keys.text then
      for _, key in ipairs({ x.keys.name, x.node.kind ~= 'person' and x.keys.org or '' }) do
        if #key >= 4 and y.keys.text:find(' ' .. key .. ' ', 1, true) and usable_name(key, x.node.kind) then
          return true
        end
      end
    end
  end
  if mention(a, b) or mention(b, a) then
    return 'mention'
  end
end

local function add_bridges(self)
  local items = {}
  for _, e in ipairs(self.research_entities) do
    items[#items + 1] = { node = e, keys = self.keys[e.id] }
  end
  for _, n in ipairs(self.bridgeable) do
    items[#items + 1] = { node = n, keys = self.keys[n.id] }
  end
  local buckets = {}
  local function put(k, item)
    buckets[k] = buckets[k] or {}
    table.insert(buckets[k], item)
  end
  for _, item in ipairs(items) do
    local k = item.keys
    if k.name ~= '' then
      put('n:' .. k.name, item)
    end
    if k.org ~= '' then
      put('n:' .. k.org, item)
      put('o:' .. k.org, item)
    end
    for _, d in ipairs(sorted_keys(k.domains)) do
      put('d:' .. d, item)
      put('n:' .. d, item)
    end
  end
  local tasks, others = {}, {}
  for _, item in ipairs(items) do
    if item.node.surface == 'tasks' and item.node.kind == 'task' then
      tasks[#tasks + 1] = item
    end
    if item.node.surface == 'research' then
      others[#others + 1] = item
    end
  end
  local pairs_seen, found = {}, {}
  local function try(a, b)
    if a.node.surface == b.node.surface or a == b then
      return
    end
    local x, y = a, b
    if a.node.id > b.node.id then
      x, y = b, a
    end
    local key = x.node.id .. '\0' .. y.node.id
    if pairs_seen[key] then
      return
    end
    pairs_seen[key] = true
    local why = same(x, y)
    if why then
      found[#found + 1] = { x, y, why }
    end
  end
  for _, k in ipairs(sorted_keys(buckets)) do
    local bucket = buckets[k]
    for i = 1, #bucket do
      for j = i + 1, #bucket do
        try(bucket[i], bucket[j])
      end
    end
  end
  for _, t in ipairs(tasks) do
    for _, e in ipairs(others) do
      try(e, t)
    end
  end
  table.sort(found, function(p, q)
    return (p[1].node.id .. p[2].node.id) < (q[1].node.id .. q[2].node.id)
  end)
  for _, f in ipairs(found) do
    local a, b, why = f[1].node, f[2].node, f[3]
    if surface_rank[b.surface] < surface_rank[a.surface] then
      a, b = b, a
    end
    self:edge(a, b, 'BRIDGE', { label = why })
    local bridge_label = lower(a.name) == lower(b.name) and a.name or ('%s ⟁ %s'):format(a.name, b.name)
    local bridge = {
      id = 'bridge:' .. a.id .. '|' .. b.id,
      kind = 'bridge',
      a = a.id,
      b = b.id,
      via = why,
      surfaces = { a.surface, b.surface },
      name = a.name,
      label = bridge_label,
    }
    self.bridges[#self.bridges + 1] = bridge
    if not self.by_id[bridge.id] then
      self.by_id[bridge.id] = bridge
    end
  end
end

local function sort_nodes(nodes)
  table.sort(nodes, function(a, b)
    local ac, bc = a.conflict and 1 or 0, b.conflict and 1 or 0
    if ac ~= bc then
      return ac > bc
    end
    local ab, bb = a.bridged and 1 or 0, b.bridged and 1 or 0
    if ab ~= bb then
      return ab > bb
    end
    local ad, bd = a.degree or 0, b.degree or 0
    if ad ~= bd then
      return ad > bd
    end
    local x, y = surface_rank[a.surface] or 9, surface_rank[b.surface] or 9
    if x ~= y then
      return x < y
    end
    local p, q = lower(a.name), lower(b.name)
    if p ~= q then
      return p < q
    end
    return a.id < b.id
  end)
end

function M.build(s)
  s = type(s) == 'table' and s or {}
  local self = setmetatable({
    nodes = {},
    edges = {},
    claims = {},
    contradictions = {},
    bridges = {},
    figures = {},
    figure_seen = {},
    timeline = {},
    by_id = {},
    seen = {},
    keys = {},
    research_entities = {},
    report_nodes = {},
    bridgeable = {},
    artifacts_count = 0,
    needs_you = 0,
  }, Builder)
  add_reports(self, s)
  add_matrix_and_timeline(self, s)
  add_files(self, s)
  add_work(self, s)
  add_meetings(self, s)
  add_bridges(self)
  local entities = {}
  for _, n in ipairs(self.nodes) do
    if n.kind ~= 'claim' and n.kind ~= 'source' and n.kind ~= 'counter' then
      entities[#entities + 1] = n
    end
  end
  sort_nodes(entities)
  table.sort(self.claims, function(a, b)
    local x, y = status_rank[a.status], status_rank[b.status]
    if x ~= y then
      return x < y
    end
    local ca, cb = a.confidence, b.confidence
    if ca ~= cb then
      if ca == nil or cb == nil then
        return cb == nil
      end
      if a.status == 'verified' then
        return ca > cb
      end
      return ca < cb
    end
    return a.id < b.id
  end)
  table.sort(self.contradictions, function(a, b)
    return a.id < b.id
  end)
  local adj = {}
  for _, n in ipairs(self.nodes) do
    adj[n.id] = {}
  end
  for _, e in ipairs(self.edges) do
    table.insert(adj[e.from], { edge = e, id = e.to })
    table.insert(adj[e.to], { edge = e, id = e.from })
  end
  local stats = {
    reports = 0,
    claims = #self.claims,
    verified = 0,
    disputed = 0,
    unverified = 0,
    orgs = 0,
    domains = 0,
    artifacts = self.artifacts_count,
    agents = self.agents_summary.total,
    working = self.agents_summary.working,
    waiting = self.agents_summary.waiting,
    tasks = self.tasks_summary.total,
    blockers = 0,
    edges = #self.edges,
  }
  for _, c in ipairs(self.claims) do
    stats[c.status] = stats[c.status] + 1
  end
  local top_orgs = {}
  for _, n in ipairs(self.nodes) do
    if n.kind == 'report' then
      stats.reports = stats.reports + 1
    elseif n.kind == 'org' then
      stats.orgs = stats.orgs + 1
      top_orgs[#top_orgs + 1] = { name = n.name, count = n.degree, kind = 'org', conflict = n.conflict }
    elseif n.kind == 'domain' then
      stats.domains = stats.domains + 1
      top_orgs[#top_orgs + 1] = { name = n.name, count = n.degree, kind = 'domain', conflict = n.conflict }
    elseif n.kind == 'blocker' then
      stats.blockers = stats.blockers + 1
    end
  end
  table.sort(top_orgs, function(a, b)
    if a.count ~= b.count then
      return a.count > b.count
    end
    if a.kind ~= b.kind then
      return a.kind < b.kind
    end
    return lower(a.name) < lower(b.name)
  end)
  while #top_orgs > 6 do
    top_orgs[#top_orgs] = nil
  end
  stats.entities, stats.bridges, stats.contradictions = #entities, #self.bridges, #self.contradictions
  local risk = {
    needs_you = self.needs_you,
    blocked = self.tasks_summary.blocked,
    disputed = stats.disputed,
    contradictions = #self.contradictions,
    total = self.needs_you + self.tasks_summary.blocked + stats.disputed,
  }
  return {
    entities = entities,
    nodes = self.nodes,
    edges = self.edges,
    claims = self.claims,
    contradictions = self.contradictions,
    bridges = self.bridges,
    figures = self.figures,
    timeline = self.timeline,
    matrix = self.matrix,
    by_id = self.by_id,
    adj = adj,
    stats = stats,
    tasks_summary = self.tasks_summary,
    agents_summary = self.agents_summary,
    risk_summary = risk,
    top_orgs = top_orgs,
    artifacts_count = self.artifacts_count,
    group = s.group,
  }
end

-------------------------------------------------------------------- queries

local function weight(index, entry)
  local e, other = entry.edge, index.by_id[entry.id]
  local w = e.conflict and 0 or e.type == 'BRIDGE' and 1 or 2
  return w, -(other and other.degree or 0), other and lower(other.name) or '', entry.id
end

function M.neighbors(index, id, hops)
  local dist, order = { [id] = 0 }, {}
  local frontier = { id }
  for hop = 1, hops or 2 do
    local nxt = {}
    for _, from in ipairs(frontier) do
      local rows = vim.list_slice(index.adj[from] or {}, 1)
      table.sort(rows, function(a, b)
        local a1, a2, a3, a4 = weight(index, a)
        local b1, b2, b3, b4 = weight(index, b)
        if a1 ~= b1 then
          return a1 < b1
        end
        if a2 ~= b2 then
          return a2 < b2
        end
        if a3 ~= b3 then
          return a3 < b3
        end
        return a4 < b4
      end)
      for _, row in ipairs(rows) do
        if dist[row.id] == nil then
          dist[row.id] = hop
          order[#order + 1] = row.id
          nxt[#nxt + 1] = row.id
        end
      end
    end
    frontier = nxt
  end
  return order, dist
end

function M.relations(index, id)
  local out = {}
  for _, row in ipairs(index.adj[id] or {}) do
    local other = index.by_id[row.id]
    if other then
      out[#out + 1] = { edge = row.edge, node = other, outgoing = row.edge.from == id }
    end
  end
  table.sort(out, function(a, b)
    local x = a.edge.conflict and 0 or a.edge.type == 'BRIDGE' and 1 or 2
    local y = b.edge.conflict and 0 or b.edge.type == 'BRIDGE' and 1 or 2
    if x ~= y then
      return x < y
    end
    if a.edge.type ~= b.edge.type then
      return a.edge.type < b.edge.type
    end
    local p, q = lower(a.node.name), lower(b.node.name)
    if p ~= q then
      return p < q
    end
    return a.node.id < b.node.id
  end)
  return out
end

function M.default_focus(index)
  local best, score
  for _, n in ipairs(index.entities) do
    local v = (n.conflict and 3000 or 0) + (n.bridged and 2000 or 0) + math.min(n.degree, 999)
    if n.kind == 'org' then
      v = v + 400
    elseif n.kind == 'report' or n.kind == 'workspace' or n.kind == 'artifact' then
      v = v - 500
    end
    if not score or v > score then
      best, score = n, v
    end
  end
  for _, c in ipairs(index.claims) do
    if c.conflict and (not score or 3500 > score) then
      best, score = c, 3500
    end
  end
  return best and best.id
end

M.kind_glyph = {
  person = 'P',
  org = 'O',
  repo = 'G',
  paper = 'D',
  asset = 'A',
  topic = 'T',
  location = 'L',
  report = 'R',
  claim = 'C',
  counter = '!',
  blocker = '!',
  source = 'S',
  domain = '@',
  artifact = 'F',
  task = 'K',
  agent = 'AI',
  meeting = 'M',
  workspace = 'W',
}

-------------------------------------------------------------- SVG primitives

local function pick(index, focus_id, max_n)
  max_n = max_n or M.max_nodes
  local target = index.by_id[focus_id or '']
  if target and target.kind == 'bridge' then
    focus_id = target.a
    target = index.by_id[focus_id or '']
  end
  local focus = target and focus_id or M.default_focus(index)
  if not focus then
    return {}, {}, nil
  end
  local order, dist = M.neighbors(index, focus, 2)
  local chosen, set = { focus }, { [focus] = true }
  local function add(id)
    if #chosen < max_n and not set[id] then
      set[id] = true
      chosen[#chosen + 1] = id
    end
  end
  for _, id in ipairs(order) do
    if dist[id] == 1 then
      add(id)
    end
  end
  for _, id in ipairs(order) do
    if dist[id] == 2 then
      add(id)
    end
  end
  for _, n in ipairs(index.nodes) do
    if n.conflict and n.kind ~= 'claim' or n.kind == 'counter' or n.kind == 'blocker' then
      add(n.id)
    end
  end
  return chosen, set, focus
end

local function node_style(node, focused)
  local p = M.palette
  if focused then
    return p.mint
  end
  if node.kind == 'claim' then
    return node.status == 'verified' and p.mint or node.status == 'disputed' and p.red or p.amber
  elseif node.kind == 'counter' or node.kind == 'blocker' or node.conflict then
    return p.red
  elseif node.bridged then
    return p.bridge
  elseif node.kind == 'org' then
    return p.blue
  elseif node.kind == 'report' or node.kind == 'paper' or node.kind == 'artifact' then
    return p.violet
  elseif node.kind == 'domain' or node.kind == 'source' then
    return p.muted
  elseif node.kind == 'agent' then
    return (node.state == 'working' or node.state == 'running') and p.mint
      or (node.state == 'waiting' or node.state == 'observing') and p.violet
      or (node.state == 'failed' or node.state == 'blocked') and p.red
      or p.dim
  elseif node.kind == 'task' then
    return node.applied and p.mint
      or node.state == 'done' and p.mint
      or node.state == 'review' and p.amber
      or node.state == 'doing' and p.cyan
      or p.dim
  elseif node.kind == 'person' then
    return p.cyan
  end
  return p.cyan
end

local function html_open(px_w, px_h, view_w, view_h, defs_extra)
  local p = M.palette
  return {
    '<!doctype html>',
    '<html><head><meta charset="utf-8">',
    '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; style-src \'unsafe-inline\'; img-src data:">',
    ('<style>html,body{margin:0;padding:0;width:100%%;height:100%%;background:%s;overflow:hidden;-webkit-print-color-adjust:exact;print-color-adjust:exact}svg{display:block}</style>'):format(
      p.paper
    ),
    '</head><body>',
    ('<svg width="%d" height="%d" viewBox="0 0 %d %d" style="display:block" font-family="ui-monospace,SFMono-Regular,Menlo,monospace">'):format(
      px_w,
      px_h,
      view_w,
      view_h
    ),
    ('<rect width="%d" height="%d" fill="%s"/>'):format(view_w, view_h, p.paper),
    '<defs>',
    ('<marker id="arr-dim" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="5.5" markerHeight="5.5" orient="auto-start-reverse"><path d="M0,1 L7,4 L0,7 z" fill="%s"/></marker>'):format(
      p.grid
    ),
    ('<marker id="arr-focus" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="5.5" markerHeight="5.5" orient="auto-start-reverse"><path d="M0,1 L7,4 L0,7 z" fill="%s"/></marker>'):format(
      p.dim
    ),
    ('<marker id="arr-bridge" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M0,1 L7,4 L0,7 z" fill="%s"/></marker>'):format(
      p.bridge
    ),
    ('<marker id="arr-conflict" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M0,1 L7,4 L0,7 z" fill="%s"/></marker>'):format(
      p.red
    ),
    defs_extra or '',
    '</defs>',
  }
end

local function emit_grid(out, x0, y0, w, h, step, major, fine_col, major_col)
  for x = step, w - 1, step do
    local is_m = (x % major == 0)
    out[#out + 1] = ('<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="%s" stroke-width="%s" opacity="%s"/>'):format(
      x0 + x,
      y0,
      x0 + x,
      y0 + h,
      is_m and major_col or fine_col,
      is_m and '0.85' or '0.7',
      is_m and '0.32' or '0.9'
    )
  end
  for y = step, h - 1, step do
    local is_m = (y % major == 0)
    out[#out + 1] = ('<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="%s" stroke-width="%s" opacity="%s"/>'):format(
      x0,
      y0 + y,
      x0 + w,
      y0 + y,
      is_m and major_col or fine_col,
      is_m and '0.85' or '0.7',
      is_m and '0.32' or '0.9'
    )
  end
end

local function emit_reticles(out, x, y, w, h, len, color)
  len = len or 10
  out[#out + 1] = ('<path d="M%d,%d V%d H%d M%d,%d H%d V%d M%d,%d V%d H%d M%d,%d H%d V%d" fill="none" stroke="%s" stroke-width="1.2" opacity="0.72"/>'):format(
    x,
    y + len,
    y,
    x + len,
    x + w - len,
    y,
    x + w,
    y + len,
    x,
    y + h - len,
    y + h,
    x + len,
    x + w - len,
    y + h,
    x + w,
    y + h - len,
    color
  )
end

local function emit_typed_node(out, node, x, y, r, is_focus, compact, label_font, kind_font, max_chars)
  local p = M.palette
  local stroke = node_style(node, is_focus)
  local fill = is_focus and p.focus_fill
    or (node.kind == 'blocker' or node.kind == 'counter') and p.conflict_bg
    or p.surface
  if is_focus then
    -- WebKit createPDF strips stop-opacity on radialGradient; use crisp concentric reticle rings + crosshair ticks.
    local outer_col = node.conflict and '#47232c' or '#1f4243'
    local halo_col = node.conflict and p.red or p.mint
    out[#out + 1] = ('<circle cx="%.1f" cy="%.1f" r="%.1f" fill="none" stroke="%s" stroke-width="1.2"/>'):format(
      x,
      y,
      r + 14,
      outer_col
    )
    out[#out + 1] = ('<circle cx="%.1f" cy="%.1f" r="%.1f" fill="none" stroke="%s" stroke-width="1.15" stroke-dasharray="4,3" opacity="0.72"/>'):format(
      x,
      y,
      r + 7,
      halo_col
    )
    local t1, t2 = r + 10, r + 16
    out[#out + 1] = ('<path d="M%.1f,%.1f V%.1f M%.1f,%.1f V%.1f M%.1f,%.1f H%.1f M%.1f,%.1f H%.1f" fill="none" stroke="%s" stroke-width="1.1" opacity="0.7"/>'):format(
      x,
      y - t1,
      y - t2,
      x,
      y + t1,
      y + t2,
      x - t1,
      y,
      x - t2,
      x + t1,
      y,
      x + t2,
      halo_col
    )
  end
  local sw = is_focus and 2.5 or 1.7
  if node.kind == 'org' then
    local s = r * 1.85
    out[#out + 1] = ('<rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" rx="6" fill="%s" stroke="%s" stroke-width="%.1f"/>'):format(
      x - s / 2,
      y - s / 2,
      s,
      s,
      fill,
      stroke,
      sw
    )
  elseif node.kind == 'blocker' or node.kind == 'counter' then
    local d = r * 1.25
    out[#out + 1] = ('<polygon points="%.1f,%.1f %.1f,%.1f %.1f,%.1f %.1f,%.1f" fill="%s" stroke="%s" stroke-width="%.1f" stroke-dasharray="4,2"/>'):format(
      x,
      y - d,
      x + d,
      y,
      x,
      y + d,
      x - d,
      y,
      p.conflict_bg,
      stroke,
      sw
    )
  elseif node.kind == 'domain' or node.kind == 'artifact' then
    local pw, ph = r * 2.35, r * 1.55
    out[#out + 1] = ('<rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" rx="%.1f" fill="%s" stroke="%s" stroke-width="%.1f"/>'):format(
      x - pw / 2,
      y - ph / 2,
      pw,
      ph,
      ph / 2,
      fill,
      stroke,
      sw
    )
  elseif node.kind == 'agent' then
    out[#out + 1] = ('<circle cx="%.1f" cy="%.1f" r="%.1f" fill="none" stroke="%s" stroke-width="1" opacity="0.55"/>'):format(
      x,
      y,
      r + 3.5,
      stroke
    )
    out[#out + 1] = ('<circle cx="%.1f" cy="%.1f" r="%.1f" fill="%s" stroke="%s" stroke-width="%.1f"/>'):format(
      x,
      y,
      r,
      fill,
      stroke,
      sw
    )
  else
    out[#out + 1] = ('<circle cx="%.1f" cy="%.1f" r="%.1f" fill="%s" stroke="%s" stroke-width="%.1f"/>'):format(
      x,
      y,
      r,
      fill,
      stroke,
      sw
    )
  end
  out[#out + 1] = ('<text x="%.1f" y="%.1f" fill="%s" font-size="%d" font-weight="bold" text-anchor="middle">%s</text>'):format(
    x,
    y + (is_focus and 4.5 or 3.8),
    stroke,
    is_focus and 12 or 10,
    xml(M.kind_glyph[node.kind] or '?')
  )
  if (node.degree or 0) >= 2 and not compact then
    local bx, by = x + r * 0.85, y - r * 0.82
    out[#out + 1] = ('<circle cx="%.1f" cy="%.1f" r="7.5" fill="%s" stroke="%s" stroke-width="0.9"/>'):format(
      bx,
      by,
      p.pill,
      stroke
    )
    out[#out + 1] = ('<text x="%.1f" y="%.1f" fill="%s" font-size="8" font-weight="bold" text-anchor="middle">%d</text>'):format(
      bx,
      by + 2.8,
      p.white,
      math.min(99, node.degree)
    )
  end
  local kind_tag = (is_focus and 'TARGET · ' or '') .. node.kind:upper()
  out[#out + 1] = ('<text x="%.1f" y="%.1f" fill="%s" font-size="%d" letter-spacing="0.6" text-anchor="middle" opacity="0.92" paint-order="stroke" stroke="%s" stroke-width="3" stroke-linejoin="round">%s</text>'):format(
    x,
    y - r - (is_focus and 13 or 7),
    is_focus and p.mint or p.muted,
    kind_font,
    p.paper,
    xml(kind_tag)
  )
  out[#out + 1] = ('<text x="%.1f" y="%.1f" fill="%s" font-size="%d" font-weight="%s" text-anchor="middle" paint-order="stroke" stroke="%s" stroke-width="3.6" stroke-linejoin="round">%s</text>'):format(
    x,
    y + r + (compact and 12 or 14),
    is_focus and p.white or p.dim,
    is_focus and (compact and 11 or 12.5) or label_font,
    is_focus and 'bold' or 'normal',
    p.paper,
    xml(label_text(node.name, is_focus and (compact and 18 or 24) or max_chars))
  )
end

local function emit_graph_region(out, index, focus_id, x0, y0, w, h, opts)
  opts = opts or {}
  local p = M.palette
  local max_n = opts.max_nodes or M.max_nodes
  local chosen, set, focus = pick(index, focus_id, max_n)
  local compact = opts.compact or h < 340 or w < 600
  local r_focus = compact and 15 or 22
  local r_node = compact and 10 or 15
  local label_font = compact and 9.5 or 11.5
  local kind_font = compact and 7.5 or 9
  local max_chars = compact and 14 or 21
  local bg_col = opts.bg or p.paper
  if opts.show_grid ~= false then
    emit_grid(out, x0, y0, w, h, 24, 120, p.grid_fine, p.grid)
  end
  if not focus then
    out[#out + 1] = ('<text x="%.1f" y="%.1f" fill="%s" font-size="12" letter-spacing="1.2" text-anchor="middle">NO ENTITIES INDEXED</text>'):format(
      x0 + w / 2,
      y0 + h / 2,
      p.muted
    )
    return 0, 0, 0
  end
  local _, dist = M.neighbors(index, focus, 2)
  local rings = { {}, {}, {} }
  for _, id in ipairs(chosen) do
    if id ~= focus then
      local ring = rings[(dist[id] or 3) == 1 and 1 or (dist[id] == 2 and 2 or 3)]
      ring[#ring + 1] = id
    end
  end
  local cx, cy = x0 + w / 2, y0 + h / 2
  local mx = math.min(compact and 68 or 112, w * 0.14)
  local my = math.min(compact and 34 or 48, h * 0.15)
  local rx, ry = math.max(54, w / 2 - mx), math.max(44, h / 2 - my)
  local pos = { [focus] = { cx, cy } }
  local function place(ring, scale, phase)
    local n = #ring
    for i, id in ipairs(ring) do
      local a = -math.pi / 2 + phase + (i - 1) * 2 * math.pi / n
      pos[id] = { cx + rx * scale * math.cos(a), cy + ry * scale * math.sin(a) }
    end
  end
  local near, far = rings[1], vim.list_extend(vim.list_slice(rings[2], 1), rings[3])
  local far_phase
  if #near > 8 then
    local a, b = {}, {}
    for i, id in ipairs(near) do
      table.insert(i % 2 == 1 and a or b, id)
    end
    place(a, 0.62, 0)
    place(b, 0.84, math.pi / #a)
    near = {}
    far_phase = math.pi / math.max(#a, 1)
  else
    local near_phase = 0
    if #near == 2 then
      near_phase = math.pi / 4
    elseif #near > 0 and #near <= 6 then
      near_phase = math.pi / #near
    end
    place(near, 0.62, near_phase)
    far_phase = near_phase + math.pi / math.max(#far, #near, 2)
  end
  place(far, 0.94, far_phase)

  out[#out + 1] = ('<ellipse cx="%.1f" cy="%.1f" rx="%.1f" ry="%.1f" fill="none" stroke="%s" stroke-width="0.9" stroke-dasharray="3,6" opacity="0.45"/>'):format(
    cx,
    cy,
    rx * 0.62,
    ry * 0.62,
    p.grid
  )
  if #far > 0 then
    out[#out + 1] = ('<ellipse cx="%.1f" cy="%.1f" rx="%.1f" ry="%.1f" fill="none" stroke="%s" stroke-width="0.9" stroke-dasharray="2,8" opacity="0.32"/>'):format(
      cx,
      cy,
      rx * 0.94,
      ry * 0.94,
      p.grid
    )
    local ticks = { { '000°', cx, cy - ry * 0.94 - 5 }, { '180°', cx, cy + ry * 0.94 + 10 } }
    if rx * 0.94 + 26 < w / 2 then
      ticks[#ticks + 1] = { '090°', cx + rx * 0.94 + 14, cy + 3 }
      ticks[#ticks + 1] = { '270°', cx - rx * 0.94 - 14, cy + 3 }
    end
    for _, tk in ipairs(ticks) do
      out[#out + 1] = ('<text x="%.1f" y="%.1f" fill="%s" font-size="7.5" text-anchor="middle" opacity="0.55">%s</text>'):format(
        tk[2],
        tk[3],
        p.muted,
        tk[1]
      )
    end
  end

  local function node_r(id)
    return id == focus and r_focus or r_node
  end
  local drawn = {}
  for _, e in ipairs(index.edges) do
    if set[e.from] and set[e.to] and pos[e.from] and pos[e.to] then
      drawn[#drawn + 1] = e
    end
  end
  local conflict_edges = 0
  local edge_meta = {}
  for idx_e, e in ipairs(drawn) do
    local a, b = pos[e.from], pos[e.to]
    local dx, dy = b[1] - a[1], b[2] - a[2]
    local len = math.sqrt(dx * dx + dy * dy)
    if len > 1 then
      local ux, uy = dx / len, dy / len
      local nx, ny = -uy, ux
      local sign = (idx_e % 2 == 0) and 1 or -1
      local bow = math.min(28, len * 0.12) * sign
      local qx, qy = (a[1] + b[1]) / 2 + nx * bow, (a[2] + b[2]) / 2 + ny * bow
      local ra, rb = node_r(e.from) + 4, node_r(e.to) + 5
      local x1, y1 = a[1] + ux * ra, a[2] + uy * ra
      local x2, y2 = b[1] - ux * rb, b[2] - uy * rb
      local color, extra, sw, marker = p.grid, '', 1.2, 'arr-dim'
      if e.conflict then
        conflict_edges = conflict_edges + 1
        color, extra, sw, marker = p.red, ' stroke-dasharray="5,4"', 1.75, 'arr-conflict'
      elseif e.type == 'BRIDGE' then
        color, sw, marker = p.bridge, 1.75, 'arr-bridge'
      elseif e.from == focus or e.to == focus then
        color, sw, marker = p.dim, 1.45, 'arr-focus'
      end
      out[#out + 1] = ('<path d="M%.1f,%.1f Q%.1f,%.1f %.1f,%.1f" fill="none" stroke="%s" stroke-width="%.2f"%s marker-end="url(#%s)"/>'):format(
        x1,
        y1,
        qx,
        qy,
        x2,
        y2,
        color,
        sw,
        extra,
        marker
      )
      local t = (a[2] < b[2]) and 0.62 or (a[2] > b[2]) and 0.38 or 0.50
      local mt = 1 - t
      local px = mt * mt * x1 + 2 * mt * t * qx + t * t * x2
      local py = mt * mt * y1 + 2 * mt * t * qy + t * t * y2
      edge_meta[#edge_meta + 1] = { e = e, len = len, px = px, py = py }
    end
  end

  if opts.show_edge_pills ~= false then
    for _, em in ipairs(edge_meta) do
      local e = em.e
      local priority = e.conflict or e.type == 'BRIDGE'
      if
        (priority and (not compact or em.len >= 130))
        or (not compact and (e.from == focus or e.to == focus) and em.len >= 220)
      then
        local lbl = e.type
        local pw = #lbl * (compact and 5.2 or 6.1) + 9
        local bg = e.conflict and p.conflict_bg or p.surface
        local fg = e.conflict and p.red or e.type == 'BRIDGE' and p.bridge or p.muted
        local bd = e.conflict and p.red or e.type == 'BRIDGE' and p.bridge or p.grid
        out[#out + 1] = ('<rect x="%.1f" y="%.1f" width="%.1f" height="13" rx="3" fill="%s" stroke="%s" stroke-width="0.7" opacity="0.96"/>'):format(
          em.px - pw / 2,
          em.py - 7,
          pw,
          bg,
          bd
        )
        out[#out + 1] = ('<text x="%.1f" y="%.1f" fill="%s" font-size="%.1f" font-weight="%s" text-anchor="middle">%s</text>'):format(
          em.px,
          em.py + 2.2,
          fg,
          compact and 7.5 or 8.5,
          priority and 'bold' or 'normal',
          xml(lbl)
        )
      end
    end
  end

  for _, id in ipairs(chosen) do
    local node, at = index.by_id[id], pos[id]
    local is_focus = id == focus
    local old_paper = p.paper
    p.paper = bg_col
    emit_typed_node(out, node, at[1], at[2], node_r(id), is_focus, compact, label_font, kind_font, max_chars)
    p.paper = old_paper
  end
  return #chosen, #drawn, conflict_edges
end

------------------------------------------------------------------ SVG graph

function M.graph_html(index, focus_id, width, height, px_w, px_h)
  local p = M.palette
  width = math.max(320, math.min(3200, math.floor(tonumber(width) or 960)))
  height = math.max(200, math.min(2000, math.floor(tonumber(height) or 540)))
  px_w = px_w and math.floor(px_w) or width
  px_h = px_h and math.floor(px_h) or height
  index = type(index) == 'table' and index.by_id and index or M.build({})
  local footer_h = 28
  local out = html_open(px_w, px_h, width, height)
  local chosen_n, drawn_edges, conflict_edges =
    emit_graph_region(out, index, focus_id, 0, 0, width, height - footer_h, {
      max_nodes = M.max_nodes,
      bg = p.paper,
      show_grid = true,
      show_edge_pills = true,
    })
  emit_reticles(out, 10, 10, width - 20, height - footer_h - 20, 12, p.grid)

  local fy = height - footer_h
  out[#out + 1] = ('<rect x="0" y="%d" width="%d" height="%d" fill="%s"/>'):format(
    fy,
    width,
    footer_h,
    p.surface
  )
  out[#out + 1] = ('<line x1="0" y1="%d" x2="%d" y2="%d" stroke="%s" stroke-width="1"/>'):format(
    fy,
    width,
    fy,
    p.card_border
  )
  local lx, ly = 14, fy + 18
  for _, item in ipairs({
    { p.mint, 'TARGET/AGENT' },
    { p.blue, 'ORG' },
    { p.cyan, 'PERSON' },
    { p.violet, 'REPORT/FILE' },
    { p.bridge, 'BRIDGE' },
    { p.red, 'RISK' },
  }) do
    if lx + 115 > width - 190 then
      break
    end
    out[#out + 1] = ('<rect x="%d" y="%d" width="8" height="8" rx="1.5" fill="%s"/>'):format(
      lx,
      ly - 7,
      item[1]
    )
    out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="9.5" letter-spacing="0.4">%s</text>'):format(
      lx + 12,
      ly,
      p.muted,
      xml(item[2])
    )
    lx = lx + 26 + #item[2] * 6.4
  end
  local meta = ('NODES %d/%d · EDGES %d · CONFLICTS %d'):format(
    chosen_n,
    #(index.nodes or index.entities),
    drawn_edges,
    conflict_edges
  )
  out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="9.5" text-anchor="end">%s</text>'):format(
    width - 14,
    ly,
    conflict_edges > 0 and p.red or p.dim,
    xml(meta)
  )
  out[#out + 1] = '</svg></body></html>'
  return table.concat(out, '\n')
end

---------------------------------------------------------------- Overview HUD

local function emit_card(out, x, y, w, h, accent, bg)
  local p = M.palette
  out[#out + 1] = ('<rect x="%d" y="%d" width="%d" height="%d" rx="6" fill="%s" stroke="%s" stroke-width="1"/>'):format(
    x,
    y,
    w,
    h,
    bg or p.surface,
    p.card_border
  )
  if accent then
    out[#out + 1] = ('<rect x="%d" y="%d" width="%d" height="2.5" rx="1" fill="%s"/>'):format(
      x + 8,
      y + 1,
      math.max(12, w - 16),
      accent
    )
  end
end

local function emit_kpi(out, x, y, w, h, label, value, value_col, accent, sub, bg, bar_segs)
  local p = M.palette
  emit_card(out, x, y, w, h, accent, bg)
  out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="8.5" letter-spacing="1.4" font-weight="bold">%s</text>'):format(
    x + 12,
    y + 19,
    p.muted,
    xml(label)
  )
  local val_str = label_text(value, 18)
  local val_chars = vim.fn.strchars(val_str)
  local val_size = w < 170 and (val_chars > 10 and 14 or val_chars > 7 and 17 or 22)
    or (val_chars > 10 and 15 or val_chars > 7 and 19 or 26)
  out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="%d" font-weight="bold">%s</text>'):format(
    x + 12,
    y + 50,
    value_col,
    val_size,
    xml(val_str)
  )
  if bar_segs and #bar_segs > 0 then
    local bx, by, bw, bh = x + 12, y + h - 22, math.max(20, w - 24), 5
    out[#out + 1] = ('<rect x="%d" y="%d" width="%d" height="%d" rx="2" fill="%s"/>'):format(
      bx,
      by,
      bw,
      bh,
      p.deep
    )
    local total = 0
    for _, seg in ipairs(bar_segs) do
      total = total + math.max(0, seg[1] or 0)
    end
    if total > 0 then
      local cur = bx
      for _, seg in ipairs(bar_segs) do
        local v = math.max(0, seg[1] or 0)
        if v > 0 then
          local sw = math.max(2, math.floor(bw * v / total + 0.5))
          if cur + sw > bx + bw then
            sw = bx + bw - cur
          end
          if sw > 0 then
            out[#out + 1] = ('<rect x="%d" y="%d" width="%d" height="%d" rx="1.5" fill="%s"/>'):format(
              cur,
              by,
              sw,
              bh,
              seg[2]
            )
            cur = cur + sw
          end
        end
      end
    end
  end
  out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="9.5">%s</text>'):format(
    x + 12,
    y + h - 7,
    p.dim,
    xml(label_text(sub, math.max(14, math.floor((w - 20) / 5.9))))
  )
end

function M.overview_hud_html(s, index, width, height, px_w, px_h)
  local p = M.palette
  s = type(s) == 'table' and s or {}
  index = type(index) == 'table' and index.by_id and index or M.build(s)
  local w, h =
    math.max(480, math.min(1600, math.floor(tonumber(width) or 960))),
    math.max(280, math.min(1200, math.floor(tonumber(height) or 520)))
  px_w = px_w and math.floor(px_w) or w
  px_h = px_h and math.floor(px_h) or h

  local ts = index.tasks_summary
    or { total = 0, todo = 0, doing = 0, review = 0, blocked = 0, applied = 0, done = 0 }
  local ag = index.agents_summary or { total = 0, working = 0, waiting = 0, failed = 0, idle = 0 }
  local rk = index.risk_summary or { needs_you = 0, blocked = 0, disputed = 0, contradictions = 0, total = 0 }
  local st = index.stats or {}

  local fig
  if
    type(s.pinned_visual) == 'table'
    and type(s.pinned_visual.path) == 'string'
    and (not s.pinned_visual.group or (s.group and s.pinned_visual.group == s.group.id))
  then
    fig = s.pinned_visual
  elseif index.figures and #index.figures > 0 then
    local idx_f = ((tonumber(s.figure_idx) or 1) - 1) % #index.figures + 1
    fig = index.figures[idx_f]
  end
  local fig_uri = fig and M.safe_data_uri(s.group or index.group, fig.path) or nil

  local pad, gap = 14, 10
  local right_x = pad + math.floor((w - 2 * pad - gap) * 0.58) + gap
  local right_w = w - pad - right_x
  local left_w = right_x - gap - pad
  local row2_y, row2_h = 148, h - 148 - pad

  local defs_extra = ''
  if fig_uri then
    defs_extra = ('<clipPath id="img-clip"><rect x="%d" y="%d" width="%d" height="%d" rx="4"/></clipPath>'):format(
      right_x + 12,
      row2_y + 34,
      math.max(20, right_w - 24),
      math.max(20, row2_h - 62)
    )
  end
  local out = html_open(px_w, px_h, w, h, defs_extra)

  local ws_name = str(s.group and s.group.name or index.group and index.group.name or 'WORKSPACE', 24):upper()
  local mode = (st.reports or 0) > 0 and 'OSINT LIVE' or 'DAY-1 INTEL'
  local pulse_col = s.online == false and p.red or ag.working > 0 and p.mint or p.cyan
  out[#out + 1] = ('<circle cx="%d" cy="27" r="7" fill="%s" opacity="0.24"/>'):format(pad + 8, pulse_col)
  out[#out + 1] = ('<circle cx="%d" cy="27" r="3.6" fill="%s"/>'):format(pad + 8, pulse_col)
  out[#out + 1] = ('<text x="%d" y="31" fill="%s" font-size="12.5" font-weight="bold" letter-spacing="1.0">OP // %s</text>'):format(
    pad + 22,
    p.white,
    xml(ws_name)
  )
  local pill_x = math.min(w - 240, pad + 84 + #ws_name * 9.5)
  local mode_w = #mode * 6.5 + 16
  out[#out + 1] = ('<rect x="%.1f" y="18" width="%.1f" height="17" rx="3" fill="%s" stroke="%s" stroke-width="0.8"/>'):format(
    pill_x,
    mode_w,
    p.pill,
    p.card_border
  )
  out[#out + 1] = ('<text x="%.1f" y="29.5" fill="%s" font-size="8.5" font-weight="bold" letter-spacing="0.9" text-anchor="middle">%s</text>'):format(
    pill_x + mode_w / 2,
    (st.reports or 0) > 0 and p.mint or p.cyan,
    xml(mode)
  )
  local status_txt = (s.online == false and 'OFFLINE' or 'ONLINE')
    .. (' · %d AGENTS · %s'):format(ag.total, os.date('%d %b %H:%M'))
  out[#out + 1] = ('<text x="%d" y="30" fill="%s" font-size="9.5" text-anchor="end">%s</text>'):format(
    w - pad,
    s.online == false and p.red or p.dim,
    xml(status_txt)
  )
  out[#out + 1] = ('<line x1="%d" y1="44" x2="%d" y2="44" stroke="%s" stroke-width="1"/>'):format(
    pad,
    w - pad,
    p.card_border
  )

  local cw = math.floor((w - 2 * pad - 3 * gap) / 4)
  local ky, kh = 52, 86
  local sw_sub = ag.failed > 0 and ('! %d failed · %d working'):format(ag.failed, ag.working)
    or ('%d working · %d waiting'):format(ag.working, ag.waiting)
  emit_kpi(
    out,
    pad,
    ky,
    cw,
    kh,
    'SWARM / AGENTS',
    ('%d/%d'):format(ag.working, ag.total),
    ag.failed > 0 and p.red or ag.working > 0 and p.mint or p.white,
    p.cyan,
    sw_sub,
    nil,
    { { ag.working, p.mint }, { ag.waiting, p.violet }, { ag.failed, p.red }, { ag.idle, p.grid } }
  )

  local completed = ts.done + ts.applied
  local pf_sub = ('%d active · %d rev · %d blk'):format(ts.doing, ts.review, ts.blocked)
  emit_kpi(
    out,
    pad + cw + gap,
    ky,
    cw,
    kh,
    'PIPELINE FUNNEL',
    ('%d/%d'):format(completed, ts.total),
    p.white,
    p.mint,
    pf_sub,
    nil,
    {
      { completed, p.mint },
      { ts.doing, p.cyan },
      { ts.review, p.amber },
      { ts.blocked, p.red },
      { ts.todo, p.grid },
    }
  )

  local has_risk = rk.total > 0
  local rk_sub = ('%d blk · %d inbx · %d disp'):format(rk.blocked, rk.needs_you, rk.disputed)
  emit_kpi(
    out,
    pad + 2 * (cw + gap),
    ky,
    cw,
    kh,
    'RISK / ATTENTION',
    has_risk and tostring(rk.total) or 'CLEAR',
    has_risk and p.red or p.mint,
    has_risk and p.red or p.mint,
    rk_sub,
    has_risk and p.conflict_bg or p.surface,
    {
      { rk.blocked, p.red },
      { rk.needs_you, p.amber },
      { rk.disputed, p.violet },
      { has_risk and 0 or 1, p.mint },
    }
  )

  local ig_sub = ('%d links · %d org · %d file'):format(
    st.edges or #index.edges,
    st.orgs or 0,
    st.artifacts or 0
  )
  emit_kpi(
    out,
    pad + 3 * (cw + gap),
    ky,
    w - pad - (pad + 3 * (cw + gap)),
    kh,
    'INTEL GRAPH',
    tostring(#(index.nodes or index.entities)),
    p.white,
    p.violet,
    ig_sub,
    nil,
    {
      { st.orgs or 0, p.blue },
      { st.domains or 0, p.cyan },
      { st.bridges or 0, p.bridge },
      { st.artifacts or 0, p.violet },
      { st.reports or 0, p.mint },
    }
  )

  emit_card(out, pad, row2_y, left_w, row2_h, p.cyan, p.surface)
  out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="8.5" letter-spacing="1.4" font-weight="bold">TOPOLOGY // LIVE ENTITY GRAPH</text>'):format(
    pad + 12,
    row2_y + 19,
    p.muted
  )
  local well_x, well_y, well_w, well_h = pad + 10, row2_y + 28, left_w - 20, row2_h - 38
  out[#out + 1] = ('<rect x="%d" y="%d" width="%d" height="%d" rx="4" fill="%s" stroke="%s" stroke-width="0.8"/>'):format(
    well_x,
    well_y,
    well_w,
    well_h,
    p.deep,
    p.card_border
  )
  local shown_m, edges_m = emit_graph_region(out, index, s.graph_focus, well_x, well_y, well_w, well_h, {
    max_nodes = 12,
    compact = true,
    bg = p.deep,
    show_grid = true,
    show_edge_pills = true,
  })
  emit_reticles(out, well_x + 6, well_y + 6, well_w - 12, well_h - 12, 8, p.grid)
  out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="8.5" text-anchor="end">%dN · %dE</text>'):format(
    pad + left_w - 12,
    row2_y + 19,
    p.dim,
    shown_m,
    edges_m
  )

  emit_card(out, right_x, row2_y, right_w, row2_h, fig_uri and p.mint or p.blue, p.surface)
  if fig_uri then
    local title = label_text(fig.title or fig.caption or vim.fs.basename(fig.path), 24):upper()
    out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="8.5" letter-spacing="1.2" font-weight="bold">VISUAL // %s</text>'):format(
      right_x + 12,
      row2_y + 19,
      p.muted,
      xml(title)
    )
    if index.figures and #index.figures > 1 then
      local idx_f = ((tonumber(s.figure_idx) or 1) - 1) % #index.figures + 1
      out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="8.5" text-anchor="end">[%d/%d]</text>'):format(
        right_x + right_w - 12,
        row2_y + 19,
        p.mint,
        idx_f,
        #index.figures
      )
    end
    local ix, iy, iw, ih = right_x + 12, row2_y + 34, math.max(20, right_w - 24), math.max(20, row2_h - 62)
    out[#out + 1] = ('<rect x="%d" y="%d" width="%d" height="%d" rx="4" fill="%s" stroke="%s" stroke-width="0.8"/>'):format(
      ix,
      iy,
      iw,
      ih,
      p.deep,
      p.card_border
    )
    out[#out + 1] = ('<image href="%s" x="%d" y="%d" width="%d" height="%d" preserveAspectRatio="xMidYMid meet" clip-path="url(#img-clip)"/>'):format(
      fig_uri,
      ix + 4,
      iy + 4,
      math.max(12, iw - 8),
      math.max(12, ih - 8)
    )
    emit_reticles(out, ix + 5, iy + 5, iw - 10, ih - 10, 8, p.mint)
    out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="9">%s</text>'):format(
      right_x + 12,
      row2_y + row2_h - 11,
      p.dim,
      xml(label_text(fig.caption or vim.fs.basename(fig.path), math.floor((right_w - 24) / 5.5)))
    )
  else
    out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="8.5" letter-spacing="1.2" font-weight="bold">PIPELINE &amp; TOP ENTITIES</text>'):format(
      right_x + 12,
      row2_y + 19,
      p.muted
    )
    local bx, bw = right_x + 14, math.max(40, right_w - 28)
    local cy = row2_y + 42
    local pmax = math.max(1, ts.total)
    local stages = {
      { 'APPLIED / DONE', completed, p.mint },
      { 'ACTIVE / DOING', ts.doing, p.cyan },
      { 'REVIEW', ts.review, p.amber },
      { 'BLOCKED', ts.blocked, p.red },
      { 'PENDING / TODO', ts.todo, p.grid },
    }
    for _, sg in ipairs(stages) do
      local bar_w = math.max(20, bw - 104)
      local fw = math.floor(bar_w * sg[2] / pmax + 0.5)
      out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="8.5">%s</text>'):format(
        bx,
        cy,
        p.dim,
        xml(sg[1])
      )
      out[#out + 1] = ('<rect x="%d" y="%d" width="%d" height="8" rx="2" fill="%s"/>'):format(
        bx + 82,
        cy - 7,
        bar_w,
        p.deep
      )
      if sg[2] > 0 then
        out[#out + 1] = ('<rect x="%d" y="%d" width="%d" height="8" rx="2" fill="%s"/>'):format(
          bx + 82,
          cy - 7,
          math.max(4, fw),
          sg[3]
        )
      end
      out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="9" font-weight="bold" text-anchor="end">%d</text>'):format(
        right_x + right_w - 14,
        cy,
        sg[2] > 0 and p.white or p.muted,
        sg[2]
      )
      cy = cy + 21
    end
    cy = cy + 6
    out[#out + 1] = ('<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="%s" stroke-width="0.8"/>'):format(
      bx,
      cy - 10,
      right_x + right_w - 14,
      cy - 10,
      p.card_border
    )
    out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="8.5" letter-spacing="1.2" font-weight="bold">TOP ORGS &amp; DOMAINS</text>'):format(
      bx,
      cy + 4,
      p.muted
    )
    cy = cy + 20
    local orgs = index.top_orgs or {}
    if #orgs == 0 then
      out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="9.5">No orgs or domains indexed yet</text>'):format(
        bx,
        cy + 8,
        p.muted
      )
    else
      local omax = math.max(1, orgs[1].count)
      for i = 1, math.min(#orgs, 5) do
        if cy > row2_y + row2_h - 10 then
          break
        end
        local og = orgs[i]
        local bar_w = math.max(20, bw - 122)
        local fw = math.floor(bar_w * og.count / omax + 0.5)
        local col = og.conflict and p.red or og.kind == 'domain' and p.cyan or p.blue
        out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="9">%s</text>'):format(
          bx,
          cy,
          p.text,
          xml(label_text(og.name, 15))
        )
        out[#out + 1] = ('<rect x="%d" y="%d" width="%d" height="7" rx="2" fill="%s"/>'):format(
          bx + 98,
          cy - 6,
          bar_w,
          p.deep
        )
        out[#out + 1] = ('<rect x="%d" y="%d" width="%d" height="7" rx="2" fill="%s"/>'):format(
          bx + 98,
          cy - 6,
          math.max(4, fw),
          col
        )
        out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="8.5" text-anchor="end">%d</text>'):format(
          right_x + right_w - 14,
          cy,
          p.dim,
          og.count
        )
        cy = cy + 20
      end
    end
  end

  out[#out + 1] = '</svg></body></html>'
  return table.concat(out, '\n')
end

function M.all_ops_hud_html(s, _, width, height, px_w, px_h)
  local p = M.palette
  s = type(s) == 'table' and s or {}
  local w, h =
    math.max(480, math.min(1600, math.floor(tonumber(width) or 960))),
    math.max(280, math.min(1200, math.floor(tonumber(height) or 520)))
  px_w = px_w and math.floor(px_w) or w
  px_h = px_h and math.floor(px_h) or h
  local groups = list(s.groups, caps.groups)
  local inbox = list(s.inbox_rows, caps.inbox)

  local needs, tech = 0, 0
  local by_ws = {}
  for _, row in ipairs(inbox) do
    local k = str(row.kind, 24)
    local gid = str(row.group, 200)
    by_ws[gid] = by_ws[gid] or { total = 0, tech = 0, needs = 0 }
    by_ws[gid].total = by_ws[gid].total + 1
    local is_tech = row.technical == true or k == 'blocked' or k == 'stopped'
    if is_tech then
      tech = tech + 1
      by_ws[gid].tech = by_ws[gid].tech + 1
    else
      needs = needs + 1
      by_ws[gid].needs = by_ws[gid].needs + 1
    end
  end
  local total_alerts = needs + tech

  local pad, gap = 14, 10
  local out = html_open(px_w, px_h, w, h)
  out[#out + 1] = ('<circle cx="%d" cy="27" r="7" fill="%s" opacity="0.24"/>'):format(pad + 8, p.mint)
  out[#out + 1] = ('<circle cx="%d" cy="27" r="3.6" fill="%s"/>'):format(pad + 8, p.mint)
  out[#out + 1] = ('<text x="%d" y="31" fill="%s" font-size="12.5" font-weight="bold" letter-spacing="1.0">ALL OPS // GLOBAL COMMAND</text>'):format(
    pad + 22,
    p.white
  )
  out[#out + 1] = ('<text x="%d" y="30" fill="%s" font-size="9.5" text-anchor="end">%d SPACES · %d ALERTS</text>'):format(
    w - pad,
    total_alerts > 0 and p.amber or p.mint,
    #groups,
    total_alerts
  )
  out[#out + 1] = ('<line x1="%d" y1="44" x2="%d" y2="44" stroke="%s" stroke-width="1"/>'):format(
    pad,
    w - pad,
    p.card_border
  )

  local cw = math.floor((w - 2 * pad - 3 * gap) / 4)
  local ky, kh = 52, 86
  emit_kpi(out, pad, ky, cw, kh, 'WORKSPACES', tostring(#groups), p.white, p.cyan, 'monitored spaces')
  emit_kpi(
    out,
    pad + cw + gap,
    ky,
    cw,
    kh,
    'NEEDS YOU',
    needs > 0 and tostring(needs) or 'CLEAR',
    needs > 0 and p.red or p.mint,
    needs > 0 and p.red or p.mint,
    'global attention queue',
    needs > 0 and p.conflict_bg or p.surface
  )
  emit_kpi(
    out,
    pad + 2 * (cw + gap),
    ky,
    cw,
    kh,
    'TECHNICAL',
    tostring(tech),
    tech > 0 and p.red or p.dim,
    tech > 0 and p.red or p.grid,
    'blocked or stopped'
  )
  emit_kpi(
    out,
    pad + 3 * (cw + gap),
    ky,
    w - pad - (pad + 3 * (cw + gap)),
    kh,
    'ACTIVE SPACE',
    label_text(s.group and s.group.name or 'NONE', 18):upper(),
    p.mint,
    p.mint,
    'current command focus'
  )

  local row2_y, row2_h = 148, h - 148 - pad
  local left_w = math.floor((w - 2 * pad - gap) * 0.60)
  local right_x = pad + left_w + gap
  local right_w = w - pad - right_x

  emit_card(out, pad, row2_y, left_w, row2_h, p.cyan, p.surface)
  out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="8.5" letter-spacing="1.4" font-weight="bold">WORKSPACE TELEMETRY MATRIX</text>'):format(
    pad + 12,
    row2_y + 19,
    p.muted
  )
  local max_load = 1
  for _, g in ipairs(groups) do
    local c = by_ws[str(g.id, 200)]
    if c and c.total > max_load then
      max_load = c.total
    end
  end
  local gy = row2_y + 42
  local bw = math.max(40, left_w - 190)
  for i = 1, math.min(#groups, 10) do
    if gy > row2_y + row2_h - 12 then
      break
    end
    local g = groups[i]
    local c = by_ws[str(g.id, 200)] or { total = 0, tech = 0, needs = 0 }
    local active = s.group and s.group.id == g.id
    out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="9.5" font-weight="%s">%s</text>'):format(
      pad + 14,
      gy,
      active and p.mint or p.text,
      active and 'bold' or 'normal',
      xml(label_text((active and '▸ ' or '  ') .. str(g.name, 20), 18))
    )
    out[#out + 1] = ('<rect x="%d" y="%d" width="%d" height="8" rx="2" fill="%s"/>'):format(
      pad + 132,
      gy - 7,
      bw,
      p.deep
    )
    if c.total > 0 then
      out[#out + 1] = ('<rect x="%d" y="%d" width="%d" height="8" rx="2" fill="%s"/>'):format(
        pad + 132,
        gy - 7,
        math.max(4, math.floor(bw * c.total / max_load + 0.5)),
        c.tech > 0 and p.red or p.amber
      )
    end
    local badge = (c.needs > 0 and c.tech > 0) and ('!%d ×%d'):format(c.needs, c.tech)
      or c.tech > 0 and ('×%d'):format(c.tech)
      or c.needs > 0 and ('!%d'):format(c.needs)
      or 'OK'
    out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="9" font-weight="bold" text-anchor="end">%s</text>'):format(
      pad + left_w - 14,
      gy,
      c.tech > 0 and p.red or c.needs > 0 and p.amber or p.mint,
      badge
    )
    gy = gy + 24
  end

  emit_card(out, right_x, row2_y, right_w, row2_h, needs > 0 and p.red or p.mint, p.surface)
  out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="8.5" letter-spacing="1.2" font-weight="bold">GLOBAL ATTENTION QUEUE</text>'):format(
    right_x + 12,
    row2_y + 19,
    p.muted
  )
  local ay = row2_y + 42
  if #inbox == 0 then
    out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="10">All workspaces clear</text>'):format(
      right_x + 14,
      ay,
      p.mint
    )
  else
    for i = 1, math.min(#inbox, 7) do
      if ay > row2_y + row2_h - 12 then
        break
      end
      local row = inbox[i]
      local k = str(row.kind, 24)
      local pip = (row.technical == true or k == 'blocked' or k == 'stopped') and p.red or p.amber
      out[#out + 1] = ('<circle cx="%d" cy="%d" r="3" fill="%s"/>'):format(right_x + 16, ay - 3, pip)
      out[#out + 1] = ('<text x="%d" y="%d" fill="%s" font-size="9">%s</text>'):format(
        right_x + 25,
        ay,
        p.text,
        xml(label_text(str(row.title, 34), math.max(12, math.floor((right_w - 40) / 5.8))))
      )
      ay = ay + 24
    end
  end

  out[#out + 1] = '</svg></body></html>'
  return table.concat(out, '\n')
end

--------------------------------------------------------------- async renders

local function run_helper(html, px_w, px_h, done)
  local function finish(...)
    local args = { n = select('#', ...), ... }
    vim.schedule(function()
      done(unpack(args, 1, args.n))
    end)
  end
  local noop = function() end
  local helper = M.resolve_helper()
  if not helper then
    finish('unavailable')
    return noop
  end
  local cancelled, job = false, nil
  local ok, started = pcall(
    vim.system,
    { helper, tostring(px_w), tostring(px_h), '1' },
    { stdin = html, timeout = 12000 },
    function(result)
      if cancelled then
        return
      end
      local png = result.stdout
      vim.schedule(function()
        if cancelled then
          return
        end
        if result.code ~= 0 or type(png) ~= 'string' or not vim.startswith(png, '\137PNG\r\n\26\n') then
          return done('Could not render visual')
        end
        done(nil, png)
      end)
    end
  )
  if not ok then
    finish('Cannot start WebKit')
    return noop
  end
  job = started
  return function()
    cancelled = true
    pcall(job.kill, job, 9)
  end
end

function M.render_graph_png(index, focus_id, width, height, done)
  local w, h, px_w, px_h = M.retina_size(width, height)
  local ok_html, html = pcall(M.graph_html, index, focus_id, w, h, px_w, px_h)
  if not ok_html then
    vim.schedule(function()
      done('Could not build graph')
    end)
    return function() end
  end
  return run_helper(html, px_w, px_h, done)
end

function M.render_overview_png(s, index, width, height, done)
  local w, h, px_w, px_h = M.retina_size(width, height)
  local builder = (type(s) == 'table' and s.all_ops) and M.all_ops_hud_html or M.overview_hud_html
  local ok_html, html = pcall(builder, s, index, w, h, px_w, px_h)
  if not ok_html then
    vim.schedule(function()
      done('Could not build overview HUD')
    end)
    return function() end
  end
  return run_helper(html, px_w, px_h, done)
end

----------------------------------------------------------------- hover cards

local function wrap(text, width)
  local out = {}
  for _, para in ipairs(vim.split(text, '\n', { plain = true })) do
    local line = ''
    for word in para:gmatch('%S+') do
      if line ~= '' and vim.fn.strdisplaywidth(line .. ' ' .. word) > width then
        out[#out + 1] = line
        line = word
      else
        line = line == '' and word or line .. ' ' .. word
      end
    end
    out[#out + 1] = line
  end
  return out
end
M.wrap = wrap

local glyph = { verified = '✓', disputed = '✗', unverified = '?' }

function M.hover_lines(index, id)
  local node = type(index) == 'table' and index.by_id and index.by_id[id or '']
  if not node then
    return { 'Nothing selected.' }, 'Dossier'
  end
  local lines = {}
  local function add(text, width)
    for _, l in ipairs(wrap(str(text, 1200), width or 64)) do
      lines[#lines + 1] = l
    end
  end
  if node.kind == 'bridge' then
    local a = index.by_id[node.a]
    local b = index.by_id[node.b]
    lines[#lines + 1] = ('⟁ BRIDGE · matched by %s'):format(str(node.via, 40))
    lines[#lines + 1] = ''
    if a then
      add(('A: %s (%s · %s)'):format(a.name, a.kind, a.surface))
      if a.summary and a.summary ~= '' then
        add('   ' .. a.summary)
      end
    end
    lines[#lines + 1] = ''
    if b then
      add(('B: %s (%s · %s)'):format(b.name, b.kind, b.surface))
      if b.summary and b.summary ~= '' then
        add('   ' .. b.summary)
      end
    end
    local title = node.label or node.name
    if not title:find('⟁', 1, true) then
      title = '⟁ ' .. title
    end
    return lines, label_text(title, 48)
  end
  if node.kind == 'claim' then
    lines[#lines + 1] = ('%s %s'):format(glyph[node.status] or '?', node.status:upper())
      .. (node.confidence and (' · %d%% confidence'):format(math.floor(node.confidence * 100 + 0.5)) or '')
    lines[#lines + 1] = ''
    add(node.text)
    if node.counter then
      lines[#lines + 1] = ''
      lines[#lines + 1] = '✗ Counter-evidence'
      add(node.counter)
    end
    if #node.sources > 0 then
      lines[#lines + 1] = ''
      lines[#lines + 1] = 'Sources'
      for _, src in ipairs(node.sources) do
        add(('  [%s] %s'):format(tostring(src.ref), str(src.title, 100)))
      end
    end
    lines[#lines + 1] = ''
    add('In ' .. str(node.report_title, 100))
    return lines, 'Claim'
  end
  lines[#lines + 1] = ('%s · %s'):format(node.kind, node.surface)
  if node.role or node.org then
    add((node.role or '') .. (node.role and node.org and ' @ ' or '') .. (node.org or ''))
  end
  if node.summary and node.summary ~= '' then
    lines[#lines + 1] = ''
    add(node.summary)
  end
  if node.status and node.status ~= '' then
    lines[#lines + 1] = 'Status: ' .. node.status
  end
  local rels = M.relations(index, id)
  if #rels > 0 then
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'Relations'
    for i, r in ipairs(rels) do
      if i > 8 then
        lines[#lines + 1] = ('  … %d more'):format(#rels - 8)
        break
      end
      local mark = r.edge.conflict and '✗' or r.edge.type == 'BRIDGE' and '⟁' or '·'
      lines[#lines + 1] = ('%s %s  %s'):format(mark, r.edge.type, label_text(r.node.name, 40))
    end
  end
  if node.links and #node.links > 0 then
    lines[#lines + 1] = ''
    lines[#lines + 1] = ('%d link%s (gx in the report)'):format(#node.links, #node.links == 1 and '' or 's')
  end
  return lines, label_text(node.name, 48)
end

return M
