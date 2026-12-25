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
            'needs_start (not s)
            'attention (eq? runtime 'needs_attention)
            'permission (and (eq? runtime 'needs_attention) (]] .. require('compos.permissions').snapshot .. [[ b))
            'live_question (and (eq? runtime 'needs_attention) (]] .. require('compos.live_questions').snapshot .. [[ b))
            'can_resume (and (memq runtime '(idle api))
                             (not (buffer-local-value 'chat-turn-active b))
                             (equal? s (chat-runtime-slug b)))
            'parent (and s (stable (subagent-parent s)))
            'children (if s (map stable (subagent-children s)) '())
            'connector (buffer-local-value 'agent-connector b)
            'model (buffer-local-value 'agent-model b)
            'effort (buffer-local-value 'agent-effort b)
            'companion (and (boundp 'buffer-relation) (buffer-relation b 'companion))
            'linked (and (boundp 'buffer-relation) (buffer-relation b 'linked))
            'task_id (or (task-id id)
                         (let ((key (buffer-local-value 'nvim-task-id b)))
                           (and key (find (lambda (t) (equal? key (plist-get t 'id))) tasks) key)))))))
  (saved (lambda (p header)
    (let* ((id (stable (plist-get header 'slug))))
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
  if row.parts then
    local lines = {}
    for _, part in ipairs(row.parts) do
      lines[#lines + 1] = part[2]
    end
    row.text = table.concat(lines, '\n')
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

local function lookup(id, expr, bound)
  return '(let* ('
    .. (bound and '' or identity)
    .. '(b (lookup '
    .. str(id)
    .. [[)))
    (unless (and b (chat-buffer? b) (equal? g (buffer-group b)))
      (error "Chat not in this workspace. Open archived chats in Compos to resume."))
    ]]
    .. expr
    .. ')'
end

-- Compos stores tool arguments and results inline with the conversation.
-- Parallel tool spans overlap and a running tool can leave an unmarked tail.
-- Restored sessions can retain stale ranges over a newer message. Reject
-- those slices, preserving saved user text and independent tool identities.
-- Only copy explicit message ranges. Page by visible content so even a huge
-- tool response cannot evict the question or the assistant's reply.
local live_page = [[
  (page (lambda (body end blocks pending)
    (let loop ((bs (if (and (number? pending) (<= 0 pending) (< pending end))
                       (cons (list pending end "prose") blocks) blocks))
               (left 48000) (slots 400) (edge end) (out '()))
      (if (or (null? bs) (<= left 0) (<= slots 0))
          (list 'parts out 'truncated (pair? bs))
          (let* ((x (car bs)) (a (car x)) (z (cadr x)) (k (nth 2 x))
                 (tool (equal? k "tool"))
                 (say (member k '("user" "queued" "prose" "meta" "plan" "question"
                                  "filed-question" "status" "eval")))
                 (user (member k '("user" "queued")))
                 (saved (and user (> (length x) 3) (string? (nth 3 x)) (nth 3 x)))
                 (valid (and (<= 0 a) (<= a z) (<= z end) (or saved tool (<= z edge)))))
            (if (not (and valid (or tool say)))
                (loop (cdr bs) left (- slots 1) (if valid (min edge a) edge) out)
                (let* ((s (cond (tool (or (nth 4 x) "Tool"))
                                (saved saved)
                                (else (substring-bytes body a z))))
                       (n (string-length s)) (cut (max 0 (- n left)))
                       (part (cond
                              (tool (list k (substring s 0 (min n 180)) (nth 3 x)
                                         (nth 6 x) (and (> (length x) 8) (nth 8 x))))
                              (user (list k (substring s cut n) (agent-wake-source s) a))
                              (else (list k (substring s cut n) a))))
                       (next (cons part out)))
                  (if (> cut 0)
                      (list 'parts next 'truncated #t)
                      (loop (cdr bs) (- left n) (- slots 1) (min a edge) next)))))))))
  (result (let snapshot ((remaining 3))
    (if (and (> remaining 0) (buffer-exists? b))
        (let* ((version (buffer-version b)) (end (chat-input-start b))
               (blocks (agent-blocks b)) (pending (buffer-local-value 'agent-prose-from b))
               (body (buffer-text b)))
          (if (and (= version (buffer-version b)) (<= 0 end) (<= end (string-byte-length body)))
              (append (page body end blocks pending) (list 'bytes end))
              (snapshot (- remaining 1))))
        (let* ((s (or (chat-flatten b) "")) (n (string-length s)))
          (list 'text (substring s (max 0 (- n 48000)) n) 'bytes (string-byte-length s) 'truncated (> n 48000)))))))
  (append row result
    (list 'cwd (buffer-directory b) 'turns (chat-turn-count b)
          'summary (chats-summary b)
          'default_model (plist-get (llm-chat-bundle g) 'model))))]]

function M.read(gid, id, cb)
  local archived = vim.startswith(id, 'archive:')
  local expr = '(let* (' .. identity .. (archived and archives or '') .. rows
  if archived then
    -- Keep the portable transcript, excluding the private serialized record.
    expr = expr
      .. '(p (find (lambda (path) (equal? (arch-id path) '
      .. str(id)
      .. [[)) archives))
      (archive (if p (chats-archived-header p) (error "Archive moved or reopened. Refresh the chat list.")))
      (header (car archive))
      (row (saved p header))
      (body (cadr archive))
      (text (substring-bytes body 0 (or (chat-file-record-at body) (string-byte-length body))))
      (n (string-length text)) (start (max 0 (- n 48000))))
      (append row (list 'text (substring text start n) 'truncated (> start 0)
                        'bytes (string-byte-length text)
                        'summary (plist-get header 'summary) 'cwd (plist-get header 'directory))))]]
  else
    expr = expr
      .. '(b (lookup '
      .. str(id)
      .. [[))
      (row (if (and b (chat-buffer? b) (equal? g (buffer-group b))) (describe b)
               (error "Chat no longer in this workspace")))
      ]]
      .. live_page
  end
  -- Keep the single bounded RPC line compact. These templates have no
  -- Scheme line comments and dynamic strings are base64 encoded.
  return rpc.request((group(gid, expr):gsub('\n[ \t]*', ' ')), response(cb))
end

-- Look up the completed result by ID only on explicit expansion. Never
-- infer ownership from buffer offsets or send the underlying wire record.
function M.tool_result(gid, id, call, cb)
  local expr = '(let* ((key '
    .. str(call)
    .. [[)
      (matches (lambda (r) (and (equal? (car r) "tool-result") (equal? (cadr r) key))))
      (hits (filter matches (apply append (map (lambda (t) (plist-get t 'blocks)) (chat-record b))))))
    (unless (and (agent--tool-block b key) (= (length hits) 1) (string? (nth 2 (car hits))))
      (error "No unique saved result for this call."))
    (let* ((s (nth 2 (car hits))) (n (string-length s)))
      (list 'text (substring s 0 (min n 131072)) 'truncated (> n 131072))))]]
  return rpc.request(group(gid, lookup(id, expr)), response(cb))
end

local need_dir = [[
  (dir (or (group-cwd g) (error "Set a valid group working folder first")))
]]

-- A restored chat can carry a stale agent slug. The runtime knows which
-- buffer it owns, and connecting to an occupied slug would close its session.
-- agent-buf indexes only awake buffers. A synthetic name after a restart
-- is not a competing owner. Verify the saved identity before waking a chat.
-- A wake can discard the dead runtime slug. The durable chat ID must survive.
local owner_check = [[
  (check-owner (lambda (b s)
    (when s
      (let* ((info (agent-info s)) (live (and info (plist-get info 'buffer)))
             (own (equal? s (agent-slug-of b))))
        (when (and live (not (equal? live b)))
          (error "Agent belongs to another chat. Check Compos first."))
        (when (and own (not info) (not (buffer-exists? b)))
          (let ((cid (buffer-local-value 'chat-id b)))
            (unless (and (string? cid) (buffer-known? b) (chat-buffer? b)
                         (equal? (buffer-group b) g) (equal? s (chat-runtime-slug b))
                         (equal? (agent-buf s) (agent-buffer s)) (not (buffer-known? (agent-buffer s)))
                         (equal? (buffer-find (list 'chat-ids (list cid))) (list b))
                         (equal? (filter (lambda (v) (equal? (agent-slug-of v) s)) (chat-list '())) (list b)))
              (error "Cannot verify the saved chat owner. Refresh before continuing."))
            (buffer-create b)
            (unless (and (buffer-exists? b) (chat-buffer? b) (equal? (buffer-group b) g)
                         (equal? cid (buffer-local-value 'chat-id b))
                         (or (not (agent-slug-of b)) (equal? s (agent-slug-of b))))
              (error "Saved chat changed while waking. Refresh before continuing."))))
        (when (and own (agent-slug-of b) (not (equal? b (agent-buf s))))
          (error "Agent belongs to another chat. Check Compos first."))))))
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
-- Only prompts and assignments opt into Recall. Never look up a task answer.
local scoped_send = [[
  (deliver (lambda (b slug raw &optional recall?)
    (unless (and (equal? g (buffer-group b)) (equal? b (agent-buf slug)))
      (error "Chat owner changed before delivery"))
    (agent-note-turn-source! b slug raw)
    (let* ((seed (buffer-local-value 'agent-seed-context b))
           (prefix (if seed
             (string-append "Continuing a previous session. Prior conversation:\n"
                            (agent-seed-transcript b) "\n\nNew message:\n") ""))
           (context (agent-chat-context-once b seed))
           (recipe (and recall? (boundp 'recall-note)
                        (ignore-errors (lambda () (recall-note b raw))))))
      (when seed (buffer-set-local! b 'agent-seed-context #f))
      (unless (agent-wake-source raw) (buffer-set-local! b 'chat-auto-continue-count 0))
      (llm-session-send! slug
        (string-append prefix context (if (string? recipe) recipe "") raw) raw '()))))
]]

-- Question replies use the same scoped delivery path after explicit consent.
M.owner_check = owner_check
M.scoped_send = scoped_send

-- Resolve the routing decision again inside tasks.task_expr's todo lock.
-- Only an unassigned task can use a Neovim-created draft as its implicit
-- owner. A native retained chat and a new assignee must never disagree.
local task_owner = [[
  (task-owner (lambda (use-links)
    (let* ((owner (plist-get t 'assignee))
           (claimed (and owner (not (equal? owner ""))))
           (assigned (and claimed (string? owner) (string-prefix? "chat:" owner) (lookup owner)))
           (kept (todo--kept-live t g))
           (linked (if (and use-links (not claimed) (not kept))
                       (filter (lambda (c) (equal? (buffer-local-value 'nvim-task-id c) id)) members)
                       '()))
           (held (or assigned kept (and (pair? linked) (car linked)))))
      (when (or (and claimed (not assigned))
                (and assigned kept (not (equal? assigned kept)))
                (and held (not (and (chat-buffer? held) (equal? (buffer-group held) g)))))
        (error "Task already assigned. Check its original owner in Compos."))
      (when (> (length linked) 1)
        (error "Several chats are linked to this task. Open the original chat."))
      (when (and held (not (equal? held (lookup (id-of held)))))
        (error "Chat moved to another workspace"))
      held)))
]]

local function task_send(id, opts, body)
  local check = opts.expected_assignee ~= nil
      and [[(unless (equal? (or (plist-get t 'assignee) "") ]] .. str(opts.expected_assignee) .. [[) (error "Task assignee changed. Refresh before sending."))]]
    or ''
  local match = id and '(and held (equal? (id-of held) ' .. str(id) .. '))' or '(not held)'
  return [[
    (when (or (questions--filed? t) (questions--blocked? t))
      (error "Open the question and press i to answer it."))
    (let* (]] .. identity .. task_owner .. [[ (held (task-owner #t)))
      ]] .. check .. [[
      (when (assoc id (todo-agent-queue)) (error "Task already queued in Compos"))
      (unless ]] .. match .. [[ (error "Task owner changed. Open the original chat before sending."))
      ]] .. body .. ')'
end

-- The socket reads one bounded JSON line. These templates contain no
-- Scheme line comments. All dynamic strings are base64 encoded by str().
local function compact(expr)
  return (expr:gsub('\n[ \t]*', ' '))
end

local function send_body(direct, explicit_model)
  local submit = '(deliver b active (or (skill-expand-input text) text) #t)'
  if direct then
    submit = '(bf-apply-start! t b request-key (lambda () ' .. submit .. '))'
  end
  -- Optional policy belongs to the local daemon. Respect a selected model.
  local route = explicit_model and ''
    or "(when (and (not task-reply) (boundp 'compos-nvim-route-draft!)) (compos-nvim-route-draft! b text))"
  return [[
  (when (or (not (equal? "" (chat-input-text b))) (pair? (buffer-local-value 'chat-pending-images b)))
    (error "This chat has an unsent Compos draft. Finish it there first."))
  (when (string-prefix? "chat:" b) (error "Rename this reserved chat title in Compos first."))
  (when (or (eq? (plist-get (chat-state b) 'state) 'blocked)
            (and (agent-slug-of b) (eq? (agent-status (agent-slug-of b)) 'needs_attention)))
    (error "Resolve the pending permission or question in Compos first."))
  (let* ((id (chat-stable-id! b)) (candidate (chat-runtime-slug b)) (existing (agent-slug-of b)))
    (check-owner b existing)
    (check-owner b candidate)
    (when (and task-reply (not (and existing (equal? existing candidate)
                                    (memq (agent-status existing) '(idle api running starting)))))
      (error "Task agent stopped or changed. Reply from the original chat."))
    ]] .. route .. [[
    (let* ((s (if task-reply existing (or (agent-slug-of b) (chat-ensure-runtime! b))))
           (active (if (and (not task-reply) (eq? (agent-status s) 'dead)) (agent-revive! s) s)))
      (check-owner b active)
      (unless (equal? g (buffer-group b)) (error "Chat moved to another workspace"))
      (let* ((result (with-current-buffer b
                      (lambda () ]] .. submit .. [[)))
             (now (or (chat-buffer id) b)))
        (ack now (symbol->string result)))))
]]
end

local function new_chat_model_expr(mc)
  if type(mc) ~= 'table' then
    return '', false
  end
  if type(mc.preset) == 'string' and mc.preset ~= '' then
    return [[
      (when (and (boundp 'llm-bundle-named) (boundp 'llm-bundle-apply!))
        (let ((bundle (llm-bundle-named ]] .. str(mc.preset) .. [[)))
          (unless bundle (error "Saved preset no longer exists."))
          (llm-bundle-apply! b bundle)))
    ]],
      true
  end
  local parts = {}
  if type(mc.connector) == 'string' and mc.connector ~= '' then
    parts[#parts + 1] = "(buffer-set-local! b 'agent-connector " .. str(mc.connector) .. ')'
  end
  if type(mc.model) == 'string' and mc.model ~= '' then
    local val = mc.model == 'default' and '#f' or str(mc.model)
    parts[#parts + 1] = "(buffer-set-local! b 'agent-model " .. val .. ')'
  end
  if type(mc.effort) == 'string' and mc.effort ~= '' then
    local val = mc.effort == 'default' and '#f' or str(mc.effort)
    parts[#parts + 1] = "(buffer-set-local! b 'agent-effort " .. val .. ')'
  end
  if #parts == 0 then
    return '', false
  end
  parts[#parts + 1] = "(when (boundp 'agent-update-modeline!) (agent-update-modeline! b))"
  return table.concat(parts, ' '), true
end

function M.send(gid, id, text, opts, cb)
  opts = opts or {}
  if type(text) ~= 'string' or vim.trim(text) == '' or text:find('%z') then
    return cb('Enter a message first')
  end
  if opts.task_id and not tasks.valid_id(opts.task_id) then
    return cb('Invalid task ID')
  end
  if opts.task_id and opts.expected_assignee ~= nil and type(opts.expected_assignee) ~= 'string' then
    return cb('Invalid task assignee')
  end
  if opts.from_chat and (not opts.task_id or type(id) ~= 'string' or not vim.startswith(id, 'chat:')) then
    return cb('Select the original task conversation first.')
  end
  if
    opts.application
    and (
      not opts.task_id
      or type(opts.application) ~= 'string'
      or #opts.application ~= 64
      or not opts.application:match('^%x+$')
    )
  then
    return cb('Invalid application identity.')
  end
  local model_setup, explicit_model = '', false
  if not id then
    model_setup, explicit_model = new_chat_model_expr(opts.model_choice)
  end
  local send = send_body(opts.application, explicit_model)
  local expr = '(let* ('
    .. ack
    .. owner_check
    .. scoped_send
    .. (opts.application and '(request-key ' .. str(opts.application) .. ')' or '')
    .. '(task-reply '
    .. (id and opts.task_id and opts.from_chat ~= true and '#t' or '#f')
    .. ')'
    .. '(text '
    .. str(text)
    .. [[))
    (when (agent-wake-source text) (error "Quote the Compos event prefix before sending."))
  ]]
  local body
  if id then
    body = lookup(id, send, opts.task_id)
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
      .. (opts.application and "(plist-get t 'title)" or str(title))
      .. [[)))
      (when (string-prefix? "chat:" title) (error "Chat titles cannot start with chat:"))
      (let* ((chat (group-chat-make! g)) (b (or (chat-title chat title) chat)))
        (unless (equal? (buffer-group b) g) (error "Wrong workspace for new chat"))
        (buffer-set-local! b 'default-directory dir)
        (buffer-set-local! b 'chat-directory dir)
        (chat-quiet! b #t)
        (when task (buffer-set-local! b 'nvim-task-id (plist-get task 'id)))
      ]]
      .. model_setup
      .. send
      .. '))'
  end
  if opts.task_id then
    if opts.draft_only and not opts.application then
      body = [[(when (and held (boundp 'bf-apply-stop!)) (bf-apply-stop! (agent-slug-of held))) ]] .. body
    end
    if opts.application then
      body = [[
        (unless (boundp 'bf-apply-start!) (error "Install the direct application controls in Compos."))
        (bf-apply-eligible! t request-key)
      ]] .. body
    end
    body = tasks.task_expr(opts.task_id, opts.expected_state, task_send(id, opts, body))
  end
  return rpc.request(compact(group(gid, expr .. body .. ')')), response(cb))
end

function M.stop(gid, id, cb)
  local expr = lookup(id, [[
    (let (]] .. owner_check .. [[ (s (agent-slug-of b)))
      (check-owner b s)
      (unless (and s (member (agent-status s) '(running starting)))
        (error "No running turn to stop"))
      (when (boundp 'bf-apply-stop!) (bf-apply-stop! s))
      (llm-session-cancel! s)
      (list 'id (id-of b) 'title (or (chat-title-of b) b) 'delivery "cancel-requested"))]])
  return rpc.request(group(gid, expr), response(cb))
end

-- Read available models, efforts, backends and saved presets for one live chat,
-- or for the workspace defaults when id is nil (e.g. composing a new chat).
-- Purely read-only: never probes background connectors or moves desktop focus.
function M.model_options(gid, id, cb)
  if type(id) == 'function' then
    cb, id = id, nil
  end
  if id ~= nil and (type(id) ~= 'string' or id == '') then
    id = nil
  end
  if id and vim.startswith(id, 'archive:') then
    return cb('Restore archived chats in Compos before changing their model.')
  end
  local core = [[
    (let* ((s (and b (agent-slug-of b)))
           (gb (if b #f (and (boundp 'llm-chat-bundle) (ignore-errors (lambda () (llm-chat-bundle g))))))
           (cur-conn (or (and b (buffer-local-value 'agent-connector b))
                         (and (pair? gb) (plist-get gb 'connector))
                         (and (boundp '*default-connector*) *default-connector*)
                         ""))
           (cur-model (or (and b (buffer-local-value 'agent-model b))
                          (and (pair? gb) (let ((m (plist-get gb 'model))) (and (string? m) (not (equal? m "default")) m)))
                          ""))
           (cur-effort (or (and b (buffer-local-value 'agent-effort b))
                           (and (pair? gb) (let ((e (plist-get gb 'effort))) (and (string? e) (not (equal? e "default")) e)))
                           ""))
           (cur-preset (or (and b (boundp 'llm-config-preset-name)
                                (ignore-errors (lambda () (llm-config-preset-name b))))
                           ""))
           (turn-active (or (and b (buffer-local-value 'chat-turn-active b) #t)
                            (and s (member (agent-status s) '(running starting)) #t)
                            #f))
           (entry-eff (lambda (e)
             (let* ((t1 (if (pair? e) (cdr e) '()))
                    (t2 (if (pair? t1) (cdr t1) '()))
                    (effs (if (and (pair? t2) (pair? (car t2))) (car t2) '()))
                    (t3 (if (pair? t2) (cdr t2) '()))
                    (def (if (and (pair? t3) (string? (car t3))) (car t3) "")))
               (list effs def))))
           (eff-for (lambda (cname mid)
             (let ((info (and b (boundp 'chat-model-effort-info)
                              (ignore-errors (lambda () (chat-model-effort-info b cname mid))))))
               (if (and (pair? info) (pair? (cdr info)) (pair? (car info)))
                   info
                   (let* ((r (and (string? mid) (not (equal? mid "")) (not (equal? mid "default"))
                                  (boundp 'llm-model-reasoning)
                                  (ignore-errors (lambda () (llm-model-reasoning mid)))))
                          (eff (and (pair? r) (plist-get r 'effort))))
                     (list (or (and (pair? eff) (plist-get eff 'values)) '())
                           (or (and (pair? eff) (plist-get eff 'default)) "")))))))
           (models-for (lambda (cname)
             (let* ((live (and b (equal? cname cur-conn) (buffer-local-value 'agent-models b)))
                    (rem (and (boundp 'llm-models-remembered)
                              (ignore-errors (lambda () (llm-models-remembered cname)))))
                    (entries (cond ((pair? live) live)
                                   ((pair? rem) rem)
                                   (else '())))
                    (decl (or (and (boundp 'connector-models)
                                   (ignore-errors (lambda () (connector-models cname))))
                              '()))
                    (items (append
                             (map (lambda (e)
                                    (if (pair? e)
                                        (let* ((mid (car e))
                                               (lbl (if (and (pair? (cdr e)) (string? (cadr e))) (cadr e) ""))
                                               (ee (entry-eff e))
                                               (ei (if (pair? (car ee)) ee (eff-for cname mid))))
                                          (list 'id mid 'label lbl
                                                'efforts (if (pair? (car ei)) (car ei) '())
                                                'default_effort (if (string? (cadr ei)) (cadr ei) "")))
                                        (let ((ei (eff-for cname e)))
                                          (list 'id e 'label ""
                                                'efforts (if (pair? (car ei)) (car ei) '())
                                                'default_effort (if (string? (cadr ei)) (cadr ei) "")))))
                                  entries)
                             (map (lambda (m)
                                    (let ((ei (eff-for cname m)))
                                      (list 'id m 'label ""
                                            'efforts (if (pair? (car ei)) (car ei) '())
                                            'default_effort (if (string? (cadr ei)) (cadr ei) ""))))
                                  (filter (lambda (m) (not (assoc m entries))) decl)))))
               items)))
           (raw-conns (if (boundp '*agent-connectors*)
                          (filter (lambda (cname)
                                    (let ((conf (and (boundp 'connector-config)
                                                     (ignore-errors (lambda () (connector-config cname))))))
                                      (not (and (pair? conf) (plist-get conf 'hidden)))))
                                  (map car *agent-connectors*))
                          (if (equal? cur-conn "") '() (list cur-conn))))
           (conns (if (and (not (equal? cur-conn "")) (not (member cur-conn raw-conns)))
                      (cons cur-conn raw-conns)
                      raw-conns))
           (conn-rows (map (lambda (cname)
                             (let* ((conf (and (boundp 'connector-config)
                                               (ignore-errors (lambda () (connector-config cname)))))
                                    (ttl (and (pair? conf) (plist-get conf 'title)))
                                    (dsc (and (boundp 'connector-description)
                                              (ignore-errors (lambda () (connector-description cname))))))
                               (list 'name cname
                                     'title (if (string? ttl) ttl "")
                                     'desc (if (string? dsc) dsc "")
                                     'current (equal? cname cur-conn)
                                     'models (models-for cname))))
                           conns))
           (cur-row (find (lambda (c) (equal? (plist-get c 'name) cur-conn)) conn-rows))
           (cur-m (and cur-row (not (equal? cur-model ""))
                       (find (lambda (m) (equal? (plist-get m 'id) cur-model)) (plist-get cur-row 'models))))
           (cur-eff (if (and cur-m (pair? (plist-get cur-m 'efforts)))
                        (list (plist-get cur-m 'efforts) (or (plist-get cur-m 'default_effort) ""))
                        (eff-for cur-conn (if (equal? cur-model "") "default" cur-model))))
           (bundles (if (and (boundp '*llm-bundles*) (boundp 'llm-bundle-name))
                        (filter (lambda (x) (and (pair? x) (string? (llm-bundle-name x)))) *llm-bundles*)
                        '())))
      (list 'id (if b (id-of b) "")
            'title (if b (or (chat-title-of b) b) "")
            'connector cur-conn
            'model cur-model
            'effort cur-effort
            'preset (if (string? cur-preset) cur-preset "")
            'turn_active turn-active
            'efforts (if (pair? (car cur-eff)) (car cur-eff) '())
            'default_effort (if (string? (cadr cur-eff)) (cadr cur-eff) "")
            'connectors conn-rows
            'presets (map (lambda (x)
                            (list 'name (llm-bundle-name x)
                                  'connector (or (llm-bundle-connector x) "")
                                  'model (or (llm-bundle-model x) "default")
                                  'effort (or (llm-bundle-effort x) "default")))
                          bundles)))
  ]]
  local expr = id and lookup(id, core) or ('(let ((b #f)) ' .. core .. ')')
  return rpc.request(compact(group(gid, expr)), response(cb))
end

-- Switch model, effort, backend connector, or saved preset on one verified live chat.
-- Uses Compos's native chat-switch! / llm-bundle-apply! without changing desktop focus.
function M.set_model(gid, id, opts, cb)
  if type(id) ~= 'string' or id == '' then
    return cb('Choose an agent first.')
  end
  if vim.startswith(id, 'archive:') then
    return cb('Restore archived chats in Compos before changing their model.')
  end
  opts = type(opts) == 'table' and opts or {}
  local body
  if type(opts.preset) == 'string' and opts.preset ~= '' then
    body = [[
      (unless (and (boundp 'llm-bundle-named) (boundp 'llm-bundle-apply!))
        (error "Saved LLM presets are unavailable in this Compos version."))
      (let ((bundle (llm-bundle-named ]] .. str(opts.preset) .. [[)))
        (unless bundle (error "Saved preset no longer exists."))
        (llm-bundle-apply! b bundle)
        (append (ack b "preset") (list 'preset ]] .. str(opts.preset) .. [[)))
    ]]
  elseif opts.connector ~= nil or opts.model ~= nil or opts.effort ~= nil then
    local conn_expr = (type(opts.connector) == 'string' and opts.connector ~= '') and str(opts.connector)
      or '#f'
    local model_val = opts.model
    local model_expr
    if model_val == nil and conn_expr == '#f' then
      model_expr = '(or (buffer-local-value \'agent-model b) "")'
    elseif type(model_val) == 'string' and model_val ~= '' and model_val ~= 'default' then
      model_expr = str(model_val)
    else
      model_expr = '""'
    end
    local effort_expr = (type(opts.effort) == 'string' and opts.effort ~= '') and str(opts.effort) or '#f'
    body = [[
      (unless (boundp 'chat-switch!)
        (error "Model switching is unavailable in this Compos version."))
      (let* ((mode (chat-switch! b ]] .. conn_expr .. ' ' .. model_expr .. ' ' .. effort_expr .. [[))
             (cur-preset (or (and (boundp 'llm-config-preset-name)
                                  (ignore-errors (lambda () (llm-config-preset-name b))))
                             "")))
        (append (ack b (if (symbol? mode) (symbol->string mode) "switched"))
                (list 'preset (if (string? cur-preset) cur-preset ""))))
    ]]
  else
    return cb('Specify a model, effort, connector or preset.')
  end
  local expr = lookup(id, [[
    (let* (]] .. ack .. owner_check .. [[ (s (agent-slug-of b)))
      (check-owner b s)
      (when (or (buffer-local-value 'chat-turn-active b)
                (and s (member (agent-status s) '(running starting))))
        (error "Stop the running turn with x before changing the model."))
      ]] .. body .. ')')
  return rpc.request(compact(group(gid, expr)), response(cb))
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
    .. task_owner
    .. scoped_send
    .. [[
    (state (plist-get t 'state))
    (held (task-owner (equal? (plist-get t 'project) "applications"))))
    (cond
      (held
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
              (when (boundp 'compos-nvim-route-draft!) (compos-nvim-route-draft! b brief))
              (with-current-buffer b (lambda ()
                (deliver b (chat-ensure-runtime! b) (string-append "[agent] " brief) #t))))
            (append (ack b "assigned") (list 'task_id id)))))))]]
  return rpc.request(compact(group(gid, tasks.task_expr(task_id, expected_state, expr))), response(cb))
end

return M
