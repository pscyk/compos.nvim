-- Keep setup independent of the daemon. Resolve options before replacing
-- the active client so a typo cannot leave a half-configured session.
local M = {}

---@class ComposCalendarOptions
---@field provider? 'auto'|'compos'|'google'|'eventkit'
---@field account? string Google account email or Compos ID.
---@field self_emails? string[] Exclude these addresses from attendees.
---@field all_google? boolean Read connected Google accounts together.
---@field days? integer Look ahead 1–90 days.

---@class ComposMarkdownOptions
---@field inline_images? boolean Show dashboard figures initially.
---@field keys? table<string, string|false>|false Override individual actions, or turn off the extra mappings.

---@class ComposInlineOptions
---@field enabled? boolean Allow explicit inline requests in editable file buffers.
---@field keys? table<string, string|false>|false Buffer-local ask, line and menu shortcuts.
---@field max_lines? integer Maximum virtual preview height including controls.
---@field poll_ms? integer Interval for reading a running turn.

---@class ComposLiveOptions
---@field graphics? boolean Use image.nvim on graphics terminals.
---@field layout? 'halves'|'columns'|'keep' Initial layout for a new, ungrouped frame.
---@field refresh_ms? integer Interval between visible app snapshots.
---@field preview_ms? integer Wait after a cursor movement before asking for a row preview.

---@class ComposOptions
---@field socket? string Local Compos socket path.
---@field default_workspace? string Initial workspace before navigation has been saved.
---@field jobs_workspace? string
---@field research_workspace? string
---@field meetings_workspace? string
---@field cockpit_default? boolean Prefer Overview on first visit to named workspaces too.
---@field inbox? boolean Open the inbox automatically on new requests.
---@field question_notifications? boolean Show Neovim alerts while the workspace is active.
---@field workspace_tabs? boolean Show the separate workspace strip in the board's winbar.
---@field workspace_events? boolean Use the optional resumable workspace event bridge.
---@field refresh_ms? integer Workspace refresh period, minimum 1000.
---@field chat_ms? integer Active chat refresh period, minimum 300.
---@field timeout_ms? integer Socket request timeout.
---@field calendar? ComposCalendarOptions
---@field markdown? ComposMarkdownOptions
---@field inline? ComposInlineOptions
---@field live? ComposLiveOptions

local defaults = {
  workspace_tabs = true,
  workspace_events = false,
  live = { graphics = true, layout = 'halves', refresh_ms = 1500, preview_ms = 110 },
  refresh_ms = 4500,
  chat_ms = 1000,
  timeout_ms = 15000,
  jobs_workspace = 'Job Applications',
  research_workspace = 'Deep Research',
  meetings_workspace = 'Meetings',
  cockpit_default = false,
  inbox = true,
  question_notifications = true,
  calendar = { provider = 'auto', days = 30, all_google = true },
  markdown = { inline_images = true },
  inline = { enabled = true, max_lines = 10, poll_ms = 350 },
}

local function nonempty(path, value)
  assert(
    type(value) == 'string' and vim.trim(value) ~= '' and not value:find('%c'),
    path .. ' must be a nonempty string without control characters'
  )
end

local function options(path, supplied, base, optional)
  assert(type(supplied) == 'table', path .. ' must be a table')
  for name, value in pairs(supplied) do
    local field = path .. '.' .. tostring(name)
    local expected = base[name]
    if expected == nil then
      assert(optional and optional[name], 'Unknown option ' .. field)
    elseif type(expected) == 'string' then
      nonempty(field, value)
    elseif type(expected) == 'number' then
      assert(
        type(value) == 'number' and value % 1 == 0 and value > 0 and value <= 2147483647,
        field .. ' must be a positive integer up to 2147483647'
      )
    else
      vim.validate(field, value, type(expected))
    end
  end
end

---@param opts? ComposOptions
---@return ComposOptions
function M.resolve(opts)
  if opts == nil then
    opts = {}
  end
  options('compos', opts, defaults, { socket = true, default_workspace = true })
  for _, name in ipairs({ 'socket', 'default_workspace' }) do
    if opts[name] ~= nil then
      nonempty('compos.' .. name, opts[name])
    end
  end
  local calendar, markdown = opts.calendar or {}, opts.markdown or {}
  options('calendar', calendar, defaults.calendar, { account = true, self_emails = true })
  options('markdown', markdown, defaults.markdown, { keys = true })
  options('inline', opts.inline or {}, defaults.inline, { keys = true })
  local live = opts.live or {}
  options('live', live, defaults.live)
  assert(
    vim.tbl_contains({ 'keep', 'halves', 'columns' }, live.layout or defaults.live.layout),
    'live.layout must be keep, halves or columns'
  )
  if calendar.account ~= nil then
    nonempty('calendar.account', calendar.account)
  end
  if calendar.self_emails ~= nil then
    assert(
      type(calendar.self_emails) == 'table' and vim.islist(calendar.self_emails),
      'calendar.self_emails must be a list of email addresses'
    )
    for i, email in ipairs(calendar.self_emails) do
      nonempty('calendar.self_emails[' .. i .. ']', email)
    end
  end
  require('compos.md_keys').validate(markdown.keys)
  -- tbl_deep_extend may share nested values with either input.
  local cfg = vim.deepcopy(vim.tbl_deep_extend('force', defaults, opts))
  assert(
    vim.tbl_contains({ 'auto', 'compos', 'google', 'eventkit' }, cfg.calendar.provider),
    'calendar.provider must be auto, compos, google or eventkit'
  )
  assert(
    cfg.inline.max_lines >= 3 and cfg.inline.max_lines <= 40,
    'inline.max_lines must be between 3 and 40'
  )
  assert(cfg.inline.poll_ms >= 100, 'inline.poll_ms must be at least 100')
  cfg.inline.keys = require('compos.inline_keys').resolve(cfg.inline.keys)
  assert(cfg.calendar.days <= 90, 'calendar.days must be between 1 and 90')
  cfg.refresh_ms = math.max(1000, cfg.refresh_ms)
  cfg.chat_ms = math.max(300, cfg.chat_ms)
  cfg.live.refresh_ms = math.max(400, cfg.live.refresh_ms)
  cfg.live.preview_ms = math.max(30, cfg.live.preview_ms)
  return cfg
end

function M.jobs_workspace(s)
  return (s.config and s.config.jobs_workspace) or defaults.jobs_workspace
end

-- An applications project alone is enough to show the jobs view. A direct
-- application also requires the explicitly named workspace and daemon checks.
function M.is_jobs_workspace(s)
  return s.group ~= nil and s.group.name == M.jobs_workspace(s)
end

return M
