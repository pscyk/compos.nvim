-- Capture from the live buffer, including unsaved edits. Never search for a
-- quote after it moves: identical text elsewhere may belong to someone else.
local api, fn = vim.api, vim.fn
local ns = api.nvim_create_namespace('compos.inline.region')
local M = { max_bytes = 16 * 1024 }
local too_large = 'Inline selection exceeds 16 KiB.'

local function editable(buf)
  if not api.nvim_buf_is_valid(buf) or not api.nvim_buf_is_loaded(buf) then
    return nil, 'The source buffer is no longer loaded.'
  end
  local path, opts = api.nvim_buf_get_name(buf), vim.bo[buf]
  if opts.buftype ~= '' or path:match('^%a[%w+.-]*://') or path:find('%c') then
    return nil, 'Open an ordinary file buffer to ask inline.'
  end
  if opts.readonly or not opts.modifiable or opts.binary then
    return nil, 'Choose an editable text buffer.'
  end
  return path
end

local function valid_line(line, count)
  return type(line) == 'number' and line >= 1 and line <= count and line % 1 == 0
end

-- Vim marks use one-based inclusive byte positions. getregionpos resolves
-- reversed selections, exclusive selection and multibyte character endings.
local function endpoints(buf, spec)
  if not spec.motion and not spec.visual then
    local first = spec.line1 or (buf == api.nvim_get_current_buf() and api.nvim_win_get_cursor(0)[1])
    return { line1 = first, line2 = spec.line2 or first, linewise = true }
  end
  if buf ~= api.nvim_get_current_buf() then
    return nil, 'Select text in the current buffer.'
  end
  local mode = spec.visual or ({ line = 'V', char = 'v', block = '\022' })[spec.motion]
  if mode == '\022' then
    return nil, 'Use a character or line selection. Block selections are unsupported.'
  end
  if mode ~= 'v' and mode ~= 'V' then
    return nil, 'Invalid inline selection mode.'
  end
  local first, last
  if spec.motion then
    first, last = fn.getpos("'["), fn.getpos("']")
  elseif fn.mode() == mode then
    first, last = fn.getpos('v'), fn.getpos('.')
  else
    first, last = fn.getpos("'<"), fn.getpos("'>")
  end
  if first[2] == 0 or last[2] == 0 then
    return nil, 'Select text before asking inline.'
  end
  if mode == 'V' then
    return { line1 = math.min(first[2], last[2]), line2 = math.max(first[2], last[2]), linewise = true }
  end
  if math.abs(first[2] - last[2]) > M.max_bytes then
    return nil, too_large
  end
  local ok, positions = pcall(fn.getregionpos, first, last, {
    type = mode,
    exclusive = spec.visual ~= nil and vim.o.selection == 'exclusive',
    eol = true,
  })
  if not ok or #positions == 0 then
    return nil, 'Invalid inline selection.'
  end
  local start, finish = positions[1][1], positions[#positions][2]
  if start[4] ~= 0 or finish[4] ~= 0 then
    return nil, 'Select text without virtual columns.'
  end
  return { line1 = start[2], line2 = finish[2], col = start[3] - 1, end_col = finish[3], linewise = false }
end

local function size(buf, row, col, last, stop)
  return api.nvim_buf_get_offset(buf, last) + stop - api.nvim_buf_get_offset(buf, row) - col
end

local function read(buf, row, col, last, stop)
  return table.concat(api.nvim_buf_get_text(buf, row, col, last, stop, {}), '\n')
end

local function capture(buf, r, err)
  if not r then
    return nil, err
  end
  local path, problem = editable(buf)
  if not path then
    return nil, problem
  end
  local count = api.nvim_buf_line_count(buf)
  if not valid_line(r.line1, count) or not valid_line(r.line2, count) or r.line2 < r.line1 then
    return nil, 'Invalid inline line range.'
  end
  local row, last = r.line1 - 1, r.line2 - 1
  if r.linewise then
    if size(buf, row, 0, last + 1, 0) > M.max_bytes + 1 then
      return nil, too_large
    end
    r.col, r.end_col = 0, #api.nvim_buf_get_lines(buf, last, last + 1, true)[1]
  end
  if size(buf, row, r.col, last, r.end_col) > M.max_bytes then
    return nil, too_large
  end
  local ok, text = pcall(read, buf, row, r.col, last, r.end_col)
  if not ok or text:find('%z') then
    return nil, 'Invalid inline text range.'
  end
  -- An empty line is an insertion point, even in characterwise Visual
  -- mode. Treat it as a line so subsequent typing makes the proposal stale.
  if text == '' and r.col == 0 then
    r.linewise = true
  end
  r.buf, r.path, r.text = buf, path, text
  r.id = api.nvim_buf_set_extmark(buf, ns, row, r.col, {
    end_row = last,
    end_col = r.end_col,
    -- An empty line's two endpoints must move together when lines are
    -- inserted immediately above it.
    right_gravity = true,
    end_right_gravity = text == '',
    invalidate = true,
  })
  return r
end

-- Command ranges are one-based, inclusive. Visual and operator selections
-- use {visual = mode()} and {motion = operator_type} respectively.
function M.capture(buf, spec)
  if not buf or buf == 0 then
    buf = api.nvim_get_current_buf()
  end
  return capture(buf, endpoints(buf, spec or {}))
end

local function tracked(r)
  if not r.id or not api.nvim_buf_is_loaded(r.buf) or api.nvim_buf_get_name(r.buf) ~= r.path then
    return
  end
  local result = api.nvim_buf_get_extmark_by_id(r.buf, ns, r.id, { details = true })
  if result[3] then
    return result
  end
end

-- Display may stay anchored for reading or copying a stale response.
function M.anchor(r)
  local mark = tracked(r)
  if mark then
    return math.min(mark[3].end_row, api.nvim_buf_line_count(r.buf) - 1)
  end
end

local changed = 'Inline source changed. Copy the reply or ask again.'

local function bounds(r)
  local mark = tracked(r)
  if not mark then
    return nil, 'The inline source was closed, renamed or lost.'
  end
  local row, col, details = unpack(mark)
  local last, stop = details.end_row, details.end_col
  if
    details.invalid
    or last < row
    or last >= api.nvim_buf_line_count(r.buf)
    or (last == row and stop < col)
  then
    return nil, changed
  end
  return { row = row, col = col, end_row = last, end_col = stop }
end

-- Only an explicit follow-up can quote a changed selection. Keep the old
-- snapshot valid for comparison until the caller accepts the new one.
function M.recapture(r)
  local pos, err = bounds(r)
  if not pos then
    return nil, err
  end
  return capture(r.buf, {
    line1 = pos.row + 1,
    line2 = pos.end_row + 1,
    linewise = r.linewise,
    col = pos.col,
    end_col = pos.end_col,
  })
end

function M.locate(r)
  local pos, err = bounds(r)
  if not pos then
    return nil, err
  end
  local row, col, last, stop = pos.row, pos.col, pos.end_row, pos.end_col
  if
    size(r.buf, row, col, last, stop) ~= #r.text
    or (r.linewise and (col ~= 0 or stop ~= #api.nvim_buf_get_lines(r.buf, last, last + 1, true)[1]))
    or read(r.buf, row, col, last, stop) ~= r.text
  then
    return nil, changed
  end
  return pos
end

function M.clear(r)
  if r and r.id then
    if api.nvim_buf_is_loaded(r.buf) then
      api.nvim_buf_del_extmark(r.buf, ns, r.id)
    end
    r.id = nil
  end
end

-- Apply is the only operation that edits text. One native buffer change
-- preserves registers and leaves the user in charge of saving the file.
function M.apply(r, reply, mode)
  mode = mode or 'below'
  if mode ~= 'below' and mode ~= 'replace' then
    return nil, 'Choose below or replace for an inline reply.'
  end
  if type(reply) ~= 'string' or not reply:find('%S') or reply:find('%z') then
    return nil, 'No usable inline reply.'
  end
  local path, problem = editable(r.buf)
  if not path then
    return nil, problem
  end
  local pos, err = M.locate(r)
  if not pos then
    return nil, err
  end
  reply = reply:gsub('\r\n', '\n')
  if r.linewise or mode == 'below' then
    reply = reply:gsub('\n$', '')
  end
  local lines = vim.split(reply, '\n', { plain = true })
  local ok, applied = pcall(api.nvim_buf_call, r.buf, function()
    if vim.o.undolevels < 0 then
      return false
    end
    -- Break the undo block without changing local or global undo settings.
    vim.cmd('noautocmd let &l:undolevels = &l:undolevels')
    if mode == 'below' and (r.text ~= '' or pos.col ~= 0) then
      api.nvim_buf_set_lines(r.buf, pos.end_row + 1, pos.end_row + 1, true, lines)
    else
      api.nvim_buf_set_text(r.buf, pos.row, pos.col, pos.end_row, pos.end_col, lines)
    end
    return true
  end)
  if not ok then
    return nil, 'Neovim could not apply the reply. ' .. tostring(applied)
  end
  if not applied then
    return nil, 'Enable undo before applying an inline reply.'
  end
  M.clear(r)
  return true
end

return M
