(require 'org)
(require 'org-colview)
(require 'org-clock)
(require 'org-id)
(require 'json)

(setq coding-system-for-read 'utf-8-unix coding-system-for-write 'utf-8-unix
      org-id-track-globally nil make-backup-files nil auto-save-default nil)

(defconst straps-org-day-of-the-data (encode-time '(0 0 12 27 12 2026 nil -1 nil)))

(advice-add 'org-clock-special-range :filter-args
            (lambda (arguments)
              (if (cadr arguments) arguments (cons (car arguments) (cons straps-org-day-of-the-data (cddr arguments))))))

(defun straps-org-table ()
  (let (rows)
    (while (not (looking-at "#\\+END"))
      (push (buffer-substring-no-properties (point) (line-end-position)) rows)
      (forward-line))
    (string-join (nreverse rows) "\n")))

(defun straps-org-view (text block)
  (with-temp-buffer
    (insert text "\n* View\n#+BEGIN: columnview " block "\n#+END:\n")
    (let ((inhibit-message t) (org-inhibit-startup t))
      (org-mode)
      (goto-char (point-max))
      (re-search-backward "^#\\+BEGIN: columnview")
      (condition-case problem
          (progn (org-update-dblock) (re-search-backward "^#\\+BEGIN: columnview" nil t)
                 (goto-char (point-max)) (re-search-backward "^#\\+BEGIN: columnview") (forward-line) (straps-org-table))
        (error (concat "ERROR " (error-message-string problem)))))))

(let ((file (car command-line-args-left)) (gather (cadr command-line-args-left)) (count 0) (other 0))
  (with-temp-buffer
    (insert-file-contents file)
    (while (not (eobp))
      (let* ((entry (json-parse-string (buffer-substring (point) (line-end-position))))
             (now (straps-org-view (gethash "text" entry) (gethash "block" entry))))
        (setq count (1+ count))
        (if gather
            (progn (puthash "emacs" now entry) (princ (concat (decode-coding-string (json-serialize entry) 'utf-8) "\n")))
          (unless (string= now (gethash "emacs" entry))
            (setq other (1+ other))
            (princ (format "%s\n%s\nstored:\n%s\nnow:\n%s\n\n" (gethash "block" entry) (gethash "text" entry) (gethash "emacs" entry) now)))))
      (forward-line)))
  (unless gather (princ (format "Org %s: %d views, %d with another result than the stored one\n" (org-version) count other)))
  (kill-emacs (if (= other 0) 0 1)))
