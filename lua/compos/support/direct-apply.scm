;;; A direct application starts at an explicit user dispatch in Neovim.
;;; Page text, a task name, an agent or a previous draft cannot opt in.
(domain! 'browser)
(effects! '(write external execute))
(define *bf-apply-grants* (if (boundp '*bf-apply-grants*) *bf-apply-grants* '()))

(define (bf-apply-record task)
  (let ((entry (assoc task *bf-apply-grants*)))
    (and entry (cadr entry))))
(define (bf-apply-remember! id record)
  (when (and record (or (current-edit-author) (subagent-spawner)))
    (let ((old (bf-apply-record id)))
      (unless (and old (equal? (plist-get old 'phase) "ready")
                   (equal? (bf-worker) (plist-get old 'worker))
                   (equal? record (plist-put (plist-put old 'phase "sending")
                                               'revision (plist-get record 'revision))))
        (error "A worker cannot authorize an application."))))
  (set! *bf-apply-grants* (if record (alist-put *bf-apply-grants* id record)
                              (alist-delete *bf-apply-grants* id))))

(define (bf-apply-digest t)
  (content-hash (string-join
    (map (lambda (k) (or (plist-get t k) "")) '(id title source state status)) "\n")))

;; Only the approved ATS link aliases share an identity. Preserve complete
;; unfamiliar URLs so query parameters never collapse distinct openings.
(define (bf-apply-key url)
  (let* ((u (string-downcase (car (string-split url "#"))))
         (base (strip-trailing-slash (car (string-split u "?"))))
         (gh (re-match "^https://(?:job-)?boards[.]greenhouse[.]io/([a-z0-9_-]+)/jobs/([0-9]+)(?:/apply)?$" base))
         (cb (re-match "^https://www[.]coinbase[.]com/careers/positions/([0-9]+)$" base))
         (embed (re-match? "^https://(?:job-)?boards[.]greenhouse[.]io/embed/job_app$" base))
         (org (and embed (re-match "[?&]for=([a-z0-9_-]+)(&|$)" u)))
         (posting (and embed (re-match "[?&]token=([0-9]+)(&|$)" u))))
    (cond (gh (string-append "gh:" (cadr gh) ":" (caddr gh)))
          (cb (string-append "gh:coinbase:" (cadr cb)))
          ((and org posting) (string-append "gh:" (cadr org) ":" (cadr posting)))
          ((re-match? "^https://jobs[.](lever[.]co|ashbyhq[.]com)/" base)
            (re-replace "/(application|apply)$" base ""))
          (else url))))

(define (bf-apply-duplicate? t)
  (let ((key (bf-apply-key (plist-get t 'source))))
    (find (lambda (row)
      (let ((src (plist-get row 'source)))
        (and (not (equal? (plist-get t 'id) (plist-get row 'id)))
             (equal? (plist-get row 'project) "applications")
             (string? src) (not (equal? src ""))
             (equal? key (bf-apply-key src)))))
      (todo-tasks))))

(define (bf-apply-original id)
  (let ((rows (filter (lambda (r) (equal? (plist-get r 'id) id)) (todo-tasks))))
    (and (= 1 (length rows))
         (not (todo--via-buffer? (plist-get (car rows) 'file)))
         (car rows))))

(define (bf-apply-pending? t)
  (let ((id (plist-get t 'id)))
    (any (lambda (q) (or (equal? id (plist-get q 'id))
                         (member id (or (plist-get q 'todos) '()))))
         (questions-open))))

(define (bf-apply-prior? t)
  (let ((record (string-downcase (string-append (or (plist-get t 'status) "") "\n"
                   (or (plist-get t 'notes) "") "\n" (or (plist-get t 'goal) "") "\n"
                   (string-join (or (plist-get t 'log) '()) "\n")))))
    (any (lambda (phrase) (string-contains? record phrase))
         '("application submitted —" "employer portal confirmed application"
           "reported submitting the application" "record as already submitted" "verified submission receipt"
           "verify submission:" "submission attempted" "do not submit again" "do not reapply"))))

(define (bf-apply-eligible! t digest)
  (unless (and (boundp 'bf-send) (boundp 'bf-worker))
    (error "The background-forms skill is not loaded."))
  (unless (and (not (current-edit-author)) (not (subagent-spawner)))
    (error "Only a direct request from the editor can start an application."))
  (unless (and (equal? (plist-get t 'project) "applications")
               (equal? (plist-get t 'group) (group-resolve-id "Job Applications"))
               (member (plist-get t 'state) '("inbox" "todo" "blocked" "review"))
               (equal? digest (bf-apply-digest t))
               (string-prefix? "https://" (or (plist-get t 'source) "")))
    (error "Job changed or unavailable. Refresh before applying."))
  (when (bf-apply-prior? t) (error "Check the previous application. No repeat submission."))
  (when (bf-apply-duplicate? t) (error "Another task tracks this posting. Resolve it before applying."))
  (when (bf-apply-pending? t) (error "Answer the existing question in the inbox first."))
  (when (bf-apply-record (plist-get t 'id)) (error "An application request already owns this job."))
  #t)

(define (bf-apply-start! t b digest send)
  (bf-apply-eligible! t digest)
  (let* ((id (plist-get t 'id)) (cid (buffer-local-value 'chat-id b))
         (slug (agent-slug-of b)) (old (plist-get t 'assignee))
         (g (plist-get t 'group)) (issued #f))
    (unless (and (string? cid) (string? slug) (equal? (chat-runtime-slug b) slug)
                 (equal? b (agent-buf slug)) (equal? g (buffer-group b))
                 (equal? (buffer-find (list 'chat-ids (list cid))) (list b))
                 (or (not old) (equal? old "") (equal? old cid))
                 (not (buffer-local-value 'chat-turn-active b)) (not (pair? (chat-queued-for b)))
                 (not (any (lambda (e) (equal? (plist-get (cadr e) 'worker) slug)) *bf-apply-grants*))
                 (not (memq (agent-status slug) '(running needs_attention dead))))
      (error "The original worker is unavailable or busy. No new application started."))
    (todo-update id (list 'by "Neovim" 'state "doing" 'assignee cid
       'status "Applying to the selected job. Waiting for a verified employer receipt."
       'log "Direct application requested from the job board"))
    (bf-apply-remember! id (list 'chat cid 'worker slug 'group g 'title (plist-get t 'title)
                          'source (plist-get t 'source) 'phase "ready"))
    (unwind-protect
      (lambda ()
        (let ((r (send)))
          (set! issued (if (member r '(sent queued)) #t #f))
          (unless issued (error "The agent did not accept the application request."))
          r))
      (lambda ()
        (unless issued
          (bf-apply-remember! id #f)
          (todo-update id (list 'by "Neovim" 'state "blocked"
             'status "Blocked: The agent did not acknowledge the request. Next: Check the original chat before trying again.")))))))

(define (bf-apply-owner? t grant worker source)
  (and t grant (not (equal? worker ""))
       (equal? (plist-get t 'project) "applications")
       (equal? (plist-get t 'group) (plist-get grant 'group))
       (equal? (plist-get t 'group) (group-resolve-id "Job Applications"))
       (equal? (plist-get t 'title) (plist-get grant 'title))
       (equal? (plist-get t 'source) source) (equal? source (plist-get grant 'source))
       (equal? worker (plist-get grant 'worker))
       (equal? (plist-get t 'assignee) (plist-get grant 'chat))
       (let* ((cid (plist-get grant 'chat)) (b (chat-buffer cid)))
         (and b (buffer-exists? b) (equal? (buffer-group b) (plist-get grant 'group))
              (equal? (buffer-find (list 'chat-ids (list cid))) (list b))
              (equal? worker (agent-slug-of b)) (equal? (chat-runtime-slug b) worker)
              (not (eq? (agent-status worker) 'dead))
              (equal? b (agent-buf worker))))))

(define (bf-apply-ready? t grant worker source)
  (and (bf-apply-owner? t grant worker source)
       (member (plist-get t 'state) '("doing" "todo"))
       (not (bf-apply-prior? t)) (not (bf-apply-duplicate? t)) (not (bf-apply-pending? t)) #t))

;; Only the private driver calls this while dispatch is in flight. Do not
;; hold the todo lock while the Firefox subprocess calls back into Compos.
(define (bf-apply-bound? id worker source)
  (with-todo-lock (lambda ()
    (let ((t (bf-apply-original id)) (grant (bf-apply-record id)))
      (and grant (equal? "sending" (plist-get grant 'phase))
           (bf-apply-ready? t grant worker source)
           (equal? (content-hash (todo--render t)) (plist-get grant 'revision)) #t)))))

(define (background-forms-direct? id)
  (let* ((t (bf-apply-original id)) (grant (bf-apply-record id)))
    (and grant (equal? "ready" (plist-get grant 'phase))
         (bf-apply-ready? t grant (bf-worker) (plist-get grant 'source)) #t)))

(define (bf-apply-claim! id worker)
  (with-todo-lock (lambda ()
    (let ((t (bf-apply-original id)) (grant (bf-apply-record id)))
      (and grant (equal? "ready" (plist-get grant 'phase))
           (bf-apply-ready? t grant worker (plist-get grant 'source))
           (let ((active (plist-put (plist-put grant 'phase "sending")
                                    'revision (content-hash (todo--render t)))))
             (bf-apply-remember! id active)
             active))))))

(define (bf-apply-blocked? r)
  (and (equal? (plist-get r 'status) "blocked")
       (todo--has-key? r 'attempted) (eq? (plist-get r 'attempted) #f)
       (todo--has-key? r 'retry) (eq? (plist-get r 'retry) #f)
       (string? (plist-get r 'reason))
       (not (member (plist-get r 'reason) '("submission_pending" "submission_unconfirmed")))))

(define (bf-apply-confirmed? r)
  (and (todo--has-key? r 'retry) (eq? (plist-get r 'retry) #f) (equal? "confirmed" (plist-get r 'status)) (eq? #t (plist-get r 'attempted))
       (member (plist-get r 'evidence)
         '("application_received" "application_submitted" "thanks_for_applying")) #t))

(define (bf-apply-finish! id grant worker r)
  (with-todo-lock (lambda ()
    (let* ((t (bf-apply-original id)) (active (bf-apply-record id))
           (source (plist-get grant 'source))
           (safe (and (equal? active grant) (bf-apply-owner? t grant worker source)
                      (equal? (content-hash (todo--render t)) (plist-get grant 'revision))))
           (reason (plist-get r 'reason))
           (blocked (bf-apply-blocked? r)))
      (when (equal? active grant) (bf-apply-remember! id #f))
      (and safe
        (begin
          (cond
            ((bf-apply-confirmed? r)
             (todo-update id (list 'state "done" 'by worker
                 'status "Submitted. The employer confirmed receipt."
                 'note (string-append "Application submitted — Employer portal confirmed application received. "
                                     (format-time (current-time) "%Y-%m-%d %H:%M %Z"))
                 'log "Verified submission receipt")))
            (blocked
             (todo-update id (list 'state "blocked" 'by worker
               'status (string-append "Blocked: No submission was made. "
                 (if (and (string? reason) (re-match? "^[a-z_]{1,56}$" reason))
                     (string-replace reason "_" " ") "Form verification failed")
                 ". Next: Check the original form and current answers before continuing."))))
            (else
             (todo-update id (list 'state "review" 'by worker
               'status "Verify submission: A submission may have been sent. Next: Check for an employer receipt. Do not submit again."))))
          #t))))))

(define (background-forms-submit! session id answers)
  (let ((worker (bf-worker)) (dir (expand-path "~/.compos/private/background-forms")))
    (cond
      ((not (browser--tool-allowed?)) (bf-stop "browser_policy" "Browser permissions unavailable."))
      ((not (and (string? session) (string? id) (string? answers) (pair? (json-parse answers))))
       (bf-stop "invalid_request" "Use the verified session, task and expected answers."))
      ((not (and (file-directory? dir) (equal? (car (file-stat dir)) "drwx------")))
       (bf-stop "storage" "Check the private form directory."))
      (else
       (let ((grant (bf-apply-claim! id worker)))
         (if (not grant)
             (bf-stop "not_authorized" "No matching active Apply request for this job and worker.")
             (let* ((result (ignore-errors (lambda ()
                       (json-parse (bf-send worker (list "submit" session id (plist-get grant 'source)) answers dir)))))
                    (r (if (and (pair? result)
                                (or (bf-apply-confirmed? result)
                                    (bf-apply-blocked? result)))
                         result '(status "uncertain" reason "submission_unconfirmed" attempted #t retry #f)))
                    (saved (ignore-errors (lambda () (bf-apply-finish! id grant worker r)))))
               (json-encode (plist-put r 'boardUpdated (if saved #t #f))))))))))

(define (bf-apply-stop! slug)
  (when (string? slug)
    (with-todo-lock (lambda ()
      (for-each (lambda (e)
        (when (equal? (plist-get (cadr e) 'worker) slug)
          (bf-apply-remember! (car e) #f))) *bf-apply-grants*)))))

;; A filed or direct user question can resume this request. A different job,
;; transfer, technical stop, expiry of the runtime or closed task cannot.
(define (bf-apply-changed! id props)
  (when (bf-apply-record id)
    (with-todo-lock (lambda ()
      (let ((t (bf-apply-original id)) (grant (bf-apply-record id)))
        (when (and grant
               (not (and t (equal? (plist-get t 'group) (plist-get grant 'group))
                         (equal? (plist-get t 'project) "applications")
                         (equal? (plist-get t 'assignee) (plist-get grant 'chat))
                         (equal? (plist-get t 'source) (plist-get grant 'source))
                         (equal? (plist-get t 'title) (plist-get grant 'title))
                         (or (member (plist-get t 'state) '("doing" "todo")) (questions--blocked? t)))))
          (bf-apply-remember! id #f)))))))

(define (bf-apply-event! slug e)
  (when (and (pair? *bf-apply-grants*)
         (or (eq? (plist-get e 'type) 'dead)
             (and (eq? (plist-get e 'type) 'turn-end)
                  (member (plist-get e 'stop-reason) '(cancelled "cancelled" "canceled" "aborted" "error" "failed" interrupted "interrupted")))))
    (bf-apply-stop! slug)))
(advice-add! 'todo-update 'after 'bf-apply-state 'bf-apply-changed!)
(advice-add! 'agent-handle-event 'after 'bf-apply-state 'bf-apply-event!)
(public! 'background-forms-direct? "(background-forms-direct? TASK-ID) — is this chat authorized for the selected application?")
(public! 'background-forms-submit! "(background-forms-submit! SESSION TASK-ID ANSWERS-JSON) — verify all entries and attempt the selected application once. No retries.")
