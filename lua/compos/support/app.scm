;;; The native app client uses the same public buffer/window operations as
;;; a Compos command. Each operation checks ownership before entering the
;;; frame. The temporary lifecycle handler below owns only client frames.

(define (nvim-app-restore! frame old)
  ;; A command can select a window, which also moves its frame to the front.
  ;; Do not undo someone else's newer focus change.
  (let ((ids (frame-list)))
    (when (and (pair? ids) (equal? frame (car ids)) (not (equal? old frame))
               (member old ids))
      (select-frame! old))))

(define (nvim-app-tagged? frame token)
  (and (string? frame) (string? token) (not (equal? token ""))
       (member frame (frame-list)) (equal? token (frame-local-in frame 'nvim-app-owner))))

;; make-frame! attaches its calling RPC worker. That worker exits after
;; returning a result, and Compos eventually signals frame-client-lost!.
;; Hold only tagged Neovim frames while they are receiving heartbeats.
;; All other frames keep the original handler. Remove the temporary advice
;; after the last client closes, even if its process exited uncleanly.
(unless (boundp '*nvim-app-clients-v1*) (set-symbol-value! '*nvim-app-clients-v1* '()))

(define (nvim-app-owned? frame token)
  (let ((entry (assoc frame *nvim-app-clients-v1*)))
    (and entry (equal? token (cadr entry)) (nvim-app-tagged? frame token))))

(define (nvim-app-frame-lost next frame)
  (let ((owner (assoc frame *nvim-app-clients-v1*)))
    (unless (and owner (nvim-app-owned? frame (cadr owner))) (next frame))))

(define (nvim-app-close! frame token)
  (let ((entry (assoc frame *nvim-app-clients-v1*)))
    (when (and entry (equal? token (cadr entry)))
      (debounce-cancel! (string-append "nvim-app/" token))
      (set! *nvim-app-clients-v1* (filter (lambda (e) (not (equal? (car e) frame))) *nvim-app-clients-v1*))
      (when (null? *nvim-app-clients-v1*)
        (advice-remove! 'frame-client-lost! 'compos-nvim-client-v1))
      (when (nvim-app-tagged? frame token)
        (with-selected-frame frame (lambda ()
          (set-frame-local! 'nvim-app-owner #f)
          (set-frame-local! 'nvim-app-expiry #f)
          (set-frame-local! 'nvim-app-counter #f)
          (set-frame-local! 'nvim-app-started #f)
          (set-frame-local! 'nvim-app-closing #f)))
        (when (= (frame-clients frame) 0) (frame-client-lost! frame)))))
  #t)

(define (nvim-app-heartbeat! frame token)
  (let* ((entry (assoc frame *nvim-app-clients-v1*))
         (until (+ (monotonic-ms) 90000)))
    (unless (and entry (equal? token (cadr entry))) (error "Compos app client expired"))
    (with-selected-frame frame (lambda () (set-frame-local! 'nvim-app-expiry until)))
    (debounce! (string-append "nvim-app/" token) 90000
      (lambda (_)
        (with-scheme-lock "compos.nvim/app/v1"
          (lambda ()
            (when (or (not (nvim-app-owned? frame token))
                      (equal? until (frame-local-in frame 'nvim-app-expiry)))
              (nvim-app-close! frame token)))))
      #f))
  #t)

;; The list preview timer in Compos falls back to the active frame if its
;; owner vanishes. Let a pending callback finish in its own frame even if
;; the Neovim process is exiting. The closing client cannot send more input.
(define (nvim-app-retire! frame token delay)
  ;; Neovim can close while the command reply is still on the wire. It
  ;; cannot know the preview delay yet, and the active window alone does
  ;; not tell us whether another pane scheduled a preview. Retain the frame
  ;; for one daemon debounce interval. Do not cancel a shared list timer.
  (when (and (nvim-app-owned? frame token) (not (frame-local-in frame 'nvim-app-closing)))
    (let ((grace (max (if (number? delay) (min 3000 delay) 0)
                      (if (frame-local-in frame 'nvim-app-started) (+ debounce-delay 100) 0))))
      (if (> grace 0)
          (begin
            (set-frame-local-in! frame 'nvim-app-closing #t)
            (debounce! (string-append "nvim-app/" token) grace
              (lambda (_)
                (with-scheme-lock "compos.nvim/app/v1"
                  (lambda () (nvim-app-close! frame token)))) #f))
          (nvim-app-close! frame token))))
  #t)

(define (nvim-app-new! token)
  (let* ((old (car (frame-list))) (frame (make-frame!)) (ready #f))
    (unwind-protect
      (lambda ()
        (with-selected-frame frame (lambda ()
          (set-frame-local! 'nvim-app-owner token)
          ;; Use a frame-local layout from the start. The setter draws the
          ;; group's saved windows when this frame has no model yet, so
          ;; adopt the empty pane first, before drawing the requested layout.
          (set-frame-local! 'panes-frame-layout 'free)
          (let ((g (group-here)))
            (when g
              ;; A list joins group-here. Pin it in this frame so an
              ;; ungrouped preview cannot trigger group-frame-leave! and
              ;; save our temporary layout over the desktop's.
              (set-frame-local! 'current-group g)
              (set-frame-local! 'pinned-group g)))
          (panes--empty-buffer!)
          (window-set-buffer! (active-window) panes-empty-buffer)
          (set-window-prev-buffers! (active-window) '())
          (panes-adopt!)))
        (when (null? *nvim-app-clients-v1*)
          (advice-add! 'frame-client-lost! 'around 'compos-nvim-client-v1 'nvim-app-frame-lost))
        (set! *nvim-app-clients-v1* (alist-put *nvim-app-clients-v1* frame token))
        (nvim-app-heartbeat! frame token)
        (set! ready #t)
        frame)
      (lambda ()
        (nvim-app-restore! frame old)
        (unless ready
          (nvim-app-close! frame token)
          (when (member frame (frame-list)) (delete-frame! frame)))))))

(define (nvim-app-meta name)
  (let ((rows (buffer-read-many (list name) '(id path read_only modified size)
                                 '(mode-name render-mode app-id))))
    (unless (and (pair? rows) (string? (cadr (car rows)))) (error "Compos buffer disappeared"))
    (car rows)))

(define (nvim-app-bindings mode)
  ;; Expose mode-specific shortcuts as data. Never translate all Vim keys.
  (or (and (string? mode)
           (ignore-errors (lambda ()
             (filter (lambda (p)
                       (and (pair? p) (pair? (cdr p)) (string? (car p)) (string? (cadr p))
                            (not (string-prefix? "keymap:" (cadr p)))))
                     (keymap-bindings (mode-keymap mode))))))
      '()))

(define (nvim-app-controls name mode listing large)
  (list 'keys (nvim-app-bindings mode)
        'list (and listing (not large) (list-offsets name))
        'header (and (not large) (buffer-local-value 'header-line-blocks name))
        'footer (and (not large) (buffer-local-value 'footer-line-blocks name))
        'blocks (and (not large) (buffer-local-value 'render-blocks name))))

;; A component can change its meaning without a text edit. Include both
;; the displayed controls and the list's identity keys in an action token.
(define (nvim-app-revision name controls)
  (let* ((rows (and (pair? (plist-get controls 'list)) (list-entries name)))
         (key (and rows (list-opt name 'key)))
         (ids (and rows (or (and key (ignore-errors (lambda () (map (lambda (row) (key name row)) rows))))
                            rows))))
    (content-hash (string-append (json-encode controls)
                   (if ids (format "~s" ids) "")))))

(define (nvim-app-read-only? name mode render)
  ;; An editor projection must never replace an app's generated text, a
  ;; terminal stream, a narrowed region or the history of a chat.
  (or (buffer-read-only? name) (buffer-narrow-range name) (list-mode-of name)
      (member render '("terminal" "web" "file" "image"))
      (and (boundp 'chat-buffer?) (chat-buffer? name))
      (and (equal? render "blocks") (pair? (buffer-local-value 'render-blocks name)))))

(define (nvim-app-window rect)
  (let* ((win (car rect)) (name (cadr rect))
         (meta (nvim-app-meta name)) (mode (nth 6 meta))
         (ver (buffer-version name)) (render (nth 7 meta)) (p (or (window-point win) 0))
         (listing (and (list-mode-of name) #t))
         (big (> (nth 5 meta) 1048576))
         (controls (nvim-app-controls name mode listing big))
         (dir (buffer-local-value 'default-directory name))
         (web (and (equal? render "web") (buffer-local-value 'web-url name)))
         (body (if big "[Large buffer: open its source file directly]" (buffer-text name)))
         (record (list 'id win 'uid (cadr meta) 'name name 'mode mode 'render render
                  'rect (cddr rect) 'path (nth 2 meta) 'modified (nth 4 meta)
                  'directory (and (string? dir) dir) 'web_url (and (string? web) web)
                  'ro (if (or big (nvim-app-read-only? name mode render)) #t #f)
                  'version ver 'point p
                  'text body 'revision (nvim-app-revision name controls)
                  'index (and listing (pair? (plist-get controls 'list)) (list-index-at-pos name p)))))
    ;; An update in another lane must not stamp stale text with a newer ID.
    (unless (and (= ver (buffer-version name)) (equal? (cadr meta) (cadr (nvim-app-meta name))))
      (error "Compos buffer changed while reading"))
    (append record controls)))

(define (nvim-app-prompt)
  ;; A prompt can replace itself, even with the same label and input. Tag
  ;; the record carrying its handlers, never the text that the user sees.
  (let ((mb (minibuffer-state)))
    (and mb
         (let* ((rec (minibuffer--record))
                (old (plist-get rec 'nvim-app-stamp))
                (stamp (or old (+ 1 (or (frame-local 'nvim-app-counter) 0)))))
           (unless old
             (set-frame-local! 'nvim-app-counter stamp)
             (buffer-set-local! (minibuffer-buffer) 'minibuffer-prompt (plist-put rec 'nvim-app-stamp stamp)))
           (plist-put mb 'stamp stamp)))))

(define (nvim-app-view)
  (let ((rects (window-rects)) (b (current-buffer)))
    (list 'delay (if (and (list-mode-of b) (list-opt b 'preview)
                          (not (list-opt b 'immediate)) (not (list-detail-off? b)))
                     debounce-delay 0)
          'frame (selected-frame) 'active (active-window)
          'group (frame-group) 'echo (frame--get 'echo)
          'prompt (nvim-app-prompt)
          'windows (map nvim-app-window rects))))

(define (nvim-app-exact! cmd)
  (unless (and (string? cmd) (member cmd (command-names)))
    (error "No such Compos command" cmd))
  (run-command cmd))

;; A listing that opens from a single pane can have its preview replace it.
;; Restore only a missing listing explicitly returned by the command and
;; related to the visible page. Never replay the command or infer by name.
(define (nvim-app-launch! cmd)
  (let* ((frame (selected-frame)) (buf (nvim-app-exact! cmd)))
    (when (and (equal? frame (selected-frame)) (not (minibuffer-active?))
               (string? buf) (buffer-known? buf) (list-mode-of buf)
               (not (window-showing buf)) (= (length (window-list)) 1)
               (equal? (buffer-relation (current-buffer) 'detail) buf)
               (app-id buf) (equal? (app-id buf) (app-id (current-buffer))))
      (app-layout! (app-id buf) 0)
      (let ((win (window-showing buf)))
        (when win (select-window! win))))))

(define (nvim-app-target row &optional launching)
  (let* ((win (plist-get row 'id))
         (pair (assoc win (window-list))) (name (and pair (cadr pair))))
    (unless (and name (equal? name (plist-get row 'name)))
      (error "Compos pane changed. Refresh first"))
    (let ((meta (nvim-app-meta name)))
      (unless (and (equal? (cadr meta) (plist-get row 'uid))
                   (equal? (nth 6 meta) (plist-get row 'mode))
                   (or launching
                       (and (= (buffer-version name) (plist-get row 'version))
                            (equal? (plist-get row 'revision)
                                    (nvim-app-revision name
                                      (nvim-app-controls name (nth 6 meta) (list-mode-of name)
                                                         (> (nth 5 meta) 1048576)))))))
        (error "Compos buffer changed. Refresh to see the latest data")))
    name))

(define (nvim-app-focus! row moving)
  (let ((name (nvim-app-target row)) (win (plist-get row 'id))
        (index (plist-get row 'index)) (point (plist-get row 'point)))
    (unless (and (or (equal? win (active-window)) (select-window! win))
                 (equal? name (current-buffer)))
      (error "Compos pane moved"))
    (cond ((number? index)
           (unless (and (list-mode-of name) (<= 0 index) (< index (length (list-entries name))))
             (error "Compos row disappeared"))
           ;; Compos remembers the last preview on the *buffer*. Another
           ;; frame can already have shown this row, so list-goto-index!
           ;; may skip the preview even when our own detail pane is stale.
           (let ((old (buffer-local-value 'list-selection-key name))
                 (shown (buffer-local-value 'list-preview-key name)))
             (list-goto-index! name index)
             (when (and moving (list-opt name 'preview))
               (let* ((entry (list-current name)) (key (and entry (list-key name entry))))
                 (when (and entry (or (not old) (equal? key old) (equal? key shown)))
                   (list-preview! name))))))
          ((number? point) (goto-char! (max 0 (min point (buffer-size name))))))
    name))

(define (nvim-app-write! row edit)
  (let* ((ref (buffer-ref (plist-get row 'name))) (name (nvim-app-target row))
         (path (buffer-path ref)) (ver (plist-get row 'version)))
    (unless (and ref (equal? (buffer-ref-name ref) name) (equal? (buffer-ref name) ref) (not (nvim-app-read-only? ref (plist-get row 'mode) (buffer-local-value 'render-mode ref)))
                 (equal? path (plist-get row 'path)))
      (error "Compos buffer is not writable"))
    ;; Only a file this daemon visited may be saved. A newer disk copy
    ;; always wins over an outdated Neovim snapshot.
    (when (and path (not (equal? (read-file path) (buffer-text ref))))
      (error "File changed on disk or Compos has unsaved file edits"))
    (unless (buffer-replace-range! ref (plist-get edit 'start) (plist-get edit 'bytes)
                                   (plist-get edit 'text) ver)
      (error "Compos buffer changed. Local edits have been kept"))
    (when path
      (unless (and (equal? (buffer-ref-name ref) name)
                   (equal? path (buffer-path ref))
                   (with-current-buffer name (lambda () (buffer-save!))))
        (error "Compos kept the edit but could not save to disk")))
    (list 'version (buffer-version ref) 'text (buffer-text ref))))

(define (nvim-app-answer! args)
  (let ((mb (minibuffer-state)) (choice (plist-get args 'choice)))
    (unless (and mb (number? (plist-get args 'stamp))
                 (equal? (plist-get args 'stamp) (plist-get (minibuffer--record) 'nvim-app-stamp))
                 (equal? (plist-get args 'prompt) (plist-get mb 'prompt))
                 (equal? (plist-get args 'input) (plist-get mb 'input)))
      (error "The Compos prompt changed"))
    (cond
      ((eq? choice 'cancel) (minibuffer-cancel!))
      ((eq? choice 'pick)
       (unless (minibuffer-pick! (plist-get args 'text)) (error "Compos choice is no longer available")))
      ((eq? choice 'submit)
       (minibuffer-change! (plist-get args 'text))
       (when (and (minibuffer-active?)
                  (equal? (plist-get args 'stamp) (plist-get (minibuffer--record) 'nvim-app-stamp)))
         (minibuffer-confirm-input!)))
      (else (error "Unknown Compos prompt response")))))

(define (nvim-app-button? blocks id)
  (and (pair? blocks)
       (any (lambda (node)
              (and (pair? node)
                   (or (equal? id (plist-get node 'click))
                       (nvim-app-button? (plist-get node 'children) id))))
            blocks)))

(define (nvim-app-click! b id)
  ;; Older releases have only the block hooks. Command-valued buttons in
  ;; a daemon-generated page use the same dispatch as current Compos.
  (unless (or (string-prefix? "anchor-line:" id)
              (any (lambda (key) (nvim-app-button? (buffer-local-value key b) id))
                   '(render-blocks header-line-blocks footer-line-blocks)))
    (error "The selected Compos control has changed"))
  (unless (if (boundp 'block-click-dispatch!)
              (block-click-dispatch! b id)
              (or (run-hook-with-args-until-success 'block-click b id)
                  (and (command-fn id) (begin (run-command id) #t))))
    (error "Compos did not handle this control")))

;; A detail command often calls list-current on the adjacent listing.
;; Compos swaps point only for the active window. If a second frame shows
;; the same listing, its point may have been swapped in between requests.
;; The previous frame's active point is already saved by select-frame!.
(define (nvim-app-list-points!)
  (for-each (lambda (w)
    (let* ((win (car w)) (b (cadr w)) (p (window-point win)))
      (when (and (number? p) (not (equal? win (active-window)))
                 (list-mode-of b) (not (equal? p (buffer-point b))))
        (buffer-goto! b (min p (buffer-size b))))))
    (window-list)))

(define (nvim-app-event! kind row args)
  (cond
    ((eq? kind 'answer) (nvim-app-answer! args))
    ((minibuffer-active?) (error "Finish or cancel the Compos prompt first"))
    ((eq? kind 'open)
      (set-frame-local! 'nvim-app-started #t)
      ;; Set only this frame's capacity. panes-choose-layout! fills empty
      ;; panes from the group's MRU and can expose unrelated buffers.
      (let ((layout (plist-get args 'layout)))
        (when (member layout '(halves columns)) (panes-frame-layout-set! layout)))
      ;; Preserve those initial panes but release the capacity limit before
      ;; launching. A fixed halves frame drops an app's third split.
      (panes-frame-layout-set! 'free)
      (nvim-app-launch! (plist-get args 'command)))
    ;; A registry entry is an independent app launch. A fresh redraw of the
    ;; previous list must not prevent switching apps. Row actions still
    ;; require the original version, window and immutable buffer ID.
    ((and (eq? kind 'command) (boundp 'app-registry-entries)
          (assoc (plist-get args 'command) (app-registry-entries)))
      (let ((b (nvim-app-target row #t)))
        (unless (and (select-window! (plist-get row 'id)) (equal? b (current-buffer)))
          (error "Compos pane moved"))
        (nvim-app-launch! (plist-get args 'command))))
    (else
      (let ((b (nvim-app-focus! row (eq? kind 'move))))
        (cond
          ((eq? kind 'move) #t)
          ((eq? kind 'click) (nvim-app-click! b (plist-get args 'click)))
          ((eq? kind 'command) (nvim-app-exact! (plist-get args 'command)))
          ((eq? kind 'key) (key-dispatch! (plist-get args 'key)))
          (else (error "Unknown Compos app operation")))))))

(define (nvim-app-call-v1 frame token kind row args)
  (with-scheme-lock "compos.nvim/app/v1"
    (lambda ()
      (cond
        ((eq? kind 'new) (nvim-app-new! token))
        ((eq? kind 'close) (nvim-app-retire! frame token (plist-get args 'delay)))
        ((or (not (nvim-app-owned? frame token)) (frame-local-in frame 'nvim-app-closing))
         (error "Private Compos frame expired. Reopen the app"))
        ((eq? kind 'heartbeat) (nvim-app-heartbeat! frame token))
        ((eq? kind 'read) (with-selected-frame frame nvim-app-view))
        ((eq? kind 'write) (with-selected-frame frame (lambda () (nvim-app-write! row args))))
        (else
          (let ((old (car (frame-list))))
            (unwind-protect
              (lambda ()
                (unless (select-frame! frame) (error "Private frame is no longer available"))
                (nvim-app-list-points!)
                (nvim-app-event! kind row args)
                (unless (and (nvim-app-owned? frame token) (equal? frame (selected-frame)))
                  (error "Compos left this frame. Reopen the app"))
                (nvim-app-view))
              (lambda () (nvim-app-restore! frame old)))))))))
