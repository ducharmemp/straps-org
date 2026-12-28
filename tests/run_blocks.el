;;; -*- lexical-binding: t -*-
(require 'org) (require 'ob-python) (require 'ob-perl) (require 'ob-shell) (require 'ob-js)
(setq org-confirm-babel-evaluate nil org-babel-python-command "python3" make-backup-files nil)
(dolist (file (directory-files (getenv "STRAPS_ORG_COMPARE") t "\\.org\\'"))
  (with-temp-buffer
    (setq default-directory (file-name-directory file))
    (insert-file-contents file)
    (org-mode)
    (condition-case problem
        (let ((inhibit-message t))
          (dotimes (_ 2)
            (goto-char (point-min))
            (re-search-forward "^#\\+begin_src")
            (org-babel-execute-src-block)))
      (error (goto-char (point-max)) (insert (format "ERROR %S" problem))))
    (write-region (point-min) (point-max) (concat file ".emacs") nil 'silent)))
