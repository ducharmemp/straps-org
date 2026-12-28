(require 'org)
(require 'org-table)
(require 'json)

(setq coding-system-for-read 'utf-8-unix coding-system-for-write 'utf-8-unix)

(defun straps-org-rows ()
  (let (rows)
    (while (looking-at "[ \t]*|")
      (let ((line (org-trim (buffer-substring-no-properties (point) (line-end-position)))))
        (push (if (string-match-p "\\`|-" line) "|-"
                (concat "|" (mapconcat (lambda (cell) (let ((text (org-trim cell))) (if (string= text "") " |" (concat " " text " |"))))
                                       (split-string (substring line 1 (and (string-suffix-p "|" line) -1)) "|") "")))
              rows))
      (forward-line))
    (string-join (nreverse rows) "\n")))

(defun straps-org-result (formula cells before)
  (with-temp-buffer
    (unless (string= before "") (insert before "\n\n"))
    (let ((start (point)) (inhibit-message t))
      (insert cells "\n#+TBLFM: " formula "\n")
      (org-mode)
      (goto-char (+ start 2))
      (condition-case problem
          (progn (org-table-recalculate t t) (goto-char start) (straps-org-rows))
        (error (concat "ERROR " (error-message-string problem)))))))

(let ((file (car command-line-args-left)) (count 0) (other 0))
  (with-temp-buffer
    (insert-file-contents file)
    (while (not (eobp))
      (let* ((entry (json-parse-string (buffer-substring (point) (line-end-position))))
             (now (straps-org-result (gethash "formula" entry) (gethash "table" entry) (gethash "before" entry ""))))
        (setq count (1+ count))
        (unless (string= now (gethash "emacs" entry))
          (setq other (1+ other))
          (princ (format "%s\n%s\nstored:\n%s\nnow:\n%s\n\n" (gethash "formula" entry) (gethash "table" entry) (gethash "emacs" entry) now))))
      (forward-line)))
  (princ (format "Org %s: %d formulas, %d with another result than the stored one\n" (org-version) count other))
  (kill-emacs (if (= other 0) 0 1)))
