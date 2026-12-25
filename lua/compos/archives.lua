-- Archive paths always come from Compos. Never turn a client-supplied ID
-- into a file name. Even the quiet restore path must stay in the group.
local rpc = require('compos.rpc')
local str = rpc.str
local M = {}

local paths = [[
  (arch-id (lambda (p) (string-append "archive:" (file-name-nondirectory p))))
  (root (string-append (file-realpath (group-home-dir g)) "/chats/"))
  (safe? (lambda (p)
    (let ((stat (local-file-stat p)))
      (and stat (equal? "regular" (car stat))
           (equal? (file-realpath p) (string-append root (file-name-nondirectory p)))))))
  (closed (lambda () (filter safe? (chats-archived-rows (length (chat-log-files-newest)) g))))
]]

-- Compos orders logs by descending mtime and ascending path. A keyset
-- survives both new arrivals and an intervening reopen of the last row.
function M.list(after)
  local page = '(closed)'
  if after then
    page = [[(filter (lambda (p)
      (let ((time (file-mtime p)))
        (and (number? time) (or (< time ]] .. rpc.num(after.time) .. [[)
            (and (= time ]] .. rpc.num(after.time) .. [[)
                 (string<? ]] .. str(after.id) .. [[ (arch-id p))))))) (closed))]]
  end
  return paths
    .. '(candidates '
    .. page
    .. [[)
  (page (list-head candidates (min 60 (length candidates))))
  (last (and (> (length candidates) 60) (nth 59 page))))
  (list 'rows (append (map describe members)
                (map (lambda (p)
                  (list 'id (arch-id p) 'group g 'title (chats-archived-title p) 'state "archived"))
                  page))
        'next (and last (list 'group g 'time (file-mtime last) 'id (arch-id last)))))]]
end

local function resolve(id, candidates)
  return paths
    .. '(p (find (lambda (path) (equal? (arch-id path) '
    .. str(id)
    .. ')) '
    .. candidates
    .. [[))
  (archive (and p (safe? p) (chats-archived-header p)))
  (header (if archive (car archive) (error "Archive moved or reopened. Refresh the chat list.")))
  (slug (and header (plist-get header 'slug)))
  (original (and (string? slug) (re-match? "^chat-[0-9]+-[0-9]+$" slug)
                 (string-replace slug "-" ":")))
]]
end

function M.read(id)
  return resolve(id, '(closed)')
    .. [[
  (body (cadr archive))
  (text (substring-bytes body 0 (or (chat-file-record-at body) (string-byte-length body)))))
  (append
    (list 'id (arch-id p) 'group g 'title (or (plist-get header 'title) (file-name-nondirectory p))
          'state "archived" 'original_id original 'connector (plist-get header 'connector)
          'model (plist-get header 'model) 'effort (plist-get header 'effort) 'task_id (task-id original)
          'summary (plist-get header 'summary) 'cwd (plist-get header 'directory))
    (portable text)))]]
end

-- Serialize concurrent restores, and look across *all* workspaces, including
-- sleeping buffers. A reset can keep the chat ID but start a different log.
-- Never claim that conversation, a foreign slug, or a reused buffer name.
-- Like native chat-restore, apply the saved title before returning. Otherwise
-- chat-file-retitle-later! can rename the buffer during the first agent revive.
function M.resume(id, original)
  return [[(with-scheme-lock 'compos-nvim-resume (lambda () (let* (]]
    .. resolve(id, '(chat-log-files-in (string-append (group-home-dir g) "/chats"))')
    .. '(expected '
    .. str(original)
    .. [[)
    (log (substring (file-name-nondirectory p) 0 (- (string-length (file-name-nondirectory p)) 5)))
    (owners (lambda ()
      (map car (filter (lambda (r)
        (or (equal? expected (nth 1 r)) (equal? slug (nth 2 r)) (equal? log (nth 3 r))))
        (buffer-read-many (buffer-find) '() '(chat-id agent-slug chat-log-id))))))
    (verified? (lambda (b)
      (let ((runtime (agent-info slug)) (saved (agent-slug-of b)))
        (and (chat-buffer? b) (equal? g (buffer-group b))
             (equal? expected (buffer-local-value 'chat-id b))
             (equal? log (buffer-local-value 'chat-log-id b))
             (or (not saved) (equal? slug saved))
             (or (not runtime) (equal? b (plist-get runtime 'buffer)))))))
    (restored (lambda (b)
      (unless (and b (verified? b) (equal? (owners) (list b)))
        (error "Could not verify the restored chat. Check Compos."))
      b))
    (matches (owners)))
    (unless (equal? original expected)
      (error "Archive identity changed. Reopen the archive first."))
    (if (pair? matches)
        (unless (and (null? (cdr matches)) (verified? (car matches)))
          (error "Archive owner or workspace changed. Check the original chat in Compos."))
        (begin
          (unless (and (not (agent-info slug)) (not (buffer-known? p)) (member p (closed)))
            (error "Archive already in use. Refresh the chat list."))
          (let* ((b (restored (visit-quietly p g)))
                 (title (buffer-local-value 'chat-title b)))
            (buffer-promote!
              (if (and (string? title) (not (equal? (string-trim title) "")))
                  (restored (or (chat-title b title) b))
                  b)))))
    (list 'id expected 'group g 'reused (pair? matches)))))]]
end

return M
