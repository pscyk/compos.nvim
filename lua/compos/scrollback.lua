local rpc = require('compos.rpc')
local M = {}

-- Portable archives and sleeping chats expose text only. Keep a character
-- boundary, so a multi-byte message can straddle any number of pages.
function M.portable(cursor)
  local stop = cursor and rpc.num(cursor.offset) or 'n'
  local validate = cursor
      and [[(unless (and (<= stop n) (equal? (content-hash (substring s 0 stop)) ]] .. rpc.str(cursor.stamp) .. [[)) (error "Transcript changed. Read the latest page again."))]]
    or ''
  return [[
  (portable (lambda (s)
    (let* ((n (string-length s)) (stop ]] .. stop .. [[) (start (max 0 (- stop 48000))))
      ]] .. validate .. [[
      (list 'text (substring s start stop) 'truncated (> start 0) 'bytes (string-byte-length s)
            'cursor (and (> start 0)
                        (list 'offset start 'stamp (content-hash (substring s 0 start))))))))
]]
end

-- Blocks arrive newest first. Count from the oldest end and retain the
-- overlap boundary for parallel tools. A cut inside a block is measured in
-- characters of the visible string, including a saved user message whose
-- rendered byte range may contain decorations. No cursor contains text.
function M.live(cursor)
  if cursor and cursor.offset then
    return M.portable(cursor) .. [[
      (result (portable (or (chat-flatten b) "")))) (append row result))]]
  end
  local start = '(bs all) (edge end) (clip #f)'
  local fallback = '(portable (or (chat-flatten b) ""))'
  local bindings = M.portable()
  if cursor then
    fallback = '(error "Chat changed. Read the latest page again.")'
    start = ('(bs (resume all body end)) (edge %s) (clip %s)'):format(
      rpc.num(cursor.edge),
      cursor.clip and rpc.num(cursor.clip) or '#f'
    )
    bindings = [[
      (resume (lambda (all body end)
        (let ((n ]] .. rpc.num(cursor.depth) .. [[) (edge ]] .. rpc.num(cursor.edge) .. [[))
          (unless (and (<= n (length all)) (<= edge end)
                       (equal? (content-hash (substring-bytes body 0 edge)) ]] .. rpc.str(cursor.stamp) .. [[))
            (error "Transcript changed. Read the latest page again."))
          (list-tail all (- (length all) n)))))
]]
  end
  -- Only explicit message ranges leave the daemon. Never send the wire
  -- record, raw tool bytes, or a live buffer's unsent input.
  return bindings
    .. [[
  (page (lambda (body end blk pnd)
    (let* ((all (if (and (number? pnd) (<= 0 pnd) (< pnd end))
                    (cons (list pnd end "prose") blk) blk))
           (fin (lambda (out bs edge clip)
             (list 'parts out 'truncated (pair? bs)
                   'cursor (and (pair? bs)
                     (list 'depth (length bs) 'edge edge 'clip clip
                           'stamp (content-hash (substring-bytes body 0 edge))))))))
      (let loop (]]
    .. start
    .. [[ (left 48000) (sl 400) (out '()))
        (if (or (null? bs) (<= left 0) (<= sl 0))
            (fin out bs edge #f)
            (let* ((x (car bs)) (a (car x)) (z (cadr x)) (k (nth 2 x)) (lx (length x))
                   (tool (equal? k "tool"))
                   (img (equal? k "image"))
                   (say (member k '("user" "queued" "prose" "thought" "meta" "plan" "question"
                                    "filed-question" "status" "eval")))
                   (user (member k '("user" "queued")))
                   (saved (and user (> lx 3) (string? (nth 3 x)) (nth 3 x)))
                   (valid (and (<= 0 a) (<= a z) (<= z end) (or saved tool img (<= z edge)
                      (and clip (equal? k "prose") (< a edge))))))
              (if (not (and valid (or tool say img)))
                  (loop (cdr bs) (if valid (min edge a) edge) #f left (- sl 1) out)
                  (let* ((s (cond (tool (or (nth 4 x) "Tool"))
                                  (img (or (and (> lx 3) (string? (nth 3 x)) (nth 3 x)) ""))
                                  (saved saved)
                                  (else (substring-bytes body a (min z edge)))))
                         (n (or clip (string-length s)))
                         (cut (if (or tool img) 0 (max 0 (- n left))))
                         (part (cond
                                (tool (list k (substring s 0 (min n 180)) (nth 3 x)
                                           (nth 6 x) (and (> lx 8) (nth 8 x))))
                                (img (list k s (and (> lx 4) (string? (nth 4 x)) (nth 4 x)) a))
                                (user (list k (substring s cut n) (agent-wake-source s) a))
                                (else (list k (substring s cut n) a))))
                         (next (cons part out)))
                    (if (> cut 0)
                        (fin next bs edge cut)
                        (loop (cdr bs) (min a edge) #f (- left (if (or tool img) (min n 180) n)) (- sl 1) next))))))))))
  (result (let snap ((rem 3))
    (if (and (> rem 0) (buffer-exists? b))
        (let* ((ver (buffer-version b)) (end (chat-input-start b))
               (blk (agent-blocks b)) (pnd (buffer-local-value 'agent-prose-from b))
               (body (buffer-text b)))
          (if (and (= ver (buffer-version b)) (<= 0 end) (<= end (string-byte-length body)))
              (append (page body end blk pnd) (list 'bytes end))
              (snap (- rem 1))))
        ]]
    .. fallback
    .. [[))))
  (append row result
    (list 'cwd (buffer-directory b) 'turns (chat-turn-count b)
          'summary (chats-summary b)
          'default_model (plist-get (llm-chat-bundle g) 'model))))]]
end

function M.text(parts)
  local text = {}
  for _, part in ipairs(parts) do
    text[#text + 1] = part[2]
  end
  return table.concat(text, '\n')
end

function M.prepend(chat, older)
  if older.id ~= chat.id or older.group ~= chat.group or older.original_id ~= chat.original_id then
    return nil, 'Chat identity changed. Read the latest page again.'
  end
  if chat.parts and older.parts then
    local parts = older.parts
    if chat.cursor.clip then
      local left, right = parts[#parts], chat.parts[1]
      if not left or not right or left[1] ~= right[1] or left[#left] ~= right[#right] then
        return nil, 'Message changed. Read the latest page again.'
      end
      left[2] = left[2] .. right[2]
    end
    vim.list_extend(parts, chat.parts, chat.cursor.clip and 2 or 1)
    chat.parts = parts
    chat.text = M.text(parts)
  elseif not chat.parts and not older.parts then
    chat.text = older.text .. chat.text
  else
    return nil, 'Transcript changed. Read the latest page again.'
  end
  chat.history, chat.cursor, chat.truncated = true, older.cursor, older.truncated
  return true
end

return M
