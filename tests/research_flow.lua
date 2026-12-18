local rpc = require('compos.rpc')
local t = require('compos.tasks')
local c = require('compos')
local function get(fn, ...)
  local args = { ... }
  local done, err, r
  table.insert(args, function(e, v)
    done, err, r = true, e, v
  end)
  fn(unpack(args))
  assert(vim.wait(15000, function()
    return done
  end))
  assert(not err, err)
  return r
end
assert(vim.env.COMPOS_NVIM_SOCKET and vim.env.COMPOS_NVIM_SOCKET ~= '')
local h = get(rpc.request, '(compos-home)')
local sock = assert(vim.env.COMPOS_NVIM_SOCKET)
assert(rpc.socket() == sock and (sock:match('^/private/tmp/') or sock:match('^/tmp/')))
assert(
  h and (h:match('^/private/tmp/') or h:match('^/tmp/')),
  'Only run this with a disposable Compos daemon'
)
-- Temporary fixture only. No model credentials or network requests.
local dir = assert(vim.uv.fs_mkdtemp(h .. '/research-flow.XXXXXX'))
vim.env.XDG_STATE_HOME = dir .. '/local-state'
local g = get(t.create, 'Report proof ' .. vim.fs.basename(dir), dir)
local stub = 'offline-research-fixture'
local init = [[ (begin (set! chat-compact-percent 0)
  (set-symbol-value! 'chat-summary-turn! (lambda (b) #t))
  (define-connector! "offline-research-fixture" '(backend "stub" script (((type chunk text "Source checking complete")))))
  (let ((g ]] .. rpc.str(g.id) .. [[))
    (write-file! (group-config-file g)
      (group-config--defaults-text (list 'cwd (group-cwd g) 'llm '(connector "offline-research-fixture"))))
    (group-config-load! g)
    (let ((connector (plist-get (llm-chat-bundle g) 'connector)))
      (and (equal? connector "offline-research-fixture")
           (equal? (plist-get (connector-config connector) 'backend) "stub")))))]]
assert(get(rpc.request, init))
local ctl = require('compos.controller')
local new, s = ctl.new
ctl.new = function(opts)
  s = new(opts)
  return s
end
c.setup({ refresh_ms = 1100, chat_ms = 400, question_notifications = false })
ctl.new = new
local function wait(test)
  assert(vim.wait(11500, test, 10), vim.inspect(c.status()))
end
c.research(g.name)
wait(function()
  return s.tab == 'Research' and s.online
end)
vim.ui.input = function(_, cb)
  cb('What is the first supported conclusion?')
end
local function key(k)
  vim.api.nvim_feedkeys(vim.keycode(k), 'mx', false)
end
key('D')
assert(s.composing)
local draft = table.concat(vim.api.nvim_buf_get_lines(s.buffers.composer, 0, -1, false), '\n')
local file = draft:match('(Research/[%w%-]+%.report%.json)')
assert(file and draft:find('orchestrate!'))
key('<C-s>')
wait(function()
  return s.tab == 'Agents' and s.chat and s.chat.id and not s.writing
end)
assert(s.chat.connector == stub, s.chat.connector)
wait(function()
  return s.chat and s.chat.text and s.chat.text:find('Source checking complete', 1, true)
end)
assert(s.chat.text:find('What is the first supported conclusion?', 1, true))
print('Verified research draft delivery and visible chat through native Compos stub only')
-- Emulate the report file delivered by an agent.
vim.fn.mkdir(dir .. '/Research', 'p')
vim.fn.writefile(
  { vim.json.encode({ title = 'Research test', summary = 'A verified fixture.' }) },
  dir .. '/' .. file
)
s:change_tab('Research')
assert(#s.rows == 1 and s.card.title == 'Research test')
print('Newly written report discovered on returning to Research')
c.close()
