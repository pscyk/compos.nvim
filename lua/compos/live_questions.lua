-- A branching question belongs to a pending agent call. It is neither a
-- filed task nor a tool permission. Require the matching, unanswered card
-- before allowing a response, including when the runtime beats its render.
local rpc = require('compos.rpc')
local M = {}

-- Keep the revision in sync with support/inbox.scm. The block's position,
-- buffer and turn disambiguate repeated prompts and reused backend IDs.
-- Both 0.9.46 and 0.9.47 use seven fields for an open question. A
-- resolved card disappears on 0.9.46 and gains an eighth field on 0.9.47.
M.snapshot = [[(lambda (b)
  (let* ((s (agent-slug-of b)) (i (and s (agent-info s)))
         (q (and i (plist-get i 'question))) (id (buffer-local-value 'chat-id b)))
    (and q id (not (plist-get i 'permission)) (eq? 'needs_attention (plist-get i 'status))
         (equal? b (plist-get i 'buffer)) (equal? s (plist-get i 'slug))
         (equal? s (chat-runtime-slug b))
         (equal? (buffer-find (list 'chat-ids (list id))) (list b))
         (let* ((r (plist-get q 'id)) (t (plist-get q 'question)) (a (plist-get q 'answers))
                (open (filter (lambda (x) (and (= (length x) 7)
                                               (equal? (nth 2 x) "question"))) (agent-blocks b))))
           (and (or (number? r) (and (string? r) (not (equal? r ""))))
                (string? t) (not (equal? (string-trim t) ""))
                (list? a) (every (lambda (v) (and (string? v) (not (equal? (string-trim v) "")))) a)
                (equal? (map cddr open) (list (list "question" r s t a)))
                (list 'id r 'slug s 'question t 'answers a 'revision (content-hash (value->string
                  (list (buffer-group b) (buffer-read-many (list b) '(id) '()) id s
                        (plist-get i 'session) (buffer-local-value 'agent-turn-t0 b) q open)))))))))]]

local function request_id(id)
  return (type(id) == 'string' and id ~= '')
    or (type(id) == 'number' and math.abs(id) < 2 ^ 53 and id == math.floor(id))
end

local function valid(q)
  return type(q) == 'table'
    and request_id(q.id)
    and type(q.slug) == 'string'
    and q.slug ~= ''
    and type(q.question) == 'string'
    and vim.trim(q.question) ~= ''
    and type(q.answers) == 'table'
    and vim.islist(q.answers)
    and vim.iter(q.answers):all(function(a)
      return type(a) == 'string' and vim.trim(a) ~= ''
    end)
    and type(q.revision) == 'string'
    and #q.revision == 64
    and q.revision:match('^%x+$')
end

-- An index selects the exact original label. Text is Compos's explicit
-- Other action. Never turn a cancelled choice into either kind of answer.
function M.respond(gid, chat_id, q, answer, cb)
  if
    type(gid) ~= 'string'
    or not vim.startswith(gid, 'grp:')
    or type(chat_id) ~= 'string'
    or not vim.startswith(chat_id, 'chat:')
    or not valid(q)
    or type(answer) ~= 'table'
    or vim.tbl_count(answer) ~= 1
  then
    return cb('Invalid live question or answer. Refresh first.')
  end
  -- Compos uses this exact string as the cancellation marker in the
  -- transcript, even if a backend offered it as a label. Do not rewrite it.
  if answer.text == 'cancelled' or q.answers[answer.index] == 'cancelled' then
    return cb('Compos reserves "cancelled" for cancelled questions. Choose another answer or rephrase.')
  end
  local value
  if type(answer.index) == 'number' and q.answers[answer.index] then
    value = '(nth ' .. rpc.num(answer.index - 1) .. " (plist-get current 'answers))"
  elseif type(answer.text) == 'string' and vim.trim(answer.text) ~= '' then
    value = rpc.str(answer.text)
  else
    return cb('Choose an answer or type a nonempty response.')
  end
  -- Compare the full displayed payload in the same eval that resolves the
  -- raw request ID. A stale ID is a silent no-op in the native responder.
  local expected = rpc.str(vim.json.encode({ q.id, q.slug, q.question, q.answers, q.revision }))
  local expr = [[(let* ((g ]]
    .. rpc.str(gid)
    .. [[) (id ]]
    .. rpc.str(chat_id)
    .. [[)
      (hits (buffer-find (list 'chat-ids (list id))))
      (b (and (= (length hits) 1) (car hits))))
    (unless (and b (group-record-by-id g) (buffer-exists? b) (chat-buffer? b)
                 (equal? g (buffer-group b)) (equal? id (buffer-local-value 'chat-id b)))
      (error "Question chat changed or is ambiguous. Refresh first."))
    (let ((current (]]
    .. M.snapshot
    .. [[ b)))
      (unless (and current (equal? (map (lambda (k) (plist-get current k))
                                        '(id slug question answers revision))
                                   (json-parse ]]
    .. expected
    .. [[)))
        (error "Live question changed, expired or was answered. Refresh first."))
      (agent-answer-question! (plist-get current 'slug) (plist-get current 'id) ]]
    .. value
    .. [[)
      (list 'delivery "sent" 'revision (plist-get current 'revision))))]]
  return rpc.request(rpc.agent_lock(gid, expr), function(err, ack)
    if err then
      return cb(err)
    end
    if type(ack) ~= 'table' or ack.delivery ~= 'sent' or ack.revision ~= q.revision then
      return cb('Answer result unknown. Check Compos before retrying.')
    end
    cb(nil, ack)
  end)
end

return M
