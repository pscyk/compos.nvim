-- An editable Neovim buffer is the document. Its companion is a real,
-- recoverable Compos chat. The desktop's 'inline relation would route asks
-- to its minibuffer and llm-inline-answer! can select an answer itself.
-- Keep normal chat permissions and stream the same assistant chunks here.
local rpc = require('compos.rpc')
local chats = require('compos.chats')
local str = rpc.str
local M = {}

local function valid(handle)
  return type(handle) == 'table'
    and type(handle.gid) == 'string'
    and vim.startswith(handle.gid, 'grp:')
    and type(handle.id) == 'string'
    and vim.startswith(handle.id, 'chat:')
    and type(handle.token) == 'string'
    and #handle.token == 32
    and handle.token:match('^%x+$')
    and type(handle.turn) == 'number'
    and handle.turn > 0
    and handle.turn % 1 == 0
    and handle.turn < 2 ^ 53
    and type(handle.root) == 'string'
    and vim.startswith(handle.root, '/')
end

-- The RPC endpoint accepts a single bounded line. All external values go
-- through rpc.str/rpc.num, including titles, paths, handles and prompt text.
local function request(expr, cb, group)
  -- Each socket has a separate execution lane. Serialise mutations for
  -- this group so simultaneous requests cannot claim the same next turn.
  if group then
    expr = '(with-scheme-lock ' .. str('compos.nvim/inline/' .. group) .. ' (lambda () ' .. expr .. '))'
  end
  expr = expr:gsub('\n[ \t]*', ' ')
  return rpc.request(expr, function(err, reply)
    if err then
      return cb(err)
    end
    if not valid(reply) or type(reply.text) ~= 'string' or type(reply.state) ~= 'string' then
      return cb('Unknown inline response. Check the conversation in Compos.')
    end
    for key, value in pairs(reply) do
      if value == false then
        reply[key] = nil
      end
    end
    cb(nil, reply)
  end)
end

