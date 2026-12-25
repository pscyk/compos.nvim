-- Real Compos and native workspace chats. The only connector in these
-- temporary groups is a scripted offline stub.
local rpc = require('compos.rpc')
local chats = require('compos.chats')
local tasks = require('compos.tasks')
local scrollback = require('compos.scrollback')
local str = rpc.str

local function call(fn, ...)
  local args, n = { ... }, select('#', ...)
  local done, err, result, next_page
  args[n + 1] = function(e, value, cursor)
    assert(not done)
    done, err, result, next_page = true, e, value, cursor
  end
  fn(unpack(args, 1, n + 1))
  assert(
    vim.wait(10000, function()
      return done
    end, 5),
    'Timed out'
  )
  return err, result, next_page
end

local function ok(...)
  local err, result, cursor = call(...)
  assert(not err, err)
  return result, cursor
end

local function reject(fragment, ...)
  local err, result = call(...)
  assert(not result and err and err:find(fragment, 1, true), vim.inspect({ err, result }))
end

local function eval(code)
  return ok(rpc.request, code)
end

assert(vim.env.COMPOS_NVIM_SOCKET and rpc.socket() == vim.env.COMPOS_NVIM_SOCKET)
local home = assert(vim.uv.fs_realpath(eval('(compos-home)')))
assert(
  home:match('^/private/tmp/compos%-nvim%-test%.') or home:match('^/tmp/compos%-nvim%-test%.'),
  'Disposable daemon only'
)
local frame = '(list (current-buffer) (active-window) (window-list))'
local before = eval(frame)
local root = assert(vim.uv.fs_mkdtemp(home .. '/archives.XXXXXXXX'))
local g = ok(tasks.create, 'Archives ' .. vim.fs.basename(root), root)
local stub = 'archives-' .. vim.fs.basename(root)
local gid = g.id
local function query(expr)
  return eval('(let ((g ' .. str(gid) .. ') (stub ' .. str(stub) .. ')) ' .. expr .. ')')
end

