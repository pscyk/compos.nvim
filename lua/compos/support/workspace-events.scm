;;; Optional v1 bridge. Loading only defines functions. The first reader
;;; attaches observers and the last one removes them. No event payloads,
;;; persistent positions, or buffers are created.
(define *nvim-readers* (if (boundp '*nvim-readers*) *nvim-readers* '()))

(define nvim--deadline-ms 15000)

(define (nvim--frame r kind)
  (list 'version 1 'workspace (plist-get r 'group) 'epoch (plist-get r 'epoch)
        'from (plist-get r 'from) 'cursor (plist-get r 'cursor) 'kind kind))

;; eval-resolve! bypasses the outer eval's normal JSON/base64 wrapper.
(define (nvim--deliver r kind)
  (let ((token (plist-get r 'token)))
    (when token (eval-resolve! token (base64-encode (json-encode (nvim--frame r kind)))))
    (plist-put r 'token #f)))

;; Each reader has its own cursor. Two high-water marks summarize a burst:
;; any list change since FROM wins over a transcript-only change. No queue.
(define (nvim--change! group)
  (with-scheme-lock 'nvim-readers
    (lambda ()
      (set! *nvim-readers*
        (map (lambda (entry)
               (let ((r (cadr entry)))
                 (if (and group (not (equal? group (plist-get r 'group))))
                     entry
                     (let* ((next (+ 1 (plist-get r 'cursor)))
                            (r (plist-put r 'cursor next))
                            (r (if group r (plist-put r 'workspace next)))
                            ;; A delivery grants a full renewal window even near a heartbeat.
                            ;; Changes without a waiting reader must not extend that window.
                            (r (if (plist-get r 'token) (nvim--deadline! (car entry) r) r)))
                       (list (car entry) (nvim--deliver r (if group "transcript" "workspace")))))))
             *nvim-readers*)))))

;; Task and attention changes invalidate the global inbox in every workspace.
;; Never let an observer failure change a native action or claim a kill.
(define (nvim--workspace! &rest args)
  (ignore-errors (lambda () (nvim--change! #f)))
  #f)

(define (nvim--stream! slug events)
  (ignore-errors (lambda ()
    (let* ((b (agent-buf slug)) (group (and b (buffer-group b))))
      (when group (nvim--change! group)))))
  #f)

(define (nvim--buffer! name &optional new)
  (ignore-errors (lambda () (when (chat-buffer? (or new name)) (nvim--workspace!))))
  #f)

(define (nvim--observe! on)
  (for-each (lambda (target)
              (if on (advice-add! target 'after 'nvim-events 'nvim--workspace!)
                     (advice-remove! target 'nvim-events)))
            '(todo--changed! chat-set-group!))
  (for-each (lambda (pair)
              (if on (add-hook! (car pair) (cadr pair))
                     (remove-hook! (car pair) (cadr pair))))
            '((agent-events-hook nvim--stream!)
              (agent-status-hook nvim--workspace!)
              (chat-status-hook nvim--workspace!)
              (chat-turn-start-hook nvim--workspace!)
              (buffer-kill-repair nvim--buffer!)
              (buffer-renamed-hook nvim--buffer!))))

(define (nvim--drop! key)
  (let ((r (alist-get *nvim-readers* key)))
    (when r
      (debounce-cancel! (string-append "nvim-events:" key))
      (nvim--deliver r "closed")
      (set! *nvim-readers* (alist-delete *nvim-readers* key))
      (when (null? *nvim-readers*) (nvim--observe! #f))))
  #t)

(define (compos-nvim-unwatch-v1 key)
  (with-scheme-lock 'nvim-readers (lambda () (nvim--drop! key))))

;; One timer per client. A quiet wait gets a heartbeat and a disconnected
;; client that does not renew its wait is released at the next deadline.
(define (nvim--deadline! key reader)
  (let ((due (+ (monotonic-ms) nvim--deadline-ms)))
    (debounce! (string-append "nvim-events:" key) nvim--deadline-ms
      (lambda (key)
        (with-scheme-lock 'nvim-readers
          (lambda ()
            (let ((r (alist-get *nvim-readers* key)))
              ;; A timer already waiting on the lock can outlive a renewal.
              (when (and r (equal? due (plist-get r 'due)))
                (if (plist-get r 'token)
                    (set! *nvim-readers*
                      (alist-put *nvim-readers* key
                        (nvim--deadline! key (nvim--deliver r "heartbeat"))))
                    (nvim--drop! key)))))))
      key)
    (plist-put reader 'due due)))

(define (compos-nvim-watch-v1 key group epoch after)
  (unless (and (string? key) (<= (string-byte-length key) 64)
               (string? group) (<= (string-byte-length group) 256)
               (string-prefix? "grp:" group)
               (integer? after) (>= after 0) (< after 9007199254740992))
    (error "Invalid workspace event cursor"))
  (with-scheme-lock 'nvim-readers
    (lambda ()
      (let* ((old (alist-get *nvim-readers* key))
             (r (or old (list 'group group 'epoch (base64-encode (random-bytes 12))
                              'cursor 0 'workspace 0)))
             (cursor (plist-get r 'cursor))
             (kind (cond ((not epoch) "snapshot")
                         ((or (not (equal? epoch (plist-get r 'epoch))) (> after cursor)
                              (> (- cursor after) 64)) "gap")
                         ((> (plist-get r 'workspace) after) "workspace")
                         ((> cursor after) "transcript")
                         (else #f))))
        (unless (equal? group (plist-get r 'group)) (error "Workspace changed"))
        (when (and (not old) (>= (length *nvim-readers*) 32)) (error "Too many readers"))
        (when (null? *nvim-readers*) (nvim--observe! #t))
        (when old (nvim--deliver old "closed"))
        (let* ((r (nvim--deadline! key r))
               (r (plist-put (plist-put r 'from after) 'token (and (not kind) (eval-defer!)))))
          (set! *nvim-readers* (alist-put *nvim-readers* key r))
          (and kind (nvim--frame r kind)))))))
