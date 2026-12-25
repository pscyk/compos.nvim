-- Disposable daemon only, using an offline stub and synthetic permission
-- requests. No filesystem action or policy change is attached to them.
local rpc = require('compos.rpc')
local tasks = require('compos.tasks')
local chats = require('compos.chats')
local permissions = require('compos.permissions')
local str = rpc.str

local function call(fn, ...)
  local args, done, err, value = { ... }
  args[#args + 1] = function(why, result)
    assert(not done)
    err, value, done = why, result, true
  end
  fn(unpack(args))
  assert(
    vim.wait(18000, function()
      return done
    end, 5),
    'RPC timeout'
  )
  return err, value
end

local function ok(...)
  local err, value = call(...)
  assert(not err, err)
  return value
end

local function reject(pattern, ...)
  local err, value = call(permissions.respond, ...)
  assert(err and not value and err:lower():find(pattern, 1, true), tostring(err))
end

local function eval(expr)
  return ok(rpc.request, expr)
end

assert(vim.env.COMPOS_NVIM_SOCKET and rpc.socket() == vim.env.COMPOS_NVIM_SOCKET)
local home = vim.uv.fs_realpath(eval('(compos-home)'))
assert(
  home
    and (
      home:match('^/private/tmp/')
      or home:match('^/tmp/')
      or vim.startswith(home, vim.uv.fs_realpath(vim.uv.os_tmpdir()) .. '/')
    ),
  'Test daemon only'
)
local dir = assert(vim.uv.fs_mkdtemp(home .. '/permission.XXXXXXXX'))
local name = 'Permission Spec ' .. vim.fs.basename(dir)
local frame = '(list (current-buffer) (active-window) (window-list))'
local before = eval(frame)
local g = ok(tasks.create, name, dir).id
local other = ok(tasks.create, name .. ' other', assert(vim.uv.fs_mkdtemp(home .. '/other.XXXXXXXX'))).id
local connector = 'permissions-stub-' .. vim.fs.basename(dir)
assert(eval([[(begin (set! chat-compact-percent 0)
  (set-symbol-value! 'chat-summary-turn! (lambda (b) #t))
  (define-connector! ]] .. str(connector) .. [[
    '(backend "stub" script (((type chunk text "Ready"))))) #t)]]))
assert(eval('(let ((target ' .. str(g) .. ') (stub ' .. str(connector) .. [[))
  (write-file! (group-config-file target)
    (group-config--defaults-text (list 'cwd (group-cwd target) 'llm (list 'connector stub))))
  (group-config-load! target)
  (let ((config (plist-get (llm-chat-bundle target) 'connector)))
    (and (equal? config stub) (equal? (plist-get (connector-config config) 'backend) "stub"))))]]))

local chat = ok(chats.send, g, false, 'Start', { title = name })
assert(chat.connector == connector)
local id = chat.id
local b = '(chat-buffer ' .. str(id) .. ')'
local s = '(agent-slug-of ' .. b .. ')'
local function wait_for(label, fn)
  for _ = 1, 100 do
    local value = fn()
    if value then
      return value
    end
    vim.wait(25)
  end
  error('Missing ' .. label)
end
wait_for('idle stub', function()
  return eval('(and (eq? (agent-status ' .. s .. ") 'idle) (= (chat-turn-count " .. b .. ') 1))')
end)
local function card()
  return eval('(' .. permissions.snapshot .. ' ' .. b .. ')')
end
local function ask(slot, ms)
  local key = "'nvim-permission-" .. slot
  assert(eval('(let ((buf ' .. b .. ') (slug ' .. s .. [[))
    (task-run!
      (lambda () (agent-ask-permission! slug "delete-file! (ask effect destroy everywhere)" "test-private-input" ]] .. rpc.num(
    ms or 12000
  ) .. [[))
      (lambda (ok answer) (buffer-set-local! buf ]] .. key .. [[ (if ok (symbol->string answer) "failed"))))
    #t)]]))
  return function()
    return eval('(buffer-local-value ' .. key .. ' ' .. b .. ')')
  end
end

assert(not card())
local function inbox_permission()
  local done, failure, entries
  tasks.list_tasks(other, function(err, _, _, rows)
    done, failure, entries = true, err, rows
  end)
  assert(
    vim.wait(9000, function()
      return done
    end, 15),
    'No permission snapshot'
  )
  assert(not failure and type(entries) == 'table', failure or 'No inbox')
  assert(not vim.json.encode(entries):find('test-private-input', 1, true))
  local found = vim.tbl_filter(function(row)
    return row.kind == 'permission' and row.group == g and row.id == id
  end, entries)
  assert(#found <= 1, 'duplicate permission')
  return found[1]
end
local function indicator(n)
  if not eval("(boundp 'compos-inbox-file)") then
    return
  end
  local file = home .. '/inbox/attention.json'
  assert(
    vim.wait(5000, function()
      if vim.fn.filereadable(file) ~= 1 then
        return
      end
      local packet = vim.json.decode(table.concat(vim.fn.readfile(file), ''))
      return packet.permissions == n
    end, 25),
    'Indicator failed to reconcile permissions'
  )
end
local verdict = ask('first')
local first = wait_for('editor permission', card)
local inbox_first = assert(inbox_permission())
indicator(1)
assert(first.allow == true and first.deny == true and #first.revision == 64)
assert(not vim.json.encode(first):find('test-private-input', 1, true))
assert(first.title:find('delete-file!', 1, true))
-- A runtime may raise a request before the policy chooses whether to
-- display it. Do not advertise an action without the matching card.
local snapshot = '(' .. permissions.snapshot .. ' ' .. b .. ')'
assert(not eval("(let ((agent-blocks (lambda (buf) '()))) " .. snapshot .. ')'))
local function options(csv)
  return eval(
    "(let* ((get-info agent-info) (agent-info (lambda (slug) (let* ((i (get-info slug)) (p (plist-get i 'permission))) "
      .. "(plist-put i 'permission (plist-put p 'options '("
      .. csv
      .. '))))))) '
      .. snapshot
      .. ')'
  )
end
local always = options([[("always" "Accept" "allow_always") ("no" "Decline" "reject_once")]])
assert(not always.allow and always.deny)
reject('invalid', g, id, always, 'allow_once')
local conflict = options([[("x" "Once" "allow_once") ("x" "Forever" "allow_always")]])
assert(not conflict.allow and not conflict.deny)
local list = ok(chats.list, g)
assert(list[1].id == id and list[1].permission.revision == first.revision)
local selected = ok(chats.read, g, id)
assert(selected.kind == 'permission' and selected.permission.revision == first.revision)
assert(not vim.json.encode(selected):find('test-private-input', 1, true))
-- The same ID in another buffer cannot inherit the card; after restoring
-- the original identity, the original request is still waiting.
local imp = eval('(group-chat-make! ' .. str(other) .. ')')
local old = eval('(chat-stable-id! ' .. str(imp) .. ')')
local function change_id(to)
  eval('(begin (buffer-set-local! ' .. str(imp) .. " 'chat-id " .. str(to) .. ') #t)')
end
change_id(id)
reject('ambiguous', g, id, first, 'allow_once')
change_id(old)
reject('invalid', g, id, first, 'allow_always')
reject('invalid', g, id, first, 'allow')
reject('ambiguous', other, id, first, 'allow_once')
reject('changed', g, id, vim.tbl_extend('force', first, { title = 'another' }), 'allow_once')
assert(card().revision == first.revision and not verdict())
local ack = ok(permissions.respond, g, id, first, 'allow_once')
assert(ack.delivery == 'sent' and ack.decision == 'allow_once')
assert(wait_for('allow once', verdict) == 'allow')
assert(not card())
assert(not ok(chats.read, g, id).permission)
assert(not inbox_permission())
indicator(0)
reject('expired', g, id, first, 'allow_once')
local denied = ask('second')
local second = wait_for('replacement card', card)
assert(
  assert(inbox_permission()).revision ~= inbox_first.revision,
  'New request needs an independent revision'
)
assert(second.title == first.title and second.revision ~= first.revision)
reject('expired', g, id, first, 'allow_once')
assert(card().revision == second.revision and not denied())
-- Two clients can open the same permission. Only one may acknowledge it.
local sent, stale = 0, 0
for _ = 1, 2 do
  permissions.respond(g, id, second, 'reject_once', function(err, result)
    if err then
      assert(err:find('expired', 1, true), err)
      stale = stale + 1
    else
      assert(result.delivery == 'sent' and result.decision == 'reject_once')
      sent = sent + 1
    end
  end)
end
assert(vim.wait(9000, function()
  return sent + stale == 2
end, 5))
assert(sent == 1 and stale == 1, 'Duplicate permission acknowledgements')
assert(wait_for('deny once', denied) == 'deny')
local expired = ask('expired', 900)
local deadline = wait_for('short-lived permission', card)
assert(wait_for('timeout denial', expired) == 'deny')
reject('expired', g, id, deadline, 'allow_once')
assert(not card())
assert(not inbox_permission())
indicator(0)
assert(vim.deep_equal(before, eval(frame)), 'Desktop changed')
print('Permission integration passed')