assert(query([[
  (set! chat-compact-percent 0)
  (set-symbol-value! 'chat-summary-turn! (lambda (b) #t))
  (define-connector! stub '(backend "stub" script (((type chunk text "Continued")))))
  (write-file! (group-config-file g)
    (group-config--defaults-text (list 'cwd (group-cwd g) 'llm (list 'connector stub))))
  (group-config-load! g)
  (equal? (plist-get (llm-chat-bundle g) 'connector) stub)]]))
local payload = 'First ✓ ' .. ('🐦あ'):rep(52000) .. ' final'
local leaf = '001-' .. stub .. '.chat'
local archive = 'archive:' .. leaf
local original = 'chat:1750000000:' .. gid:match(':(%d+)$')
local slug = original:gsub(':', '-')
local body = '\n### You\nQuestion\n### Assistant\n' .. payload .. '\n### You\n'
local function write(leaf, slug, text)
  local contents = ('#+chat: (connector "%s" title "Archive" slug "%s")\n%s\n#+chat-record: []\n'):format(
    stub,
    slug,
    text or '### You\nOld question\n### Assistant\nOld answer'
  )
  query(
    '(write-file! (string-append (group-home-dir g) "/chats/" '
      .. str(leaf)
      .. ') '
      .. str(contents)
      .. ') #t'
  )
end

query([[(let loop ((n 126))
  (when (> n 0)
    (write-file! (string-append (group-home-dir g) "/chats/archive-" (number->string n) ".chat")
                 "#+chat: (title \"Older\")\n### You\nhello\n")
    (loop (- n 1))))
  (set! *chat-log-files-newest* #f) #t]])
-- Unsafe links cannot steal a page slot or become its cursor.
local dir = query('(string-append (group-home-dir g) "/chats/")')
assert(vim.uv.fs_symlink(dir .. 'missing', dir .. '000-broken.chat'))
assert(vim.uv.fs_symlink(dir .. 'archive-1.chat', dir .. '000-link.chat'))
query('(set! *chat-log-files-newest* #f) #t')
local first, cursor = ok(chats.list, gid)
assert(#first == 60 and cursor and cursor.id == first[60].id, vim.inspect(cursor))
local function page(after, cb)
  chats.list(gid, cb, after)
end

local seen = {}
local function collect(rows)
  for _, row in ipairs(rows) do
    assert(not seen[row.id], row.id)
    seen[row.id] = true
  end
end
collect(first)
-- Insert a newer archive and remove the page boundary. An offset would
-- move under our feet even if only one of these two changes happened.
write('000-new.chat', 'legacy')
write('000-newer.chat', 'legacy')
query(
  '(delete-file! (string-append (group-home-dir g) "/chats/" '
    .. str(cursor.id:sub(9))
    .. ')) (set! *chat-log-files-newest* #f) #t'
)
local next_rows, next_cursor = ok(page, cursor)
assert(#next_rows == 60 and next_cursor)
collect(next_rows)
local tail, last = ok(page, next_cursor)
assert(#tail == 6 and not last)
collect(tail)
local old = ok(chats.read, gid, tail[#tail].id)
assert(old.state == 'archived' and not old.original_id)
reject('no verifiable', chats.resume, gid, old)
reject('Archive moved', chats.read, gid, 'archive:../' .. leaf)
local foreign = ok(tasks.create, 'Other ' .. stub, assert(vim.uv.fs_mkdtemp(home .. '/other.XXXXXXXX')))
reject('workspace', function(cb)
  chats.list(foreign.id, cb, cursor)
end)
reject('Archive moved', chats.read, foreign.id, archive)
local function earlier(chat)
  local earlier_page = ok(chats.older, gid, chat)
  assert(scrollback.prepend(chat, earlier_page))
end
write(leaf, slug, body:sub(2))
query('(set! *chat-log-files-newest* #f) #t')
local row = ok(chats.read, gid, archive)
assert(row.original_id == original and row.cursor and row.truncated and not row.text:find('chat%-record'))
local stale = vim.deepcopy(row)
stale.cursor.stamp = 'changed'
reject('Transcript changed', chats.older, gid, stale)
earlier(row)
earlier(row)
assert(row.text == body and not row.cursor and not row.truncated)
assert(query("(null? (chat-list (list 'groups (list g))))"))
reject('workspace', chats.resume, foreign.id, row)
local forged = vim.tbl_extend('force', row, { original_id = 'chat:1:2' })
reject('identity changed', chats.resume, gid, forged)
-- A chat reset can keep a stable chat ID while changing the log. A
-- conflicting identity in another group must never be stolen or woken.
local other = query('(group-chat-make! ' .. str(foreign.id) .. ')')
local function claim(key, value)
  query('(buffer-set-local! ' .. str(other) .. " '" .. key .. ' ' .. (value and str(value) or '#f') .. ') #t')
end
claim('agent-slug', slug)
reject('owner or workspace', chats.resume, gid, row)
claim('agent-slug')
claim('chat-id', original)
reject('owner or workspace', chats.resume, gid, row)
claim('chat-id')
assert(query("(null? (chat-list (list 'groups (list g))))"))
local resumed = ok(chats.resume, gid, row)
assert(resumed.id == original and not resumed.reused)
local b = '(chat-buffer ' .. str(original) .. ')'
-- A delayed .chat rename must not race the first reply. The final name,
-- durable ID and runtime lookup must agree as soon as resume returns.
assert(query('(let* ((b ' .. b .. [[) (s (agent-slug-of b)))
  (and (equal? b (buffer-local-value 'chat-title b))
       (equal? b (agent-buf s)) (not (agent-info s))))]]))
reject('Archive moved', chats.read, gid, archive)
query(
  '(with-current-buffer ' .. b .. [[ (lambda () (chat-replace-input! (current-buffer) "desktop-secret"))) #t]]
)
query('(buffer-set-local! ' .. b .. ' \'chat-log-id "other-log") #t')
reject('owner or workspace', chats.resume, gid, row)
query('(buffer-set-local! ' .. b .. " 'chat-log-id " .. str(leaf:sub(1, -6)) .. ') #t')
local reopened = ok(chats.resume, gid, row)
assert(reopened.id == original and reopened.reused)
local live = ok(chats.read, gid, original)
assert(live.cursor and live.truncated and not live.text:find('desktop-secret', 1, true))
-- Appending another block and changing the desktop draft cannot shift an
-- existing page cursor, including a cursor in the middle of one message.
query('(let* ((b ' .. b .. [[) (a (chat-render! b "Newer chunk")))
    (agent-block-push! b a (chat-mark b) "prose" '()) #t)]])
earlier(live)
earlier(live)
assert(not live.cursor and live.text:find(payload, 1, true))
assert(not live.text:find('desktop-secret', 1, true) and not live.text:find('Newer chunk', 1, true))
assert(query('(chat-input-text ' .. b .. ')') == 'desktop-secret')
reject('unsent', chats.send, gid, original, 'Do not send', {})
assert(query('(chat-input-text ' .. b .. ')') == 'desktop-secret')
assert(query("(length (chat-list (list 'groups (list g))))") == 1)
assert(query('(not (agent-info ' .. str(slug) .. '))'))
-- Only an explicit reply may start the stub. Its native log and ID must
-- remain the same after restoring and renaming the buffer.
assert(query('(let ((b ' .. b .. [[))
  (with-current-buffer b (lambda () (chat-replace-input! b "")))
  (and (equal? (buffer-local-value 'agent-connector b) stub)
       (equal? (plist-get (connector-config stub) 'backend) "stub")))]]))
local reply = ok(chats.send, gid, original, 'Continue here', {})
assert(reply.id == original and reply.connector == stub)
assert(vim.wait(6000, function()
  local active = ok(chats.read, gid, original)
  return active.text:find('Continued', 1, true) and active.state ~= 'working'
end, 25))
assert(ok(chats.resume, gid, row).reused)
assert(query("(length (chat-list (list 'groups (list g))))") == 1)

-- The block cap can precede the character cap. A new block at the head of
-- the native list must not shift the overlap boundary.
local fixture = query(
  '(let* ((b (group-chat-make! g)) (start (chat-render! b (string-repeat "x" 425))))'
    .. [[(let loop ((i start) (out '()))
     (if (= i (+ start 425))
       (buffer-set-local! b 'agent-blocks out)
       (loop (+ i 1) (cons (list i (+ i 1) "meta") out))))
    (chat-stable-id! b))]]
)
local blocks = ok(chats.read, gid, fixture)
assert(#blocks.parts == 400 and blocks.cursor.depth == 25)
query('(let* ((b (chat-buffer ' .. str(fixture) .. [[)) (a (chat-render! b "new")))
   (agent-block-push! b a (chat-mark b) "prose" '()) #t)]])
earlier(blocks)
assert(#blocks.parts == 425 and not blocks.cursor)
for i = 2, #blocks.parts do
  assert(blocks.parts[i][3] == blocks.parts[i - 1][3] + 1)
end
-- Retitling is optional in Compos. A refusal must still promote the
-- original verified chat, and no active runtime may be started.
local quiet_leaf = 'quiet-' .. stub .. '.chat'
local quiet_slug = 'chat-1750000001-' .. gid:match(':(%d+)$')
write(quiet_leaf, quiet_slug, '### You\nKeep this title')
query('(set! *chat-log-files-newest* #f) #t')
local quiet = ok(chats.read, gid, 'archive:' .. quiet_leaf)
local original_request = rpc.request
rpc.request = function(expr, cb, opts)
  return original_request(
    [[(with-stub 'chat-title (lambda (b title) #f) (lambda () ]] .. expr .. '))',
    cb,
    opts
  )
end
local retained = ok(chats.resume, gid, quiet)
rpc.request = original_request
assert(retained.id == quiet.original_id and not retained.reused)
assert(
  query(
    '(let ((b (chat-buffer '
      .. str(retained.id)
      .. '))) (and b (not (buffer-context-only? b)) (equal? (buffer-group b) g) (not (agent-info '
      .. str(quiet_slug)
      .. '))))'
  )
)
assert(vim.deep_equal(before, eval(frame)))
print('archive paging and quiet resume passed')
