-- Verify the dashboard with controlled completions. The real converters have
-- separate integration tests so these checks work on any Neovim host.
local api, uv = vim.api, vim.uv
vim.o.columns, vim.o.lines = 174, 44
local root = assert(uv.fs_realpath(assert(uv.fs_mkdtemp(vim.fn.tempname() .. ' docs.XXXXXX'))))
local group = { id = 'grp:1', name = 'Reading', dir = root }
local html = '<html><p>Read me</p><script>throw 1</script></html>'
local function write(file, body)
  assert(vim.fn.writefile({ body }, root .. '/' .. file) == 0)
end
write('a.html', html)
write('b.PDF', '%PDF-')
write('c.txt', 'Plain document')
local tasks = require('compos.tasks')
tasks.list = function(cb)
  cb(nil, { group })
end
tasks.list_tasks = function(_, cb)
  cb(nil, {})
end
require('compos.chats').list = function(_, cb)
  cb(nil, {})
end
local state = require('compos.state')
state.load = function()
  return { groups = {} }
end
state.save = function()
  return true
end

local requests, jobs, placement, opened = {}, {}, nil, nil
local system, executable = vim.system, vim.fn.executable
vim.fn.executable = function(path)
  if path:match('/support/html%-preview$') then
    return 1
  end
  return executable(path)
end
vim.system = function(args, opts, done)
  if not args[1]:match('/support/html%-preview$') then
    return system(args, opts, done)
  end
  assert(#args == 4 and opts.stdin == html .. '\n' and opts.timeout)
  local job = { page = tonumber(args[4]), width = tonumber(args[2]), done = done }
  jobs[#jobs + 1] = job
  return {
    kill = function()
      job.killed = true
    end,
  }
end
local function wait(f)
  assert(vim.wait(2200, f, 10), 'timed out waiting for page')
end
local media = require('compos.media')
media.available = function()
  return true, 'kitty'
end
media.show = function(w, b, path, top, h, png)
  assert(api.nvim_win_get_buf(w) == b and top == 1 and h > 3)
  placement = { path = path, png = png }
end
media.clear = function()
  placement = nil
end
require('compos.pdf').read = function(path, page, done)
  assert(path == root .. '/b.PDF')
  local request = { page = page, done = done }
  requests[#requests + 1] = request
  return function()
    request.killed = true
  end
end
vim.ui.open = function(path)
  opened = path
end
local s = require('compos.controller').new({ refresh_ms = 60000, chat_ms = 60000 })
s:open(group.id, 'Files')
local function press(keys)
  api.nvim_feedkeys(vim.keycode(keys), 'mx', false)
end
local function contents()
  return table.concat(api.nvim_buf_get_lines(s.buffers.detail, 0, -1, false), '\n')
end
local w = s.wins.detail
local image = '\137PNG\r\n\26\n'
local function finish(job)
  job.done({ code = 0, stdout = image .. job.page, stderr = '3\n' })
end
wait(function()
  return jobs[1]
end)
assert(jobs[1].page == 1 and not opened)
finish(jobs[1])
wait(function()
  return placement and placement.png == image .. '1'
end)
assert(not contents():find('script') and s.document.pages == 3)
assert(vim.wo[w].winbar:find('HTML 1 / 3', 1, true))
press(']p')
wait(function()
  return jobs[2]
end)
assert(jobs[2].page == 2)
finish(jobs[2])
wait(function()
  return placement and placement.png == image .. '2'
end)
s:refresh(true)
assert(s.document.page == 2 and not s.document.request)
press('P')
assert(not placement and vim.bo[s.buffers.detail].filetype == 'html.compos')
assert(contents() == html and not vim.bo[s.buffers.detail].modifiable)
press('P')
assert(placement.png == image .. '2' and #jobs == 2)
press('gx')
assert(opened == root .. '/a.html')
api.nvim_win_set_width(w, math.max(35, api.nvim_win_get_width(w) - 10))
s:render()
wait(function()
  return jobs[3]
end)
assert(jobs[3].width ~= jobs[2].width)
press('j')
assert(jobs[3].killed and s.document.kind == 'pdf')
finish(jobs[3])
wait(function()
  return requests[1]
end)
assert(not placement)
local function pdf(request)
  local page = request.page
  request.done(nil, { page = page, pages = 4, text = 'Page text ' .. page, png = image .. 'pdf' .. page })
end
pdf(requests[1])
assert(placement.png == image .. 'pdf1')
press('<CR>')
assert(api.nvim_get_current_win() == w)
press('2]p')
wait(function()
  return requests[2]
end)
assert(requests[2].page == 3)
pdf(requests[2])
press('P')
assert(contents():find('Page text 3') and not placement)
press('[p')
wait(function()
  return requests[3]
end)
pdf(requests[3])
assert(contents():find('Page text 2') and not placement)
press('q')
assert(api.nvim_get_current_win() == s.wins.board)
press(']p')
wait(function()
  return requests[4]
end)
press('j')
assert(requests[4].killed and not s.document)
pdf(requests[4])
assert(not placement and contents():find('Plain document'))
assert(vim.wo[w].winbar == '' and not vim.wo[w].wrap and vim.fn.maparg(']p', 'n') == '')
press('kk')
wait(function()
  return jobs[4]
end)
write('a.html', 'different content')
finish(jobs[4])
wait(function()
  return contents():find('File changed')
end)
assert(not placement)
s:detach()
require('compos.layout').cleanup(s)
assert(vim.fn.delete(root, 'rf') == 0)
print('Document paging, preview isolation and cancellation passed')
