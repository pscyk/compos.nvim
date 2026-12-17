-- The desktop keeps ownership of the runtime and drafts. Each request resolves
-- a chat again by its stable ID because titles can change after the first turn.
local rpc = require('compos.rpc')
local tasks = require('compos.tasks')
local M = {}
local str = rpc.str

local function group(gid, expr)
  return '(let ((g '
    .. str(gid)
    .. [[))
    (unless (and (string-prefix? "grp:" g) (group-record-by-id g)) (error "Workspace no longer exists"))
    ]]
    .. expr
    .. ')'
end

-- A pristine native chat might not have a durable ID until its first send.
-- Avoid creating IDs, restoring buffers, or opening windows during a poll.
local identity = [[
  (id-of (lambda (b)
    (or (buffer-local-value 'chat-id b)
        (string-append "draft:" (or (cadr (car (buffer-read-many (list b) '(id) '()))) b)))))
  (members (chat-list (list 'groups (list g))))
  (lookup (lambda (id)
    (let ((matches (if (string-prefix? "chat:" id)
                       (chat-list (list 'chat-ids (list id)))
                       (filter (lambda (b) (equal? id (id-of b))) members))))
      (when (> (length matches) 1) (error "Duplicate chat ID. Check Compos first."))
      (and (pair? matches) (equal? id (id-of (car matches))) (car matches)))))
]]

-- Archive lookups only accept files the daemon lists inside this group.
-- Closed archives are read-only, so opening a row cannot restart an agent.
local archives = [[
  (arch-id (lambda (p) (string-append "archive:" (file-name-nondirectory p))))
  (archives (chats-archived-rows 60 g))
]]

local rows = [[
  (stable (lambda (slug) (and slug (string-replace slug "-" ":"))))
  (tasks (filter (lambda (t) (equal? g (plist-get t 'group))) (todo-tasks)))
  (task-id (lambda (id)
    (let ((t (and id (find (lambda (r) (equal? (plist-get r 'assignee) id)) tasks))))
      (and t (plist-get t 'id)))))
  (describe (lambda (b)
    (let* ((id (id-of b)) (s (agent-slug-of b))
           (runtime (and s (agent-status s))) (info (chat-state b))
           (state (cond ((eq? runtime 'dead) 'stopped)
                        ((eq? runtime 'needs_attention) 'blocked)
                        ((member runtime '(starting running)) 'working)
                        ((and (eq? runtime 'idle) (eq? (plist-get info 'state) 'working)) 'idle)
                        (else (plist-get info 'state)))))
      (list 'id id 'group g 'title (or (chat-title-of b) b)
            'state (symbol->string state) 'kind (plist-get info 'kind) 'message (plist-get info 'msg)
            'parent (and s (stable (subagent-parent s)))
            'children (if s (map stable (subagent-children s)) '())
            'connector (buffer-local-value 'agent-connector b)
            'model (buffer-local-value 'agent-model b)
            'effort (buffer-local-value 'agent-effort b)
            'task_id (or (task-id id)
                         (let ((key (buffer-local-value 'nvim-task-id b)))
                           (and key (find (lambda (t) (equal? key (plist-get t 'id))) tasks) key)))))))
  (saved (lambda (p)
    (let* ((header (car (chats-archived-header p))) (id (stable (plist-get header 'slug))))
      (list 'id (arch-id p) 'group g 'title (or (plist-get header 'title) (file-name-nondirectory p))
            'state "archived" 'connector (plist-get header 'connector) 'children '()
            'model (plist-get header 'model) 'effort (plist-get header 'effort) 'task_id (task-id id)))))
]]

local function normalize(row)
  for k, v in pairs(row) do
    if (v == false or v == '') and k ~= 'text' and k ~= 'truncated' then
      row[k] = nil
    end
  end
  row.children = row.children or {}
  return row
end

local function response(cb, many)
  return function(err, data)
    if err then
      return cb(err)
    end
    if type(data) ~= 'table' then
      return cb('Unexpected response from Compos. Refresh before retrying.')
    end
    if many then
      for _, item in ipairs(data) do
        normalize(item)
      end
    else
      normalize(data)
    end
    cb(nil, data)
  end
end

function M.list(gid, cb)
  local expr = '(let* ('
    .. identity
    .. archives
    .. rows
    .. [[)
    (append (map describe members)
            (map (lambda (p)
              (list 'id (arch-id p) 'group g 'title (chats-archived-title p) 'state "archived"))
              archives)))]]
  return rpc.request(group(gid, expr), response(cb, true))
end

local function lookup(id, expr)
  return '(let* ('
    .. identity
    .. '(b (lookup '
    .. str(id)
    .. [[)))
    (unless (and b (chat-buffer? b) (equal? g (buffer-group b)))
      (error "Chat not in this workspace. Open archived chats in Compos to resume."))
    ]]
    .. expr
    .. ')'
end

function M.read(gid, id, cb)
  -- Only send committed/streaming content up to the input marker. In an
  -- archive the portable transcript precedes the private serialized record.
  local archived = vim.startswith(id, 'archive:')
  local expr = '(let* (' .. identity .. (archived and archives or '') .. rows
  if archived then
    expr = expr
      .. '(p (find (lambda (path) (equal? (arch-id path) '
      .. str(id)
      .. [[)) archives))
      (row (if p (saved p) (error "Archive moved or reopened. Refresh the chat list.")))
      (body (cadr (chats-archived-header p)))
      (text (substring-bytes body 0 (or (chat-file-record-at body) (string-byte-length body))))]]
  else
    -- Streaming shifts the draft boundary. Never apply a newer marker to
    -- an older snapshot, even when the draft makes that offset fit.
    expr = expr
      .. '(b (lookup '
      .. str(id)
      .. [[))
      (row (if (and b (chat-buffer? b) (equal? g (buffer-group b))) (describe b)
               (error "Chat no longer in this workspace")))
      (text (let snapshot ((remaining 3))
              (if (and (> remaining 0) (buffer-exists? b))
                  (let* ((version (buffer-version b))
                         (end (chat-input-start b))
                         (body (buffer-text b)))
                    (if (and (= version (buffer-version b))
                             (<= 0 end) (<= end (string-byte-length body)))
                        (substring-bytes body 0 end)
                        (snapshot (- remaining 1))))
                  (or (chat-flatten b) ""))))]]
  end
  expr = expr
    .. [[
    (n (string-length text)) (start (max 0 (- n 48000))))
    (append row (list 'text (substring text start n) 'truncated (> start 0))))]]
  return rpc.request(group(gid, expr), response(cb))
end

local need_dir = [[
  (dir (or (group-cwd g) (error "Set a valid group working folder first")))
]]

-- A restored chat can carry a stale agent slug. The runtime knows which
-- buffer it owns, and connecting to an occupied slug would close its session.
local owner_check = [[
  (check-owner (lambda (b s)
    (let* ((info (and s (agent-info s))) (live (and info (plist-get info 'buffer))))
      (when (or (and live (not (equal? b live)))
                (and s (equal? s (agent-slug-of b)) (not (equal? b (agent-buf s)))))
        (error "Agent belongs to another chat. Check Compos first.")))))
]]

local ack = [[
  (ack (lambda (b delivery)
    (list 'id (or (buffer-local-value 'chat-id b) (chat-stable-id! b)) 'title (or (chat-title-of b) b) 'delivery delivery
          'model (buffer-local-value 'agent-model b) 'effort (buffer-local-value 'agent-effort b)
          'connector (buffer-local-value 'agent-connector b))))
]]

-- Do not call agent-send-msg! from an RPC frame. Its automatic editor
-- preamble can copy an unrelated desktop selection into this model turn.
-- Keep the group's normal context, routing, attribution and delivery queue.
local scoped_send = [[
  (deliver (lambda (b slug raw)
    (unless (and (equal? g (buffer-group b)) (equal? b (agent-buf slug)))
      (error "Chat owner changed before delivery"))
    (agent-note-turn-source! b slug raw)
    (let* ((seed (buffer-local-value 'agent-seed-context b))
           (prefix (if seed
             (string-append "Continuing a previous session. Prior conversation:\n"
                            (agent-seed-transcript b) "\n\nNew message:\n") ""))
           (context (agent-chat-context-once b seed)))
      (when seed (buffer-set-local! b 'agent-seed-context #f))
      (unless (agent-wake-source raw) (buffer-set-local! b 'chat-auto-continue-count 0))
      (llm-session-send! slug (string-append prefix context raw) raw '()))))
]]

local send = [[
  (when (or (not (equal? "" (chat-input-text b))) (pair? (buffer-local-value 'chat-pending-images b)))
    (error "This chat has an unsent Compos draft. Finish it there first."))
  (when (string-prefix? "chat:" b) (error "Rename this reserved chat title in Compos first."))
  (when (or (eq? (plist-get (chat-state b) 'state) 'blocked)
            (and (agent-slug-of b) (eq? (agent-status (agent-slug-of b)) 'needs_attention)))
    (error "Resolve the pending permission or question in Compos first."))
  (let* ((id (chat-stable-id! b)) (candidate (chat-runtime-slug b)))
    (check-owner b (agent-slug-of b))
    (check-owner b candidate)
    (when (boundp 'syk-route-draft!) (syk-route-draft! b text))
    (let* ((s (or (agent-slug-of b) (chat-ensure-runtime! b)))
           (active (if (eq? (agent-status s) 'dead) (agent-revive! s) s)))
      (check-owner b active)
      (unless (equal? g (buffer-group b)) (error "Chat moved to another workspace"))
      (let* ((result (with-current-buffer b
                      (lambda () (deliver b active (or (skill-expand-input text) text)))))
             (now (or (chat-buffer id) b)))
        (ack now (symbol->string result)))))
]]

function M.send(gid, id, text, opts, cb)
  opts = opts or {}
  if type(text) ~= 'string' or vim.trim(text) == '' or text:find('%z') then
    return cb('Enter a message first')
  end
  if opts.task_id and not tasks.valid_id(opts.task_id) then
    return cb('Invalid task ID')
  end
  local expr = '(let* ('
    .. ack
    .. owner_check
    .. scoped_send
    .. '(text '
    .. str(text)
    .. [[))
    (when (agent-wake-source text) (error "Quote the Compos event prefix before sending."))
  ]]
  local body
  if id then
    local target = opts.task_id
        and [[
      (unless (or (equal? (plist-get t 'assignee) (id-of b))
                  (equal? (buffer-local-value 'nvim-task-id b) (plist-get t 'id)))
        (error "Chat does not belong to the selected task"))
    ]]
      or ''
    body = lookup(id, target .. send)
  else
    local title = vim.trim((opts.title or ''):gsub('[%c]', ' '))
    if vim.startswith(title, 'chat:') then
      return cb('Chat titles cannot start with chat:')
    end
    body = '(let* ('
      .. need_dir
      .. '(task '
      .. (opts.task_id and 't' or '#f')
      .. ')'
      .. '(title (string-trim '
      .. str(title)
      .. [[)))
      (when (string-prefix? "chat:" title) (error "Chat titles cannot start with chat:"))
      (let* ((chat (group-chat-make! g)) (b (or (chat-title chat title) chat)))
        (unless (equal? (buffer-group b) g) (error "Wrong workspace for new chat"))
        (buffer-set-local! b 'default-directory dir)
        (buffer-set-local! b 'chat-directory dir)
        (chat-quiet! b #t)
        (when task (buffer-set-local! b 'nvim-task-id (plist-get task 'id)))
      ]]
      .. send
      .. '))'
  end
  if opts.task_id then
    body = tasks.task_expr(opts.task_id, opts.expected_state, body)
  end
  return rpc.request(group(gid, expr .. body .. ')'), response(cb))
end

function M.stop(gid, id, cb)
  local expr = lookup(id, [[
    (let (]] .. owner_check .. [[ (s (agent-slug-of b)))
      (check-owner b s)
      (unless (and s (member (agent-status s) '(running starting)))
        (error "No running turn to stop"))
      (llm-session-cancel! s)
      (list 'id (id-of b) 'title (or (chat-title-of b) b) 'delivery "cancel-requested"))]])
  return rpc.request(group(gid, expr), response(cb))
end

-- Serialize assignments across Neovim instances. A task with an assignee
-- reopens that chat; a stale/moved assignment is never an invitation to resend.
function M.assign(gid, task_id, expected_state, cb)
  if type(expected_state) == 'function' then
    cb, expected_state = expected_state, nil
  end
  if not tasks.valid_id(task_id) then
    return cb('Invalid task ID')
  end
  local expr = '(let* ('
    .. ack
    .. identity
    .. owner_check
    .. scoped_send
    .. [[
    (state (plist-get t 'state))
    (owner (plist-get t 'assignee))
    (assigned (and (string? owner) (string-prefix? "chat:" owner) (lookup owner)))
    (kept (todo--kept-live t g))
    (held (or assigned kept)))
    (cond
      ((or (and owner (not (equal? owner "")) (not assigned))
           (and kept assigned (not (equal? kept assigned)))
           (and held (not (and (chat-buffer? held) (equal? (buffer-group held) g)))))
        (error "Task already assigned. Check its original owner in Compos."))
      (held
        (unless (equal? held (lookup (id-of held))) (error "Chat moved to another workspace"))
        (check-owner held (agent-slug-of held))
        (append (ack held "existing") (list 'task_id id)))
      ((not (member state '("todo" "inbox")))
        (error "Only unassigned open tasks can start a new agent"))
      ((string-prefix? "chat:" (string-trim (plist-get t 'title)))
        (error "Chat titles cannot start with chat:"))
      ((assoc id (todo-agent-queue)) (error "Task already queued in Compos"))
      (else
        (let* (]]
    .. need_dir
    .. [[ (page (todo--source-page t)))
          (when (and page (llm-mode--companion-existing page))
            (error "Source page already has a chat. Assign it in Compos."))
          (let* ((new (group-chat-make! g))
                 (b (or (chat-title new (plist-get t 'title)) new))
                 (cid (chat-stable-id! b)))
            (unless (equal? (buffer-group b) g) (error "Wrong group for assignment"))
            (buffer-set-local! b 'default-directory dir)
            (buffer-set-local! b 'chat-directory dir)
            (chat-quiet! b #t)
            (todo-update id (list 'assignee cid 'state "doing" 'by "Neovim"
                             'log "Assigned to a chat from Neovim"))
            (todo--keep-chat! t b g)
            (unless (equal? cid (plist-get (get id) 'assignee))
              (error "Assignment changed before delivery"))
            (let ((brief (todo--brief (get id) cid)))
              (when (boundp 'syk-route-draft!) (syk-route-draft! b brief))
              (with-current-buffer b (lambda ()
                (deliver b (chat-ensure-runtime! b) (string-append "[agent] " brief)))))
            (append (ack b "assigned") (list 'task_id id)))))))]]
  return rpc.request(group(gid, tasks.task_expr(task_id, expected_state, expr)), response(cb))
end

return M
