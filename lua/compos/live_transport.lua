-- Newline-delimited JSON to one child. Keep a single bounded frame in flight.
local M = {}
local max_reply = 24 * 1024 * 1024

function M.open(argv, receive, ended)
  local child, closed, chunks, bytes = nil, false, {}, 0
  local function write(msg)
    if closed or not child then
      return false
    end
    local str = vim.json.encode(msg)
    if #str > 1024 * 1024 then
      return false
    end
    return pcall(child.write, child, str .. '\n')
  end
  local function close()
    if closed then
      return
    end
    write({ type = 'quit' })
    closed = true
    if child then
      pcall(child.write, child, nil)
      vim.defer_fn(function()
        if not child:is_closing() then
          pcall(child.kill, child, 15)
        end
      end, 2400)
    end
  end
  local function fail(why)
    if closed then
      return
    end
    close()
    ended(why)
  end
  local function decode(line)
    if closed then
      return
    end
    local ok, m = pcall(vim.json.decode, line)
    if not ok or type(m) ~= 'table' then
      return fail('Invalid Compos browser reply')
    end
    if m.type == 'error' then
      return fail(m.message)
    end
    local handled, err = pcall(receive, m)
    if not handled then
      return fail('Compos display error: ' .. tostring(err))
    end
    if m.type == 'frame' then
      write({ type = 'ack', seq = m.seq })
    end
  end
  local function read(err, data)
    if closed then
      return
    end
    if err then
      return vim.schedule(function()
        fail('Compos browser pipe closed')
      end)
    end
    if not data then
      return
    end
    local pos = 1
    while pos <= #data do
      local last = data:find('\n', pos, true)
      local piece = data:sub(pos, last and last - 1 or -1)
      bytes = bytes + #piece
      if bytes > max_reply then
        return vim.schedule(function()
          fail('Compos frame exceeded 24 MiB')
        end)
      end
      chunks[#chunks + 1] = piece
      if not last then
        break
      end
      local line = table.concat(chunks)
      chunks, bytes, pos = {}, 0, last + 1
      vim.schedule(function()
        decode(line)
      end)
    end
  end
  local ok, job = pcall(
    vim.system,
    argv,
    { stdin = true, stdout = read, stderr = false },
    vim.schedule_wrap(function(result)
      fail('Compos browser exited (' .. result.code .. '). See :checkhealth compos')
    end)
  )
  if not ok then
    return nil, 'Could not start the Compos browser helper'
  end
  child = job
  return { send = write, close = close, pid = child.pid }
end

return M
