-- No Compos instance needed. Exercise the wire framing and uncertain writes.
local uv = vim.uv
local rpc = require('compos.rpc')
local path = vim.fn.tempname()
local server = assert(uv.new_pipe(false))
assert(server:bind(path))
local frames, mode, staged = 0, 'split', {}
local peers = {}
assert(server:listen(7, function()
  local peer = assert(uv.new_pipe(false))
  peers[#peers + 1] = peer
  assert(server:accept(peer))
  local parts = {}
  peer:read_start(function(err, chunk)
    assert(not err, err)
    if not chunk then
      if not peer:is_closing() then
        peer:close()
      end
      return
    end
    parts[#parts + 1] = chunk
    if not chunk:find('\n', 1, true) then
      return
    end
    frames = frames + 1
    local msg = vim.json.decode(table.concat(parts))
    if mode == 'timeout' then
      return
    end
    if mode == 'drop' then
      return peer:close()
    end
    if mode == 'bad' then
      return peer:write('abc\n')
    end
    local out = { id = msg.id, jsonrpc = '2.0' }
    if mode == 'wrong-id' then
      out.id = msg.id + 1
    end
    if msg.method == 'initialize' then
      out.result = { version = 'fixture' }
    elseif mode == 'error' then
      out.error = { message = 'fixture refused' }
    else
      local body = msg.params.code
      local b64 = body:match('%(base64%-decode "([%w+/=]+)"%)')
      local txt = vim.base64.decode(b64)
      if body:find('(read-file ', 1, true) then
        staged[#staged + 1] = txt
        assert(uv.fs_stat(txt).mode % 512 == 384)
        local file = assert(io.open(txt, 'rb'))
        txt = vim.base64.decode(file:read('*a'))
        file:close()
      end
      out.result = vim.json.encode(vim.base64.encode(vim.json.encode({ text = txt })))
    end
    local line = vim.json.encode(out) .. '\n'
    peer:write(line:sub(1, 7), function()
      if not peer:is_closing() then
        peer:write(line:sub(8))
      end
    end)
  end)
end))

rpc.setup({ socket = path, timeout_ms = 800 })
local function test(kind, text)
  mode = kind
  local replied, err, result = false
  local callback = function(e, v)
    assert(not replied, 'repeated callback')
    replied, err, result = true, e, v
  end
  if mode == 'init' then
    rpc.initialize(callback)
  else
    rpc.request(rpc.str(text or 'smoke'), callback, mode == 'timeout' and { timeout_ms = 80 } or nil)
  end
  assert(
    vim.wait(2000, function()
      return replied
    end, 3),
    'Timeout during ' .. kind
  )
  return err, result
end
local err, data = test('init')
assert(not err and data.version == 'fixture')
for _, text in ipairs({ '") (anything) ; 𐍈\n\\', string.rep('🚀α\n', 3500) }) do
  err, data = test('split', text)
  assert(not err and data.text == text)
end
assert(#staged == 1 and not uv.fs_stat(staged[1]))
assert(test('error') == 'fixture refused')
assert(test('bad'):find('Invalid Compos'))
assert(test('wrong-id'):find('Invalid Compos'))
local before = frames
assert(test('drop'):find('unknown'))
assert(test('timeout'):find('unknown'))
assert(frames == before + 2, 'request unexpectedly replayed')
server:close()
for _, peer in ipairs(peers) do
  if not peer:is_closing() then
    peer:close()
  end
end
vim.wait(20)
assert(test('offline'):find('Cannot reach'))
print('rpc ok')
