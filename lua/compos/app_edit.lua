-- An editable Scheme buffer has no filesystem destination. Neovim owns its
-- local edits and undo tree. Only a full, acknowledged :write advances it.
local api = vim.api
local group = api.nvim_create_augroup('ComposAppEdit', { clear = false })
local writers = {}
local M = {}

function M.content(buf)
  local lines = api.nvim_buf_get_lines(buf, 0, -1, true)
  return table.concat(lines, '\n') .. (vim.bo[buf].endofline and '\n' or '')
end

-- A matching snapshot after :write must leave the user's undo history intact.
-- A different remote snapshot is a new baseline, never a local undo step.
function M.replace(buf, text, first)
  buf = buf == 0 and api.nvim_get_current_buf() or buf
  if not api.nvim_buf_is_loaded(buf) or type(text) ~= 'string' or text:find('%z') then
    return false, 'Expected a loaded text buffer'
  end
  local bo, writer = vim.bo[buf], writers[buf]
  if bo.modified or (writer and writer.saving) then
    return false, 'Local edits pending'
  end
  -- Changing endofline alone does not set 'modified' in Neovim.
  if writer and writer.eol ~= nil and bo.endofline ~= writer.eol then
    bo.modified = true
    return false, 'Local newline change pending'
  end
  if not first and M.content(buf) == text then
    return true
  end
  local eol = text:sub(-1) == '\n'
  local lines = vim.split(eol and text:sub(1, -2) or text, '\n', { plain = true })
  local levels, editable, readonly = bo.undolevels, bo.modifiable, bo.readonly
  bo.modifiable, bo.readonly, bo.undolevels = true, false, -1
  local ok, err = pcall(api.nvim_buf_set_lines, buf, 0, -1, true, lines)
  bo.undolevels, bo.readonly, bo.modifiable = levels, readonly, editable
  if not ok then
    return false, tostring(err)
  end
  bo.endofline = eol
  bo.modified = false
  if writer then
    writer.eol = eol
  end
  return true
end

local function commit(buf, writer, target)
  local bo = vim.bo[buf]
  if target ~= writer.name or api.nvim_buf_get_name(buf) ~= writer.name or vim.v.cmdarg ~= '' then
    return 'Write the whole app buffer with :write, without a path or conversion'
  end
  if bo.buftype ~= 'acwrite' or bo.readonly or not bo.modifiable then
    return 'This buffer is no longer editable'
  end
  local tick, text = api.nvim_buf_get_changedtick(buf), M.content(buf)
  if text:find('%z') then
    return 'Binary data cannot be sent to a Compos text buffer'
  end
  local done, failure = false, nil
  local cancel = writer.send(text, function(err)
    if not done then
      done, failure = true, err
    end
  end)
  -- Keep :wq inside BufWriteCmd until the daemon confirms the guarded edit.
  if not done and not vim.wait(writer.timeout, function()
    return done
  end, 5) then
    done = true
    if type(cancel) == 'function' then
      pcall(cancel)
    end
    return 'Write interrupted or timed out. Check the remote buffer before retrying'
  end
  if failure then
    return tostring(failure)
  end
  if
    writers[buf] ~= writer
    or not api.nvim_buf_is_loaded(buf)
    or api.nvim_buf_get_name(buf) ~= writer.name
  then
    return 'The original buffer closed during the write'
  end
  if api.nvim_buf_get_changedtick(buf) ~= tick or M.content(buf) ~= text then
    bo.modified = true
    return 'The sent version was saved. Newer local edits are still pending'
  end
  writer.eol, bo.modified = bo.endofline, false
end

-- A Vimscript throw aborts :wq even under :silent! in cases where a Lua
-- autocmd error would be suppressed. Keep all server strings out of Ex code.
function M.write(buf, target)
  local writer = writers[buf]
  if not writer or writer.saving then
    return false
  end
  writer.saving = true
  local ok, err = pcall(commit, buf, writer, target)
  writer.saving = false
  if api.nvim_buf_is_valid(buf) then
    vim.b[buf].compos_write_error = err and ('Compos: ' .. tostring(err)) or nil
  end
  return ok and not err
end

function M.attach(buf, on_write, timeout_ms)
  buf = buf == 0 and api.nvim_get_current_buf() or buf
  local bo, name = vim.bo[buf], api.nvim_buf_get_name(buf)
  assert(name:match('^compos://'), 'Name the Compos buffer before attaching')
  assert(type(on_write) == 'function', 'Expected an app write handler')
  assert(not writers[buf] or not writers[buf].saving, 'Compos write in progress')
  bo.buftype, bo.bufhidden = 'acwrite', 'hide'
  bo.swapfile, bo.undofile, bo.modeline, bo.fixendofline = false, false, false, false
  bo.modifiable, bo.readonly = true, false
  if bo.undolevels == -1 then
    bo.undolevels = vim.go.undolevels
  end
  api.nvim_clear_autocmds({ group = group, buffer = buf })
  writers[buf] = { name = name, send = on_write, timeout = timeout_ms or 15000 }
  api.nvim_create_autocmd('BufWriteCmd', {
    buffer = buf,
    group = group,
    command = ("if !v:lua.require'compos.app_edit'.write(%d, expand('<afile>:p')) | throw getbufvar(%d, 'compos_write_error', 'Compos write unavailable') | endif"):format(
      buf,
      buf
    ),
  })
  api.nvim_create_autocmd({ 'BufFilePre', 'FileWriteCmd', 'FileAppendCmd' }, {
    buffer = buf,
    group = group,
    command = "throw 'Compos: Use :write for the entire app buffer without a path'",
  })
  api.nvim_create_autocmd('BufWipeout', {
    buffer = buf,
    group = group,
    callback = function()
      writers[buf] = nil
    end,
  })
end

-- User-requested recovery after a daemon restart or an abandoned edit.
-- Keep the same buffer, text and undo history, but remove its RPC writer.
function M.detach(buf)
  local writer = writers[buf]
  if not writer then
    return
  end
  assert(not writer.saving, 'Compos write in progress')
  api.nvim_clear_autocmds({ group = group, buffer = buf })
  writers[buf] = nil
  vim.b[buf].compos_app = nil
  vim.b[buf].compos_write_error = nil
  api.nvim_buf_set_name(buf, '')
  vim.bo[buf].buftype = ''
  vim.bo[buf].modified = true
  for _, lhs in ipairs({ 'g.', '<F5>' }) do
    local mapping = api.nvim_buf_call(buf, function()
      return vim.fn.maparg(lhs, 'n', false, true)
    end)
    if mapping and (mapping.desc == 'Compos app actions' or mapping.desc == 'Compos refresh app') then
      pcall(vim.keymap.del, 'n', lhs, { buffer = buf })
    end
  end
end

return M