-- Recheck the reviewed root on the daemon in the same request as delivery.
-- The group directory can have changed since Neovim displayed the prompt.
local function scope(gid, root, token)
  return '(let* ((g '
    .. str(gid)
    .. ') (root '
    .. str(root)
    .. ') (key '
    .. str('nvim-inline:' .. token)
    .. [[)
    (group (or (group-record-by-id g) (error "Inline workspace no longer exists.")))
    (matches-root? (lambda (p) (and (string? p) (file-directory? p) (equal? root (file-realpath p)))))
    (check (unless (or (matches-root? (or (group-setting g 'cwd) (group-record-origin group)))
                       (matches-root? (group-home-dir g)))
             (error "Inline workspace folder changed. Review the request again.")))
  ]]
end

-- Every operation checks the live buffer, the managed companion key, the
-- runtime owner and the specific native user turn. A send from the desktop
-- must never replace the result at an old Neovim anchor or be cancelled by it.
local function owner(h)
  return '(id '
    .. str(h.id)
    .. ') (turn '
    .. rpc.num(h.turn)
    .. [[)
    (hits (buffer-find (list 'chat-ids (list id))))
    (b (and (= (length hits) 1) (car hits)))
    (slug (and b (agent-slug-of b)))
    (info (and slug (agent-info slug)))
    (status (and info (plist-get info 'status)))
    (blocks (and b (agent-blocks b)))
    (users (and blocks (filter (lambda (row) (equal? "user" (nth 2 row))) blocks)))
    (started (and users (= turn (length users))))
    (ended (and b (buffer-local-value 'nvim-inline-end b)))
    (verified
      (unless
        (and b (buffer-exists? b) (chat-buffer? b)
             (equal? g (buffer-group b)) (equal? id (buffer-local-value 'chat-id b))
             (equal? key (buffer-local-value 'chat-for-key b))
             (not (buffer-relation b 'inline))
             (matches-root? (buffer-local-value 'chat-directory b))
             info (equal? slug (chat-runtime-slug b))
             (equal? b (plist-get info 'buffer)) (equal? b (agent-buf slug))
             (equal? turn (buffer-local-value 'nvim-inline-turn b))
             (if started
               (equal? (content-hash (nth 3 (car users))) (buffer-local-value 'nvim-inline-prompt b))
               (= (- turn 1) (length users))))
        (error "Inline chat or turn changed. Check its original conversation in Compos.")))
  ]]
end

local function result(h)
  return [[
    (list 'id id 'gid g 'token ]] .. str(h.token) .. [[ 'turn ]] .. rpc.num(h.turn) .. [[ 'root root
          'title (or (chat-title-of b) b)
          'model (buffer-local-value 'agent-model b)
          'connector (buffer-local-value 'agent-connector b) 'effort (buffer-local-value 'agent-effort b)
  ]]
end

local function create(source)
  local title = 'Inline · ' .. vim.fn.strcharpart(vim.fs.basename(source), 0, 70)
  return '(title '
    .. str(title)
    .. [[)
    (chat (group-chat-make! g))
    (b (or (chat-title chat title) chat))
    (id (chat-stable-id! b))
    (dir (group-cwd-slash root))
    (init (begin
      (unless (and (equal? g (buffer-group b)) (not (agent-info (chat-runtime-slug b))))
        (error "Unexpected owner for inline chat. Check Compos."))
      (buffer-set-local! b 'default-directory dir)
      (buffer-set-local! b 'chat-directory dir)
      (chat-quiet! b #t)
      (chat-for! key b g)
      (when (boundp 'compos-nvim-route-draft!) (compos-nvim-route-draft! b text))))
    (slug (chat-ensure-runtime! b))
  ]]
end

-- An idle runtime can still have a queued batch to render. Arm the daemon's
-- post-render callback before delivery. Its only captured values are the
-- session and companion key. It removes itself on completion or dispatch
-- failure. No command, input handler, preset or permission policy changes.
local watch = [[
  (watch (lambda (owner key)
    (let ((hook (list 'agent-turn-end key)))
      (add-hook! hook
        (lambda (slug reason ok)
          (when (equal? owner slug)
            (remove-hook! hook #f)
            (let ((target (agent-buf slug)))
              (when (and (string? target) (buffer-exists? target)
                       (equal? key (buffer-local-value 'chat-for-key target)))
                (buffer-set-local! target 'nvim-inline-end reason))))))
      hook)))
]]

local resume = [[
    (ready (unless (and started ended (agent-turn-end-normal? ended) (not (equal? ended "max_tokens"))
                     (memq status '(idle api))
                     (= (plist-get info 'queued) 0)
                     (not (buffer-local-value 'chat-turn-active b))
                     (not (eq? (plist-get (chat-state b) 'state) 'blocked))
                     (equal? "" (chat-input-text b))
                     (not (pair? (buffer-local-value 'chat-pending-images b))))
              (error "Inline chat is busy, blocked or has an unsent draft. Check Compos first.")))
]]

function M.start(gid, prompt, previous, cb, opts)
  opts = opts or {}
  if
    type(gid) ~= 'string'
    or not vim.startswith(gid, 'grp:')
    or type(opts.root) ~= 'string'
    or not vim.startswith(opts.root, '/')
    or vim.uv.fs_realpath(opts.root) ~= opts.root
  then
    return cb('Choose a valid Compos workspace folder before sending.')
  end
  if type(prompt) ~= 'string' or vim.trim(prompt) == '' or prompt:find('%z') then
    return cb('Enter a message first.')
  end
  if previous and (not valid(previous) or gid ~= previous.gid or opts.root ~= previous.root) then
    return cb('Inline workspace changed. Review the conversation in Compos.')
  end
  local source = type(opts.source) == 'string' and opts.source:gsub('%c', '') or ''
  local h = {
    token = previous and previous.token or vim.fn.sha256(vim.base64.encode(vim.uv.random(18))):sub(1, 32),
    turn = previous and previous.turn + 1 or 1,
  }
  local expr = scope(gid, opts.root, h.token)
    .. watch
    .. '(text '
    .. str(prompt)
    .. [[)
    (safe (when (agent-wake-source text) (error "Quote the Compos event prefix before sending.")))
    ]]
    .. (previous and (owner(previous) .. resume) or create(source ~= '' and source or 'buffer'))
    .. chats.scoped_send
    .. [[)
      (unless (and (equal? b (agent-buf slug)) (equal? g (buffer-group b)))
        (error "Inline chat owner changed before delivery."))
      (buffer-set-local! b 'nvim-inline-turn ]]
    .. rpc.num(h.turn)
    .. [[)
      (buffer-set-local! b 'nvim-inline-prompt (content-hash text))
      (buffer-set-local! b 'nvim-inline-end #f)
      (let ((hook (watch slug key)) (sent #f))
        (unwind-protect
          (lambda () (set! sent (with-current-buffer b (lambda () (deliver b slug text #t)))))
          (lambda () (unless (memq sent '(sent queued)) (remove-hook! hook #f))))
        (unless (memq sent '(sent queued)) (error "Inline delivery uncertain. Check the chat before retrying."))
        ]]
    .. result(h)
    .. [[ 'state "working" 'text ""))) ]]
  return request(expr, cb, gid)
end

function M.poll(h, cb)
  if not valid(h) then
    return cb('Invalid inline chat handle.')
  end
  -- The runtime enters needs_attention before the chat displays the card.
  -- Wait for the matching live block. A filed question needs no such block.
  local expr = scope(h.gid, h.root, h.token)
    .. owner(h)
    .. [[
    (row (chat-state b))
    (asked (plist-get info 'question))
    (perm (plist-get info 'permission))
    (blocked
      (and started (eq? (plist-get row 'state) 'blocked)
        (or (and ended (not (eq? status 'needs_attention)))
            (find (lambda (x)
              (or (and perm (equal? "permission" (nth 2 x)) (equal? (nth 3 x) (plist-get perm 'title)))
                  (and asked (equal? "question" (nth 2 x)) (equal? (nth 3 x) (plist-get asked 'id)))))
              blocks))))

    (failed (or (eq? status 'dead) (and ended (not (agent-turn-end-normal? ended)))
                (and started (buffer-local-value 'agent-turn-error b))))
    (working (or (not ended) (memq status '(running starting needs_attention)) (buffer-local-value 'chat-turn-active b)))
    (live (and started (buffer-local-value 'agent-turn-text b)))
    (answer (cond ((not started) "") ((string? live) live)
      (else (string-join (map chat-turn-display
        (filter (lambda (r) (equal? (plist-get r 'role) "assistant"))
                (chat-summary--last-turns b))) ""))))
    (n (string-length answer))
    (state (cond ((member ended '("cancelled" "canceled" "aborted")) "cancelled")
                 (blocked "blocked") (failed "failed") (working "working") ((= n 0) "failed")
                 (else "complete"))))
    ]]
    .. result(h)
    .. [[ 'state state 'text (substring answer 0 (min n 65536)) 'truncated (or (equal? ended "max_tokens") (> n 65536))
          'kind (and blocked (symbol->string (or (plist-get row 'kind) 'question)))
          'message (and blocked (plist-get row 'msg))
          'error (and (equal? state "failed")
            (if failed "Inline agent failed. Check its chat in Compos." "The agent returned no text."))))
  ]]
  return request(expr, cb)
end

function M.cancel(h, cb)
  if not valid(h) then
    return cb('Invalid inline chat handle.')
  end
  -- A new turn can already be running before its first user block is
  -- visible. Its reservation is authoritative until that block lands.
  -- Compos cancels the whole pending run list, so preserve other sends.
  local expr = scope(h.gid, h.root, h.token)
    .. owner(h)
    .. [[
    (queued (plist-get info 'queued)))
    (unless (and (memq status '(running starting needs_attention))
                 (not ended)
                 (or (= queued 0) (and (not started) (eq? status 'starting) (= queued 1))))
      (error "Turn ended or other messages are queued. Check the original chat in Compos."))
    (llm-session-cancel! slug)
    (remove-hook! (list 'agent-turn-end key) #f)
    (buffer-set-local! b 'nvim-inline-end "cancelled")
    ]]
    .. result(h)
    .. [[ 'state "cancelled" 'text ""))
  ]]
  return request(expr, cb, h.gid)
end

return M
