-- Only the user-facing permission card for this exact chat is actionable.
-- The proxy's ask record contains private arguments. Include it in the
-- revision on the daemon, never in the Neovim response or the transcript.
local rpc = require('compos.rpc')
local M = {}

-- Share the bindings between reads and writes. In particular, the ID passed
-- to agent-permission-respond! comes from the validated snapshot itself.
local bindings = [[
(s (agent-slug-of b)) (i (and s (agent-info s)))
(p (and i (plist-get i 'permission))) (r (and p (plist-get p 'rpc-id)))
(t (and p (plist-get p 'title))) (a (and r (permission--ask-record s r)))
(o (and p (plist-get p 'options)))
(x (lambda (k)
 (let ((v (find (lambda (z) (equal? (nth 2 z) k)) o)))
  (and v (string? (car v)) (not (equal? (car v) ""))
       (= 1 (length (filter (lambda (z) (equal? (car z) (car v))) o))) v))))
]]
local card = [[
(and a (string? t) (not (equal? (string-trim t) "")) (equal? t (plist-get a 'title))
 (equal? b (plist-get i 'buffer)) (eq? (plist-get i 'status) 'needs_attention)
 (buffer-local-value 'chat-id b) (equal? s (chat-runtime-slug b))
 (let ((block (find (lambda (v) (and (equal? (nth 2 v) "permission")
                                     (equal? (nth 3 v) t))) (agent-blocks b))))
   (and block (list 'title t 'allow (and (x "allow_once") #t) 'deny (and (x "reject_once") #t)
    'revision (content-hash (value->string
       (list (buffer-group b) (buffer-read-many (list b) '(id) '()) s (plist-get i 'session)
             (buffer-local-value 'agent-turn-t0 b) block p a)))))))
]]
M.snapshot = '(lambda (b) (let* (' .. bindings .. ') ' .. card .. '))'

function M.respond(gid, chat_id, permission, decision, cb)
  local allowed = decision == 'allow_once' and 'allow' or decision == 'reject_once' and 'deny'
  if
    not allowed
    or type(permission) ~= 'table'
    or permission[allowed] ~= true
    or type(permission.title) ~= 'string'
    or type(permission.revision) ~= 'string'
    or #permission.revision ~= 64
    or not permission.revision:match('^%x+$')
    or type(gid) ~= 'string'
    or not vim.startswith(gid, 'grp:')
    or type(chat_id) ~= 'string'
    or not vim.startswith(chat_id, 'chat:')
  then
    return cb('Invalid or unavailable one-time permission action.')
  end
  -- agent-answer-permission! can fall back from allow_once to allow_always.
  -- Resolve only the exact option here. Never re-read the pending slot by
  -- chat alone, switch windows, change policy, or retry an uncertain write.
  local expr = [[(let* ((g ]]
    .. rpc.str(gid)
    .. [[) (id ]]
    .. rpc.str(chat_id)
    .. [[)
    (k ]]
    .. rpc.str(decision)
    .. [[)
    (hits (buffer-find (list 'chat-ids (list id))))
    (b (and (= (length hits) 1) (car hits))))
    (unless (and b (group-record-by-id g) (buffer-exists? b) (chat-buffer? b)
                 (equal? g (buffer-group b)) (equal? id (buffer-local-value 'chat-id b)))
      (error "Permission chat changed or is ambiguous. Refresh first."))
    (let* (]]
    .. bindings
    .. [[ (current ]]
    .. card
    .. [[) (opt (and current (x k))))
      (unless (and current (equal? (plist-get current 'revision) ]]
    .. rpc.str(permission.revision)
    .. [[)
                   (equal? t ]]
    .. rpc.str(permission.title)
    .. [[))
        (error "Permission expired, changed or answered. Refresh first."))
      (unless opt (error "No unique one-time option."))
      (agent-permission-respond! s r (car opt))
      (ignore-errors (lambda () (questions-permission-changed! b)))
      (list 'delivery "sent" 'decision k))) ]]
  return rpc.request(rpc.agent_lock(gid, expr), function(err, ack)
    if err then
      return cb(err)
    end
    if type(ack) ~= 'table' or ack.delivery ~= 'sent' or ack.decision ~= decision then
      return cb('Permission result unknown. Check Compos before retrying.')
    end
    cb(nil, ack)
  end)
end

return M
