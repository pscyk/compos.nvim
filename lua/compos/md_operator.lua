-- g!{motion} captures a Vim range just like g@. Preserve normal text
-- objects (viw, vip) and put the previous operator back even after Escape.
local api = vim.api
local context = require('compos.md_context')
local M = {}
local function selection(doc, start, finish, kind)
  local first, last = math.min(start[2], finish[2]), math.max(start[2], finish[2])
  local excerpt = context.capture(doc, first, last, true)
  if not excerpt or kind == 'line' or kind == 'V' then
    return excerpt
  end
  -- Character and rectangular selections mean exactly the visible text.
  -- Never expand a selected word into the source of its whole paragraph.
  local mode = (kind == 'block' or kind == '\022') and '\022' or 'v'
  local chunks = vim.fn.getregion(
    start,
    finish,
    { type = mode, exclusive = kind == 'v' and vim.o.selection == 'exclusive' }
  )
  local value = vim.trim(table.concat(chunks, '\n'))
  if value == '' then
    return
  end
  excerpt.id = vim.fn.sha256(excerpt.id .. '\n' .. value)
  excerpt.raw = chunks[1]
  excerpt.text = context.bound(value)
  return excerpt
end

local function submit(s, doc, command, quote)
  if not quote then
    return
  end
  local item = doc.rows[doc.first[quote.source]]
  vim.schedule(function()
    if s:active() and context.active(s, doc.pane) == doc and api.nvim_get_current_win() == doc.win then
      require('compos.md_actions').run(s, doc, command, item, 0, quote)
    end
  end)
end

function M.visual(s, pane, command)
  local doc = context.active(s, pane)
  if not doc then
    return
  end
  local quote = selection(doc, vim.fn.getpos('v'), vim.fn.getpos('.'), vim.fn.mode())
  vim.cmd.normal({ args = { vim.keycode('<Esc>') }, bang = true })
  submit(s, doc, command, quote)
end

function M.begin(s, pane)
  local doc = context.active(s, pane)
  if not doc then
    return ''
  end
  return require('compos.operator').begin(function(kind)
    if context.active(s, pane) == doc then
      submit(s, doc, 'ask', selection(doc, vim.fn.getpos("'["), vim.fn.getpos("']"), kind))
    end
  end)
end

return M
