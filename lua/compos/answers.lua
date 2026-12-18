-- A native question's rendered task includes its original prompt, choices,
-- context, owner and state, without the byte offsets of unrelated rows.
local rpc = require('compos.rpc')
local M = {}
M.revision = [[(lambda (q) (content-hash (todo--render (plist-get q 'todo))))]]

-- questions-answer! always runs questions--tell!, which wakes the recorded
-- chat (sometimes an unrelated desktop frame) and sends desktop selections.
-- Use its persistence steps only. The user may explicitly request a separate
-- delivery to the verified task owner through the normal Neovim chat path.
local save = [[
  (let ((note (string-append "The user's answer, " (format-time (current-time) "%Y-%m-%d %H:%M")
                            ": " text "\n(to: " prompt ")")))
    (if filed
        (begin
          (for-each (lambda (x) (todo-update x (list 'note note 'by todo-user))) refs)
          (questions--close! id text))
        (todo-update id (list 'state "todo" 'status "Answer saved in task notes." 'note note
                              'log (string-append "answered: " text) 'by todo-user))))
  (unless (equal? (plist-get (get id) 'state) (if filed "done" "todo"))
    (error "Check the question in Compos before retrying."))
  (ignore-errors (lambda ()
    (notifications-resolve! (questions--page id))
    (questions-chat-sync! chat)
    (questions--redraw!)))
]]

-- Recheck before dispatch. An existing agent may have changed or stopped
-- while the answer was being saved. Never start a new agent to answer it.
local owner = [[
  (target (lambda ()
    (let* ((owners (filter string?
                      (map (lambda (x) (plist-get (get x) 'assignee)) (if filed refs (list id)))))
           (hits (buffer-find (list 'chat-ids (list to))))
           (b (and (= 1 (length hits)) (car hits)))
           (s (and b (agent-slug-of b))))
      (unless (if (null? owners) (equal? chat to) (every (lambda (x) (equal? x to)) owners))
        (error "Question owner changed. Refresh first."))
      (unless (and b (buffer-exists? b) (chat-buffer? b) (equal? g (buffer-group b))
                   (equal? to (buffer-local-value 'chat-id b)) s (equal? s (chat-runtime-slug b)))
        (error "No unique live chat in this workspace. Save only."))
      (check-owner b s)
      (unless (and (member (agent-status s) '(idle api))
                   (not (buffer-local-value 'chat-turn-active b))
                   (not (questions--pending-permission b)))
        (error "Agent is busy or unavailable. Save only."))
      (when (or (not (equal? "" (chat-input-text b))) (pair? (buffer-local-value 'chat-pending-images b)))
        (error "Unsent Compos draft. Save only."))
      b)))
]]

local dispatch = [[
  (let ((sent (and to (ignore-errors (lambda ()
          (let ((b (target))
                (msg (string-append "[todo] The user answered: " (questions--one-line text)
                         "\nQuestion: " prompt "\nAnswer: " text
                         (if (pair? refs) (string-append "\nTasks: " (string-join refs ", ")) "")
                         "\nAct on it now.")))
            (with-current-buffer b (lambda () (deliver b (agent-slug-of b) msg)))))))))
    (list 'id id 'delivery (if (member sent '(sent queued)) "woken" "saved")
          'chat (and (member sent '(sent queued)) to)))
]]

local function valid_text(text)
  if type(text) ~= 'string' or #text > 16384 or vim.trim(text) == '' or text:find('[%z\1-\8\11-\31]') then
    return false
  end
  -- Compos writes this answer into Markdown notes, sometimes as a log.
  for l in text:gmatch('[^\n]+') do
    if
      l:match('^%s*#+%s')
      or l:match('^%s*#%+')
      or l:match('^%s*```')
      or l:match('^%s*~~~')
      or l:match('^%s*DEADLINE:')
      or l:match('^%s*SCHEDULED:')
      or l:match('^Todo: ')
      or l:match('^Chat: ')
    then
      return false
    end
  end
  return true
end

function M.send(gid, q, text, cb)
  local tasks, chats = require('compos.tasks'), require('compos.chats')
  if
    type(gid) ~= 'string'
    or not vim.startswith(gid, 'grp:')
    or type(q) ~= 'table'
    or not tasks.valid_id(q.id)
    or not (q.kind == 'filed' or q.kind == 'blocked')
    or type(q.question) ~= 'string'
    or type(q.revision) ~= 'string'
    or #q.revision ~= 64
    or (q.chat and type(q.chat) ~= 'string')
    or (q.resume and (type(q.resume) ~= 'string' or not vim.startswith(q.resume, 'chat:')))
  then
    return cb('Invalid question or recipient. Refresh first.')
  end
  if not valid_text(text) then
    return cb('Use a plain text answer up to 16 KiB without task headings, metadata or fences.')
  end
  local str = rpc.str
  local body = [[(let* ((q (find (lambda (x) (equal? id (plist-get x 'id))) (questions-open)))
       (prompt ]] .. str(q.question) .. [[)
       (filed ]] .. (q.kind == 'filed' and '#t' or '#f') .. [[)
       (chat ]] .. (q.chat and str(q.chat) or '#f') .. [[)
       (to ]] .. (q.resume and str(q.resume) or '#f') .. [[)
       (text ]] .. str(text) .. [[)
       (refs (and q (plist-get q 'todos)))
       ]] .. chats.owner_check .. chats.scoped_send .. owner .. [[)
    (unless (and q (eq? (plist-get q 'kind) (if filed 'filed 'blocked))
                 (equal? (plist-get q 'group) g)
                 (equal? prompt (plist-get q 'question))
                 (equal? chat (plist-get q 'chat))
                 (equal? (]] .. M.revision .. ' q) ' .. str(q.revision) .. [[))
      (error "Question changed or closed. Refresh first."))
    (for-each get refs)
    (when to (target))
    ]] .. save .. dispatch .. ')'
  local expr = '(let ((g '
    .. str(gid)
    .. ')) (unless (group-record-by-id g) (error "Missing workspace")) '
    .. tasks.task_expr(q.id, 'blocked', body)
    .. ')'
  return rpc.request(expr, function(err, ack)
    if err then
      return cb(err)
    end
    if type(ack) ~= 'table' or ack.id ~= q.id or (ack.delivery ~= 'saved' and ack.delivery ~= 'woken') then
      return cb('Answer status unknown. Refresh before retrying.')
    end
    ack.message = ack.delivery == 'woken' and 'Answer saved and sent to chat.'
      or (q.resume and 'Answer saved. Chat delivery unconfirmed.' or 'Answer saved.')
    cb(nil, ack)
  end)
end

return M
