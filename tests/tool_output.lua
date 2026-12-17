local function decode(input)
  local text
  require('compos.tool_output').decode(input, function(v)
    text = v
  end)
  assert(
    vim.wait(3000, function()
      return text ~= nil
    end, 5),
    'Timed out'
  )
  return text
end
local function result(text)
  return vim.json.encode({
    _meta = vim.NIL,
    content = { { type = 'text', text = text } },
    structuredContent = vim.NIL,
  })
end
local function eq(actual, expected)
  assert(actual == expected, vim.inspect({ actual = actual, expected = expected }))
end

local text = [[quotes "}{", a slash \, and literal \n

研究職]]
eq(decode(text), text)
eq(
  decode(result([[(("one\ntwo" #f) ("third" "literal \\n"))]])),
  '(("one\ntwo" #f)\n("third" "literal \\n"))'
)
eq(decode(result(vim.json.encode(text))), text)
eq(decode(result([["not a JSON string" plus literal \n]])), [["not a JSON string" plus literal \n]])
eq(decode(result(vim.json.encode('{"ready":true}'))), '{\n  "ready": true\n}')
eq(decode(result(text) .. result('two')), text .. '\ntwo')
eq(decode(result('one') .. '\n' .. result('two') .. '\n'), 'one\ntwo')
eq(decode(result('one') .. result('two'):sub(1, -2)), 'one\n[incomplete tool result]')
eq(decode(result('one') .. '  ' .. result('two')), 'one\ntwo')
eq(decode('[warning] command exited'), '[warning] command exited')
assert(decode('{"content":[{"text":"a"}],"other":1}'):find('"other": 1'))
eq(decode('ordinary {broken} text\n  kept\n'), 'ordinary {broken} text\n  kept\n')
eq(decode('echo ' .. result('test')), 'echo ' .. result('test'))
eq(decode('{"content":["a","b"]}'), '{\n  "content": [\n    "a",\n    "b"\n  ]\n}')
eq(decode(result('{"x":[1,false,null]}')), '{\n  "x": [\n    1,\n    false,\n    null\n  ]\n}')
eq(decode('{"content":[],"structuredContent":{"name":"item"}}'), '{\n  "name": "item"\n}')
local multi = vim.json.encode({
  content = {
    { type = 'text', text = 'one' },
    { type = 'image', data = string.rep('ABCD', 1200) },
    { type = 'resource', resource = { text = 'two' } },
    { type = 'text', text = 'three' },
  },
})
eq(decode(multi), 'one\n[image omitted]\ntwo\nthree')
eq(decode('binary\0data'), '[binary output omitted]')
eq(decode(result(string.rep('ABCD', 1200))), '[long value omitted]')
eq(decode('{"_meta":null,"content":[{"text":"unterminated'), '[incomplete tool result]')
local clipped = decode(result(string.rep('世 ', 2047) .. 'a 界 and more'))
assert(vim.fn.strdisplaywidth(clipped) > 0 and clipped:find('a \n… %[output truncated%]$'))
assert(#decode(string.rep('x', 300000)) < 100)
print('Tool output tests passed')
