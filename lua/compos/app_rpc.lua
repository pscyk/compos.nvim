-- Only named app operations reach Scheme. Values (including click IDs, paths,
-- buffer names and text) go through the same data encoder as the dashboard.
local rpc = require('compos.rpc')
local str, num = rpc.str, rpc.num
local M = {}
local source = vim.fs.dirname(assert(vim.uv.fs_realpath(debug.getinfo(1, 'S').source:sub(2))))
local bridge = source .. '/support/app.scm'
local examples = vim.fs.dirname(vim.fs.dirname(source)) .. '/examples/'
-- Both examples use the same ordinary command, layout and buffer protocol.
local function sample(which)
  if which == 'notes' then
    return "(unless (featurep 'nvim-field-notes) (load "
      .. str(examples .. 'field-notes/field-notes.scm')
      .. ')) '
      .. '(nvim-field-notes-photo! '
      .. str(examples .. 'phuket/Dashboard/images/longtails.jpg')
      .. ')'
  end
  return "(unless (featurep 'operations-preview) (load "
    .. str(examples .. 'operations-preview/operations-preview.scm')
    .. '))'
end

local verbs = {
  new = true,
  heartbeat = true,
  read = true,
  open = true,
  close = true,
  write = true,
  move = true,
  command = true,
  click = true,
  key = true,
  answer = true,
}

local function value(v)
  if type(v) == 'number' then
    return num(v)
  end
  if type(v) == 'string' then
    return str(v)
  end
  assert(v == false or v == nil, 'Unexpected app argument')
  return '#f'
end

-- Capture a command's original target across picker callbacks, motion
-- coalescing and in-flight reads. Never reissue it with a fresher identity.
function M.same(a, b, motion)
  for _, key in ipairs({ 'id', 'uid', 'name', 'mode', 'version', 'revision', 'index' }) do
    if a[key] ~= b[key] then
      return false
    end
  end
  return motion or a.point == b.point
end

local function target(row)
  if not row then
    return "'()"
  end
  local parts = { '(list' }
  for _, k in ipairs({ 'id', 'uid', 'name', 'version', 'mode', 'path', 'point', 'index', 'revision' }) do
    parts[#parts + 1] = "'" .. k .. ' ' .. value(row[k])
  end
  return table.concat(parts, ' ') .. ')'
end

-- Produce one contiguous edit, cutting only at UTF-8 character boundaries.
-- This preserves marks outside the changed range and makes one daemon undo.
local function continuation(b)
  return b and b >= 128 and b < 192
end
function M.delta(old, new)
  local a, b, left, right = 0, 0, #old, #new
  while a < math.min(left, right) and old:byte(a + 1) == new:byte(a + 1) do
    a = a + 1
  end
  while a > 0 and continuation(old:byte(a + 1)) do
    a = a - 1
  end
  while b < math.min(left, right) - a and old:byte(left - b) == new:byte(right - b) do
    b = b + 1
  end
  while b > 0 and continuation(old:byte(left - b + 1)) do
    b = b - 1
  end
  return { start = a, bytes = left - a - b, text = new:sub(a + 1, right - b) }
end

local function arguments(kind, a)
  if kind == 'close' and a.delay then
    return "(list 'delay " .. num(a.delay) .. ')'
  end
  if kind == 'open' or kind == 'command' then
    local layout = ({ halves = 'halves', columns = 'columns', keep = 'keep' })[a.layout] or 'keep'
    return "(list 'command " .. str(a.command) .. " 'layout '" .. layout .. ')'
  end
  if kind == 'click' then
    return "(list 'click " .. str(a.click) .. ')'
  end
  if kind == 'key' then
    return "(list 'key " .. str(a.key) .. ')'
  end
  if kind == 'answer' then
    local choice = assert(({ pick = 'pick', submit = 'submit', cancel = 'cancel' })[a.choice])
    return "(list 'choice '"
      .. choice
      .. " 'text "
      .. str(a.text or '')
      .. " 'prompt "
      .. value(a.prompt)
      .. " 'input "
      .. value(a.input)
      .. " 'stamp "
      .. num(a.stamp)
      .. ')'
  end
  if kind == 'write' then
    return "(list 'start " .. num(a.start) .. " 'bytes " .. num(a.bytes) .. " 'text " .. str(a.text) .. ')'
  end
  return "'()"
end

function M.request(s, kind, row, args, cb)
  assert(verbs[kind])
  if s.socket ~= rpc.socket() then
    cb('Compos socket changed. Reopen the app.')
    return
  end
  local expression = '(nvim-app-call-v1 '
    .. value(s.id)
    .. ' '
    .. str(s.owner)
    .. " '"
    .. kind
    .. ' '
    .. target(row)
    .. ' '
    .. arguments(kind, args or {})
    .. ')'
  if kind == 'new' then
    expression = "(begin (unless (boundp 'nvim-app-call-v1) (load "
      .. str(bridge)
      .. ')) '
      .. expression
      .. ')'
  elseif (kind == 'open' or kind == 'command') and args.demo then
    expression = '(begin ' .. sample(args.demo) .. ' ' .. expression .. ')'
  end
  return rpc.request(expression, function(err, reply)
    if not err and kind ~= 'close' and kind ~= 'heartbeat' then
      if kind == 'new' then
        if type(reply) ~= 'string' or not reply:match('^f%-') then
          err = 'Invalid private Compos frame'
        end
      elseif kind == 'write' then
        if type(reply) ~= 'table' or type(reply.version) ~= 'number' or type(reply.text) ~= 'string' then
          err = 'No write receipt from Compos. Check before retrying'
        end
      elseif
        type(reply) ~= 'table'
        or reply.frame ~= s.id
        or type(reply.windows) ~= 'table'
        or #reply.windows == 0
      then
        err = 'Unexpected Compos window snapshot'
      end
    end
    cb(err, reply)
  end, { timeout_ms = s.timeout })
end

return M
