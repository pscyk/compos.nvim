;;; A local Compos app. Loading this file registers M-x operations-preview.
;;; The list, detail pages and measurements are all ordinary Compos buffers.
(require 'tabulated-list)
(require 'anchor)
(domain! 'ui)
(effects! '(write display))

;; Synthetic data. Each series covers six one-hour intervals starting at 08:00 UTC.
(define operations-preview-rows
  '((id "OPS-41" issue "Checkout timeout" service "Payments" path "POST /checkout" hours (8 15 12 41 22 9)
     finding "Card authorizations slowed after the gateway changed regions."
     impact "Some customers saw a timeout after their bank approved a payment."
     guide "Compare gateway latency by region. Replay only requests with an idempotency key.")
    (id "OPS-42" issue "Stale prices" service "Catalog" path "GET /offers" hours (2 6 7 14 19 33)
     finding "A cache shard stopped consuming price changes during the last import."
     impact "The product page showed yesterday's price. Checkout used the latest price."
     guide "Compare the shard cursor with the import offset. Replay the missing range before invalidating prices.")
    (id "OPS-43" issue "Missing thumbnails" service "Media" path "GET /images" hours (21 18 9 15 7 4)
     finding "The image worker retried large uploads after running out of memory."
     impact "New listings appeared without thumbnails. Full-size photos still opened."
     guide "Look at peak memory per job. Reprocess failed images in smaller batches.")
    (id "OPS-44" issue "Duplicate receipts" service "Mail" path "POST /receipts" hours (1 4 2 3 7 2)
     finding "Two consumers accepted the same receipt while a queue partition moved."
     impact "Customers received two copies of the same receipt for one charge."
     guide "Match sends by order ID. Check that the second consumer sees the first delivery.")))

(define (operations-preview--total row)
  (number->string (apply + (plist-get row 'hours))))

(define (operations-preview--closed? buf row)
  (member (plist-get row 'id) (or (buffer-local-value 'ops-resolved buf) '())))

;; A small request path. The affected endpoint changes colour with its state.
(define (operations-preview--route service closed)
  (list 'tag "svg" 'attrs '(("viewBox" "0 0 288 50") ("width" "100%") ("role" "img")
                           ("aria-label" "Request path from storefront through gateway"))
        'children
        (cons '(tag "path" attrs (("d" "M42 15 H246") ("stroke" "var(--dim-fg)") ("stroke-width" "2")))
          (map (lambda (x name)
                 (list 'tag "g" 'children
                   (list (list 'tag "circle" 'attrs
                           (list (list "cx" x) '("cy" "15") '("r" "6")
                                 (list "fill" (if (and (not closed) (equal? name service))
                                                  "var(--warn-fg)" "var(--ok-fg)"))))
                         (list 'tag "text" 'text name 'attrs
                           (list (list "x" x) '("y" "39") '("text-anchor" "middle")
                                 '("font-size" "11") '("fill" "currentColor"))))))
               '("42" "144" "246") (list "Storefront" "Gateway" service)))))

;; Native SVG blocks use the current theme and need no external chart library.
(define (operations-preview--chart values)
  (let ((peak (max 1 (apply max values))))
    (list 'tag "svg" 'attrs '(("viewBox" "0 0 288 142") ("width" "100%") ("role" "img")
                             ("aria-label" "Failures per hour from 08 to 14 UTC"))
          'children
          (map (lambda (n x hour)
                 (let ((h (round (/ (* n 96) peak))))
                   (list 'tag "g" 'attrs (list (list "transform" (format "translate(~a 0)" x))
                                               '("text-anchor" "middle") '("font-size" "11") '("fill" "currentColor"))
                         'children (list
                           (list 'tag "rect" 'attrs (list '("x" "-16") '("rx" "3") '("width" "32")
                                     (list "fill" (if (= n peak) "var(--warn-fg)" "var(--accent-fg)"))
                                     (list "y" (number->string (- 116 h))) (list "height" (number->string h))))
                           (list 'tag "text" 'attrs (list (list "y" (number->string (- 111 h)))) 'text (number->string n))
                           (list 'tag "text" 'attrs '(("y" "134")) 'text hour)))))
               values '(24 72 120 168 216 264) '("08" "09" "10" "11" "12" "13")))))

(define (operations-preview--page! buf owner blocks)
  (unless (buffer-known? buf)
    (buffer-create buf)
    (with-current-buffer buf (lambda () (set-mode! "operations-preview-detail-mode")))
    (buffer-set-local! buf 'ops-owner owner)
    (desktop-skip! buf 'render-blocks))
  (let ((group (buffer-group owner)))
    (when (and group (not (equal? group (buffer-group buf)))) (buffer-move-to-group! buf group)))
  (buffer-set-read-only! buf #f)
  (anchor-page! buf blocks)
  (buffer-set-read-only! buf #t))

(define (operations-preview--draw! owner row)
  (let* ((id (plist-get row 'id))
         (closed (operations-preview--closed? owner row))
         (guide (member id (or (buffer-local-value 'ops-guides owner) '())))
         (detail (string-append owner " · " id))
         (metrics (string-append owner " · Metrics")))
    (operations-preview--page! detail owner
      (list
        (component 'ui/title (list 'text (plist-get row 'issue) 'badge (if closed "resolved" "open")
                                   'tone (if closed "good" "warn")))
        (component 'ui/actions (list 'actions
          (list (list "operations-preview-resolve" (if closed "Reopen" "Resolve") "r" "good")
                (list "operations-preview-guide" (if guide "Hide runbook" "Open runbook") "o"))))
        (component 'ui/group (list 'title (string-append "Sample incident   /   " id "   /   " (plist-get row 'service))
          'body (list (component 'ui/prose (list 'text (plist-get row 'finding)))
                      (operations-preview--route (plist-get row 'service) closed)
                      (component 'ui/kv (list 'pairs (list (list "Endpoint" (plist-get row 'path))))))))
        (component 'ui/callout (list 'label (if guide "Runbook" "Customer impact")
          'body (list (component 'ui/prose (list 'text (plist-get row (if guide 'guide 'impact)))))))))
    (buffer-set-local! detail 'ops-id id)
    (operations-preview--page! metrics owner
      (list
        (component 'ui/stats (list 'stats
          (list (list 'label "Failures" 'value (operations-preview--total row))
                (list 'label "Peak per hour" 'value (number->string (apply max (plist-get row 'hours))))
                (list 'label "Open issues" 'value (number->string
                  (- (length operations-preview-rows) (length (or (buffer-local-value 'ops-resolved owner) '()))))))))
        (component 'ui/group (list 'title (string-append (plist-get row 'service) "   /   Hourly failures, UTC")
                                   'body (list (operations-preview--chart (plist-get row 'hours)))))
        (component 'ui/table (list 'columns '(("Service") ("Failures in six hours" right))
          'rows (map (lambda (r) (list (plist-get r 'service) (operations-preview--total r))) operations-preview-rows)))))
    (display-buffer-detail! detail owner)
    (list detail metrics)))

;; The same buttons and commands work from the list and the detail pane.
(define (operations-preview--toggle! field)
  (let* ((buf (current-buffer))
         (owner (or (buffer-local-value 'ops-owner buf) buf))
         (row (and (equal? (buffer-local-value 'mode-name owner) "operations-preview-mode") (list-current owner)))
         (shown (buffer-local-value 'ops-id buf)))
    ;; A previous detail may still be open in another pane.
    (if (or (not row) (and shown (not (equal? shown (plist-get row 'id)))))
        (message "Select the issue in the sample list first")
        (let ((id (plist-get row 'id)) (ids (or (buffer-local-value field owner) '())))
          (buffer-set-local! owner field (if (member id ids) (remove (lambda (x) (equal? x id)) ids) (cons id ids)))
          (list-refresh! owner)
          (operations-preview--draw! owner row)))))

(define-command "operations-preview-resolve" "Resolve or reopen this sample issue"
  (lambda () (operations-preview--toggle! 'ops-resolved)))
(define-command "operations-preview-guide" "Show or hide this issue's runbook"
  (lambda () (operations-preview--toggle! 'ops-guides)))
(define operations-preview-keys '(("r" "operations-preview-resolve") ("o" "operations-preview-guide")))
(define-mode "operations-preview-detail-mode" (lambda () (buffer-set-read-only! (current-buffer) #t)))
(mode-keys! "operations-preview-detail-mode" operations-preview-keys)
(add-hook! (list 'block-click 'operations-preview)
  (lambda (buf id)
    (and (equal? (buffer-local-value 'mode-name buf) "operations-preview-detail-mode")
         (member id (map cadr operations-preview-keys))
         (with-current-buffer buf (lambda () (run-command id) #t)))))

(define-list-mode! "operations-preview-mode"
  (list 'buffer "*operations-preview*" 'transient #f 'immediate #t 'no-marks #t
        'doc "Select an incident with arrows, / filters, r resolves or reopens, o toggles its runbook."
        'title (lambda (_) "Operations   /   Sample incidents")
        'rows (lambda (_) operations-preview-rows)
        'key (lambda (_ row) (plist-get row 'id))
        'row-columns (lambda (_)
            '((("ID" 7) ("State" 10) ("Fails" 10) ("Issue" #f))
              (("" 7) ("" 21) ("" #f))))
        'row-cells (lambda (buf row)
           (let ((closed (operations-preview--closed? buf row)))
             (list
               (list (list (plist-get row 'id) "shadow")
                     (if closed '("resolved" "success") '("open" "warning"))
                     (string-append (operations-preview--total row) " fails")
                     (list (plist-get row 'issue) "bold"))
               (list "" (list (plist-get row 'service) "accent") (list (plist-get row 'path) "shadow")))))
        'preview operations-preview--draw!
        'footer (lambda (_) '(("r" "resolve") ("o" "runbook") ("/" "filter")))
        'keys operations-preview-keys))

(define-command "operations-preview" "Open a three-pane sample incident dashboard in this frame"
  (lambda ()
    (let* ((owner (list-mode-show! "operations-preview-mode"))
           (row (list-current owner)))
      (when row
        (let ((panes (operations-preview--draw! owner row)))
          (app-claim! (cadr panes) (app-id owner) 'aux)
          (apply-layout! owner (append '(h 0.32 self) panes))))
      owner)))
(provide 'operations-preview)
