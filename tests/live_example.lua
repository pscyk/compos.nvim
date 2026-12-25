-- Only the private, freshly booted daemon in scripts/test-daemon.sh.
local rpc = require('compos.rpc')
local home = assert(vim.env.COMPOS_HOME)
assert(vim.env.COMPOS_TEST_DAEMON_PID and home:match('^/tmp/compos%-nvim%-test%.[%w]+/home$'))
assert(rpc.socket() == vim.fs.dirname(home) .. '/state/sock')
local function eval(expression)
  local done, err, result
  rpc.request(expression, function(e, value)
    done, err, result = true, e, value
  end)
  assert(
    vim.wait(16000, function()
      return done
    end, 5),
    'Daemon timeout'
  )
  assert(not err, err)
  return result
end
assert(vim.uv.fs_realpath(eval('(compos-home)')) == vim.uv.fs_realpath(home))
local path = assert(vim.uv.fs_realpath('examples/operations-preview/operations-preview.scm'))
local before = eval('(list (current-buffer) (window-list))')
local registered = eval('(begin (load ' .. rpc.str(path) .. [[)
  (list (featurep 'operations-preview) (and (command-fn "operations-preview") #t)
        (and (assoc "operations-preview" (app-registry-entries)) #t))) ]])
assert(vim.deep_equal(registered, { true, true, true }), vim.inspect(registered))
assert(vim.deep_equal(before, eval('(list (current-buffer) (window-list))')))

-- Drive the same mode map and click hook as LiveView. The browser itself
-- runs in the live-session suite. This part requires only the Compos daemon.
local function state(action)
  local s = eval([[(begin ]] .. action .. [[
    (let* ((b "*operations-preview*") (id (plist-get (list-current b) 'id))
           (d (string-append b " · " id)) (m (string-append b " · Metrics"))
           (html (lambda (buf) (blocks->html (buffer-local-value 'render-blocks buf)))))
      (list 'owner (current-buffer) 'windows (map cadr (window-list)) 'id id
            'rows (buffer-text b) 'page (html d) 'metrics (html m))))]])
  local b = '*operations-preview*'
  assert(s.owner == b and #s.windows == 3, vim.inspect(s.windows))
  for _, name in ipairs({ b, b .. ' · ' .. s.id, b .. ' · Metrics' }) do
    assert(vim.tbl_contains(s.windows, name), vim.inspect(s.windows))
  end
  assert(s.page:find('<svg', 1, true) and s.page:find('<circle', 1, true))
  assert(s.metrics:find('<svg', 1, true) and select(2, s.metrics:gsub('<rect', '')) == 6)
  return s
end

local first = state('(run-command "operations-preview")')
assert(first.id == 'OPS-41' and first.page:find('Checkout timeout'))
assert(first.metrics:find('>107<') and first.metrics:find('>41<'))
local second = state('(run-command (key-binding "<down>"))')
assert(second.id == 'OPS-42' and second.page:find('Stale prices'))
assert(second.metrics:find('>81<') and second.metrics:find('>33<'))
assert(second.page:find('data-pick="operations-preview-guide"', 1, true))

-- A click in a previous page cannot resolve a different row.
local stale = state(
  [[(run-hook-with-args-until-success 'block-click "*operations-preview* · OPS-41" "operations-preview-resolve")]]
)
assert(stale.rows == second.rows)
local resolved = state('(run-command (key-binding "r"))')
assert(resolved.rows:match('OPS%-42%s+resolved') and resolved.page:find('Reopen'))
assert(resolved.metrics:find('>3<'))
local guide = state(
  [[(run-hook-with-args-until-success 'block-click "*operations-preview* · OPS-42" "operations-preview-guide")]]
)
assert(guide.page:find('Compare the shard cursor') and guide.rows == resolved.rows)
local back = state('(run-command (key-binding "<up>"))')
assert(back.id == first.id and not back.page:find('Compare the shard cursor'))
state('(run-command (key-binding "<down>"))')
local reopened = state('(run-command (key-binding "r"))')
assert(reopened.rows:match('OPS%-42%s+open') and reopened.metrics:find('>4<'))
local hidden = state('(run-command (key-binding "o"))')
assert(hidden.page:find('Customer impact', 1, true))
local reset = state('(run-command (key-binding "<up>"))')
assert(reset.id == first.id and reset.rows == first.rows)
print('Scheme app registered without opening, then navigated, rendered and edited in three native panes')
