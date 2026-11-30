;;; guix/techo.scm: Techo as a Guix package, and the manifest the image is
;;; packed from: techo and tini. `make image` runs it:
;;;
;;;   TECHO_IMAGE_CONTEXT=$PWD/build/image/ctx \
;;;     guix time-machine -C channels.scm -- pack -f docker \
;;;       --image-tag=techo-pack -S /bin=bin -m guix/techo.scm
;;;
;;; The source is the context scripts/image-context.sh makes. Its path comes
;;; from TECHO_IMAGE_CONTEXT and must be absolute: local-file resolves a
;;; relative name against this file's directory, or the current one.
;;;
;;; The build makes chez-libuv's shim (FLAVOR=prod) in the output, so its
;;; config.sls names the shim's final path, then compiles the program with
;;; scripts/compile-program.ss, the script `make program` runs, on the
;;; context's own library path (its file `libdirs`). bin/techo names SQLite
;;; and libsodium by store path and runs the program on Chez.
;;;
;;; Chez, libuv, SQLite and libsodium are the dev container's (manifest.scm),
;;; so the image and the container share their store items.

(use-modules (guix packages)
             (guix gexp)
             (guix build-system gnu)
             ((guix licenses) #:prefix license:)
             (gnu packages)
             (gnu packages bash)
             (gnu packages libevent)
             (gnu packages pkg-config)
             (ice-9 regex)
             (ice-9 textual-ports))

;; Defines chez-scheme-at-floor. A relative name is this file's directory's.
(load "../manifest.scm")

;; die : String -> (does not return)
(define (die message)
  (format (current-error-port) "guix/techo.scm: ~a~%" message)
  (exit 1))

;; context : String, the absolute path of the context.
(define context
  (let ((dir (getenv "TECHO_IMAGE_CONTEXT")))
    (cond ((or (not dir) (string-null? dir))
           (die "TECHO_IMAGE_CONTEXT is not set: make image sets it to the context scripts/image-context.sh made"))
          ((not (string-prefix? "/" dir))
           (die (string-append "TECHO_IMAGE_CONTEXT must be an absolute path, not " dir)))
          ((not (file-exists? (string-append dir "/techo.sps")))
           (die (string-append "TECHO_IMAGE_CONTEXT=" dir " holds no techo.sps: run scripts/image-context.sh first")))
          (else dir))))

;; techo-version : String, read from the context's (techo version), the
;; one place the version is written.
(define techo-version
  (let* ((file (string-append context "/src/techo/version.sls"))
         (m (string-match "\\(define techo-version \"([^\"]+)\"\\)"
                          (call-with-input-file file get-string-all))))
    (if m
        (match:substring m 1)
        (die (string-append "cannot read the version from " file)))))

(define techo
  (package
    (name "techo")
    (version techo-version)
    (source (local-file context "techo-source" #:recursive? #t))
    (build-system gnu-build-system)
    (arguments
     (list
      #:tests? #f
      #:modules '((guix build gnu-build-system)
                  (guix build utils)
                  (ice-9 rdelim))
      #:phases
      #~(modify-phases %standard-phases
          (delete 'configure)
          ;; It would copy licenses/ again, to share/doc/techo-VERSION.
          (delete 'install-license-files)
          (replace 'build
            (lambda* (#:key inputs #:allow-other-keys)
              (let ((lib (string-append #$output "/lib/techo"))
                    (scheme (search-input-file inputs "/bin/scheme"))
                    (libdirs (call-with-input-file "libdirs" read-line)))
                ;; chez-libuv's own Makefile builds the release shim straight
                ;; into the output, so config.sls names its final path.
                (invoke "make" "-C" "build/chez-libuv" "build" "FLAVOR=prod"
                        (string-append "BUILD_DIR=" lib "/chez-libuv")
                        (string-append "CHEZ=" scheme)
                        "CC=gcc"
                        (string-append "SHELL=" (which "sh")))
                (invoke scheme "--script" "scripts/compile-program.ss" libdirs "out")
                ;; compile-program.ss gives each directory on the path an
                ;; object directory by its place. One with no object folded
                ;; nothing: scripts/image-context.sh should leave it out.
                (let loop ((dirs (string-split libdirs #\:)) (n 0))
                  (unless (null? dirs)
                    (let ((obj (string-append "out/obj/" (number->string n))))
                      (when (or (not (file-exists? obj))
                                (null? (find-files obj "\\.so$")))
                        (error "this directory on the library path folds nothing into the program; leave it out in scripts/image-context.sh:"
                               (car dirs))))
                    (loop (cdr dirs) (+ n 1)))))))
          (replace 'install
            (lambda* (#:key inputs #:allow-other-keys)
              (let* ((lib (string-append #$output "/lib/techo"))
                     (bin (string-append #$output "/bin"))
                     (doc (string-append #$output "/share/doc/techo"))
                     (scheme (search-input-file inputs "/bin/scheme"))
                     (sqlite (search-input-file inputs "/lib/libsqlite3.so.0"))
                     (sodium (search-input-file inputs "/lib/libsodium.so.26"))
                     (sh (search-input-file inputs "/bin/sh")))
                (install-file "out/techo.so" lib)
                ;; chez-libuv's build stamps; the shim stays.
                (for-each delete-file
                          (find-files (string-append lib "/chez-libuv")
                                      "^\\.(acquisition|flavor)-"))
                ;; Techo's LICENSE, and each folded library's under its name.
                (copy-recursively "licenses" doc)
                (mkdir-p bin)
                (call-with-output-file (string-append bin "/techo")
                  (lambda (port)
                    (format port "#!~a
export CHEZ_SQLITE3_LIBRARY=\"${CHEZ_SQLITE3_LIBRARY:-~a}\"
export CHEZ_SODIUM_LIBRARY=\"${CHEZ_SODIUM_LIBRARY:-~a}\"
exec ~a --program ~a/techo.so \"$@\"
" sh sqlite sodium scheme lib)))
                (chmod (string-append bin "/techo") #o555)))))))
    (native-inputs (list pkg-config))
    ;; "sqlite" and "libsodium" by specification, as manifest.scm names
    ;; them: the variable `sqlite` in (gnu packages sqlite) is 3.39.3, below
    ;; chez-sqlite3's floor (3.45.1); the specification picks the newest.
    (inputs (list chez-scheme-at-floor libuv-for-node-lts
                  (specification->package "sqlite")
                  (specification->package "libsodium")
                  bash-minimal))
    (synopsis "Techo, a notes API")
    (description "Techo's server and admin CLI, compiled as one Chez Scheme
program.")
    (home-page "https://github.com/Kiyomi-Computation-Systems/techo")
    (license license:bsd-3)))

;; What the image holds: techo, and tini as its entry point (ADR-0009).
(packages->manifest (list techo (specification->package "tini")))
