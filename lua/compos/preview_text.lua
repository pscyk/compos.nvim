-- The Markdown parser needs the original lines. Keep its highlights and
-- window options on a separate scratch buffer, away from tasks and chats.
local api = vim.api
local M = {}

function M.markdown(file)
  if not file or file.dir or not file.text or not file.text:find('%S') then
    return false
  end
  local suffix = (file.name or file.path or ''):match('%.(%w+)$')
  return suffix ~= nil and vim.filetype.match({ filename = 'preview.' .. suffix:lower() }) == 'markdown'
end

function M.language(s)
  if s.document and s.document.kind == 'html' and s.document.source and s.document.html then
    return 'html'
  end
  if not M.markdown(s.file) then
    return
  end
  local ok, md = pcall(require, 'render-markdown')
  if ok and type(md.render) == 'function' and vim.treesitter.language.add('markdown') then
    return 'markdown'
  end
end

local function decorate(buf, win, force)
  require('render-markdown').render({
    buf = buf,
    win = win,
    force = force,
    config = {
      render_modes = true,
      anti_conceal = { enabled = false },
      win_options = { concealcursor = { rendered = 'nvic' } },
    },
  })
end

function M.attach(buf, lang)
  -- Avoid edit-time FileType integrations, including remote image downloads.
  api.nvim_buf_call(buf, function()
    vim.cmd('noautocmd setlocal filetype=' .. lang .. '.compos')
  end)
  vim.bo[buf].undolevels = -1
  if not pcall(vim.treesitter.start, buf, lang) then
    vim.bo[buf].syntax = lang
  end
  if lang ~= 'markdown' then
    return
  end
  -- render-markdown parses the viewport. Its one-shot API doesn't attach
  -- scroll handlers to scratch buffers.
  api.nvim_create_autocmd('WinScrolled', {
    buffer = buf,
    callback = function(ev)
      local win = tonumber(ev.match)
      if win and api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
        decorate(buf, win, false)
      end
    end,
  })
end

function M.render(s, lang)
  local buf, win = s.buffers.detail, s.wins.detail
  local text = lang == 'html' and s.document.html or s.file.text
  local w, h = api.nvim_win_get_width(win), api.nvim_win_get_height(win)
  local prev = s.preview_text or {}
  local changed = prev.buf ~= buf or prev.text ~= text or prev.tick ~= api.nvim_buf_get_changedtick(buf)
  if changed then
    local lines = vim.split(text, '\n', { plain = true })
    if lines[#lines] == '' then
      table.remove(lines)
    end
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    vim.bo[buf].modified = false
  end
  if changed or prev.win ~= win or prev.width ~= w or prev.height ~= h or s.scroll_top then
    s.preview_text = {
      buf = buf,
      win = win,
      width = w,
      height = h,
      text = text,
      tick = api.nvim_buf_get_changedtick(buf),
    }
    if lang == 'markdown' then
      decorate(buf, win, true)
    end
  end
end

return M
