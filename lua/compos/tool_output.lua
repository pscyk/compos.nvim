-- jq reads a stream of adjacent JSON values and pretty-prints objects.
-- Only an explicitly expanded tool result goes through this filter. Pass
-- content on stdin, never as jq source, a shell command or a file name.
local M = {}
local filter = [=[
  # Scheme list results can contain JSON-quoted strings. Decode each
  # quoted value separately and retain literal escapes inside it.
  def scheme:
    if type == "string" and startswith("(") and endswith(")") then
      gsub("(?<q>\"(?:[^\"\\\\]|\\\\.)*\")|(?<sep>\\) +\\()";
        if .sep then ")\n(" else .q as $v | (try ("\"" + ($v | fromjson) + "\"") catch $v) end)
    else . end;
  def unpack_text:
    if type == "string" and test("^\\s*[\\\"{\\[]") then (try fromjson catch null) as $v
      | if $v == null then . else $v end
    else . end;
  if type == "object" and (.content | type) == "array"
     and (keys - ["_meta","content","structuredContent","isError"] | length) == 0
     and all(.content[]; type == "object") then
    if (.content | length) == 0 then .structuredContent // "[empty result]"
    else .content[] | (.text // .resource.text // ("[" + (.type // "attachment") + " omitted]"))
         | unpack_text | unpack_text | scheme
    end
  else . end
]=]

local function bounded(text)
  if text:find('%z') then
    return '[binary output omitted]'
  end
  text = text:gsub('[%w_+/%-]+=*', function(token)
    if #token > 512 then
      return '[long value omitted]'
    end
  end)
  if #text > 8192 then
    local cut = vim.str_utf_start(text, 8193)
    text = text:sub(1, 8192 + cut) .. '\n… [output truncated]'
  end
  return text
end

function M.decode(raw, done)
  if type(raw) ~= 'string' or raw == '' then
    return done('No output')
  end
  if #raw > 262144 then
    return done('[large tool output omitted]')
  end
  if not raw:match('^%s*[{%[]') then
    return done(bounded(raw))
  end
  if vim.fn.executable('jq') == 0 then
    return done('[install jq to inspect JSON tool results]')
  end
  local ok = pcall(
    vim.system,
    { 'jq', '-Mr', filter },
    { stdin = raw, timeout = 2000 },
    vim.schedule_wrap(function(result)
      local text = (result.stdout or ''):gsub('\n$', '')
      if result.code ~= 0 then
        -- Keep complete values ahead of a clipped final object. Ordinary
        -- status text such as "[warning] ..." isn't an MCP response.
        if text == '' and not raw:match('^%s*{%s*"') then
          text = raw
        else
          text = (text ~= '' and text .. '\n' or '') .. '[incomplete tool result]'
        end
      end
      done(bounded(text))
    end)
  )
  if not ok then
    done('[could not start jq]')
  end
end

return M
