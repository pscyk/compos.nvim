;; Loaded only when the Mac user installs the optional inbox indicator.
;; Observe the daemon itself, even when no editor window is connected.
(define compos-inbox-directory (string-append (compos-home) "/inbox"))
(define compos-inbox-file (string-append compos-inbox-directory "/attention.json"))
(define compos-inbox-helper (string-append compos-inbox-directory "/indicator"))
(define compos-inbox-rows
  (let ((r (eval-string-safe (read-file (string-append compos-inbox-directory "/inbox.scm")))))
    (unless (and (eq? (car r) 'ok) (procedure? (cadr r))) (error "Invalid Compos inbox reader"))
    (cadr r)))
(define *compos-inbox-keys* (if (boundp '*compos-inbox-keys*) *compos-inbox-keys* '()))
(define *compos-inbox-revision* (if (boundp '*compos-inbox-revision*) *compos-inbox-revision* "none"))
(define *compos-inbox-pending* #f)
(define *compos-inbox-synced* #f)

;; Every inbox action must have a unique destination. Compos creates IDs
;; under the todo lock, but two tasks in one second can draw the same suffix.
;; Keep the first ID and use the same disambiguation as native questions.
(define (compos-inbox-unique-id original)
  (let* ((id (original)) (all (todo-tasks)))
    (let loop ((candidate id) (n 2))
      (if (find (lambda (t) (equal? (plist-get t 'id) candidate)) all)
          (loop (string-append id "-" (number->string n)) (+ n 1))
          candidate))))

(when (boundp 'todo--new-id)
  (advice-add! 'todo--new-id 'around 'compos-inbox-id 'compos-inbox-unique-id))

(define (compos-inbox-key row)
  (list (plist-get row 'group) (plist-get row 'kind) (plist-get row 'id) (plist-get row 'revision)))

(define (compos-inbox-publish! items)
  (let* ((actionable (filter (lambda (r) (member (plist-get r 'kind) '("question" "permission" "live" "review"))) items))
         (count (lambda (kind)
           (length (filter (lambda (r) (equal? (plist-get r 'kind) kind)) actionable))))
         (keys (map compos-inbox-key actionable))
         (added (any (lambda (k) (not (member k *compos-inbox-keys*))) keys))
         (revision (if added (content-hash (value->string keys)) *compos-inbox-revision*))
         (packet (json-encode (list 'questions (+ (count "question") (count "live"))
                                    'permissions (count "permission") 'reviews (count "review")
                                    'revision revision))))
    ;; Ignore reordering. Removing a request updates the badge silently.
    (unless (and *compos-inbox-synced* (not added) (= (length keys) (length *compos-inbox-keys*))
                 (file-exists? compos-inbox-file))
      (write-private-file! compos-inbox-file packet)
      (set! *compos-inbox-synced* #t)
      (set! *compos-inbox-keys* keys)
      (set! *compos-inbox-revision* revision)
      (when added
        ;; Only fixed local paths enter the command. The display process holds
        ;; an exclusive lock, so a concurrent launch does not create two trays.
        (let ((ack (shell-command->string
                     (string-append (sh-quote compos-inbox-helper) " --launch " (sh-quote compos-inbox-file))
                     compos-inbox-directory)))
          (unless (equal? (string-trim ack) "started")
            (notify! "inbox" "Compos needs your input"
              "The Mac indicator could not start. Open :ComposInbox or M-x questions."
              '(sticky #t command "questions"))))))
    #t))

(define (compos-inbox-refresh! unused)
  (set! *compos-inbox-pending* #f)
  (report-errors "Compos inbox"
    (lambda () (compos-inbox-publish! (compos-inbox-rows (todo-tasks) (questions-open))))))

;; Coalesce a burst of related task and permission changes without postponing
;; delivery indefinitely when a different agent streams continuously.
(define (compos-inbox-changed! &rest ignored)
  (unless *compos-inbox-pending*
    (set! *compos-inbox-pending* #t)
    (debounce! "compos-inbox-refresh" 150 compos-inbox-refresh! #f)))

(define (compos-inbox-event! slug event)
  (when (memq (plist-get event 'type)
              '(question question-answer permission permission-timeout status turn-end turn-settled dead))
    (compos-inbox-changed!)))

(for-each (lambda (fn)
  (when (boundp fn)
    (advice-add! fn 'after 'compos-inbox 'compos-inbox-changed!)))
  '(todo-update todo-create questions--redraw! agents-goal-notify! questions-chat-resumed!))
(advice-add! 'agent-handle-event 'after 'compos-inbox 'compos-inbox-event!)
(compos-inbox-changed!)
