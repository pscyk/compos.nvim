-- Disposable daemon only. Exercise the real app protocol and Compos prompt
-- handlers without a user session, external commands or a wall-clock wait.
local rpc, app = require('compos.rpc'), require('compos.app_rpc')
local home = assert(vim.env.COMPOS_HOME)
assert(vim.env.COMPOS_TEST_DAEMON_PID and home:match('^/tmp/compos%-nvim%-test%.[%w]+/home$'))
assert(rpc.socket() == vim.fs.dirname(home) .. '/state/sock')
local function wait(send, expected)
  local done, err, value
  send(function(e, v)
    done, err, value = true, e, v
  end)
  assert(
    vim.wait(20000, function()
      return done
    end, 10),
    'Compos RPC timeout'
  )
  if expected then
    assert(err and err:lower():find(expected, 1, true), err or 'Accepted stale request')
  else
    assert(not err, err)
  end
  return value
end
local function eval(expr)
  return wait(function(cb)
    rpc.request(expr, cb)
  end)
end
assert(vim.uv.fs_realpath(eval('(compos-home)')) == vim.uv.fs_realpath(home))
local function request(s, kind, args, expected)
  return wait(function(cb)
    app.request(s, kind, nil, args, cb)
  end, expected)
end
local before = eval('(frame-list)')
local function create(owner)
  local s = { owner = owner, socket = rpc.socket(), timeout = 15000 }
  s.id = request(s, 'new')
  return s
end
local a, b = create('fixture-one'), create('fixture-two')
local frame = rpc.str(a.id)
local function inside(expr)
  return eval('(with-selected-frame ' .. frame .. ' (lambda () ' .. expr .. '))')
end

-- Invoke the same loss notification as the core's 30-minute grace timer.
-- Neovim heartbeats extend the private lease, including on an idle tab.
local deadline = inside("(frame-local 'nvim-app-expiry)")
assert(type(deadline) == 'number')
vim.wait(10)
assert(request(a, 'heartbeat'))
assert(inside("(frame-local 'nvim-app-expiry)") > deadline)
local function lost()
  return eval('(begin (frame-client-lost! ' .. frame .. ') (frame-list))')
end
assert(vim.tbl_contains(lost(), a.id))
local stale = vim.tbl_extend('force', a, { owner = b.owner })
request(stale, 'read', nil, 'expired')
request(stale, 'heartbeat', nil, 'expired')
request(stale, 'close')
assert(request(a, 'read').frame == a.id)
assert(request(b, 'close'))
assert(request(b, 'close'))
assert(vim.tbl_contains(lost(), a.id))

local pick = [[(minibuffer-read* "Choose" '("First" "Second")
  (list (list 'confirm (lambda (v) (set-frame-local! 'fixture-result v)))))]]
local function prompt(form)
  assert(inside(form))
  local mb = request(a, 'read').prompt
  assert(type(mb.stamp) == 'number' and request(a, 'read').prompt.stamp == mb.stamp)
  return mb
end
local function answer(mb, choice, value, expected)
  return request(a, 'answer', {
    prompt = mb.prompt,
    input = mb.input,
    stamp = mb.stamp,
    choice = choice,
    text = value,
  }, expected)
end
local first = prompt(pick)
local second = prompt(pick)
assert(first.prompt == second.prompt and first.input == second.input and first.stamp ~= second.stamp)
answer(first, 'cancel', nil, 'prompt changed')
answer(first, 'pick', 'First', 'prompt changed')
answer(second, 'pick', 'Missing', 'no longer available')
assert(not inside("(frame-local 'fixture-result)"))
assert(not answer(second, 'cancel').prompt)

-- A real change handler can replace its own prompt. Submitting the outer
-- input must leave the new prompt open for its own separate response.
local outer = prompt([[(minibuffer-read* "Choose" '()
  (list (list 'change (lambda (_) ]] .. pick .. [[))))]])
local inner = answer(outer, 'submit', 'First').prompt
assert(inner and inner.stamp ~= outer.stamp and not inside("(frame-local 'fixture-result)"))
assert(not answer(inner, 'pick', 'Second').prompt)
assert(inside("(frame-local 'fixture-result)") == 'Second')
assert(eval('(car (frame-list))') == before[1], 'A command took over the original frame')

assert(request(a, 'close'))
assert(request(a, 'close'))
request(a, 'read', nil, 'expired')
assert(vim.deep_equal(eval('(frame-list)'), before), 'Private frame survived close')

-- Simulate a retained frame carrying an old owner tag. The tag alone
-- cannot revive an expired lease or suppress another client's native close.
local retained = eval(
  "(let ((f (make-frame!))) (set-frame-local-in! f 'nvim-app-owner "
    .. rpc.str(a.owner)
    .. ') (select-frame! '
    .. rpc.str(before[1])
    .. ') f)'
)
a.id, frame = retained, rpc.str(retained)
request(a, 'read', nil, 'expired')
request(a, 'close')
assert(vim.tbl_contains(eval('(frame-list)'), retained), 'Late close deleted a different client')
assert(vim.deep_equal(lost(), before), 'Native frame expiry remained disabled')
print('App ownership, heartbeat, cleanup and stale prompt guards passed')
