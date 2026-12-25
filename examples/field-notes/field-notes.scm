;;; A local photograph beside a writable Compos buffer.
(require 'apps)
(require 'anchor)

(domain! 'ui)
(effects! '(write display))

(defvar 'nvim-field-notes--photo #f)

(define (nvim-field-notes-photo! path)
  (unless (and (string? path) (string-prefix? "/" path)
               (file-exists? path) (not (file-directory? path)))
    (error "Choose an existing local photograph"))
  (set! nvim-field-notes--photo path)
  #t)

;; Check both names before creating anything. An unrelated buffer with the
;; same name, or a note that now visits a file, belongs to its owner.
(define (nvim-field-notes--check! name role)
  (when (and (buffer-known? name)
             (or (not (equal? (app-id name) "nvim-field-notes"))
                 (not (equal? (app-role name) role))
                 (buffer-path name)))
    (error "The field notes example cannot reuse this buffer" name)))

(define (nvim-field-notes--open!)
  (let ((scene "*Phuket · Longtails*") (note "*Phuket · Field notes*"))
    (unless nvim-field-notes--photo
      (error "Set the local photograph with nvim-field-notes-photo! first"))
    (nvim-field-notes--check! scene 'home)
    (nvim-field-notes--check! note 'detail)
    (unless (buffer-known? scene)
      (buffer-create scene)
      (app-claim! scene "nvim-field-notes" 'home))
    (unless (buffer-known? note)
      (buffer-create note)
      (app-claim! note "nvim-field-notes" 'detail)
      (buffer-set-text! note
        "Turquoise water, green cliffs, a yellow ribbon.\n\nSketch idea\nStart with the silhouette of the cliffs.\n\nQuestion\nWhere does the colour of the water change?\n" #f)
      (buffer-goto! note 0))
    (anchor-page! scene
      (list
        (component 'ui/title '(text "Phuket" badge "Longtail boats"))
        (list 'tag "img" 'file nvim-field-notes--photo
              'attrs '(("width" "960") ("height" "641") ("alt" "Longtail boats in clear shallows")))
        (component 'ui/prose
          '(text "Follow the mooring line from the lower right corner to the bow. Just above the knot, coloured ribbons catch the light."))
        '(tag "c-toolbar" children
          ((tag "a" attrs (("href" "https://en.wikipedia.org/wiki/Phuket_province"))
            text "Phuket province on Wikipedia")
           (tag "a" attrs (("href" "https://www.google.com/maps/search/?api=1&query=Phuket%20Province%2C%20Thailand"))
            text "Phuket province on Google Maps")))))
    ;; The anchor keeps focus. Only the reference page is redrawn on reopen.
    (apply-layout! note (list 'h 0.5 scene 'self))))

(define-command "nvim-field-notes" "Study the Phuket photograph and edit a local note"
  nvim-field-notes--open! 'public #t)
(provide 'nvim-field-notes)
