;;; Spike 9b, option A: Techo as a Guix package, for `guix pack -f docker`.
;;;
;;; Run from the repo root (it loads ./manifest.scm for chez-scheme-at-floor,
;;; the dev container's own Chez 10.4.1, so the image and the container share
;;; one store item):
;;;
;;;   guix time-machine -C channels.scm -- pack -f docker \
;;;     -m build/spike-9/image/guix/techo-pack.scm \
;;;     -S /bin=bin --entry-point=bin/techo
;;;
;;; The source is build/spike-9/image/guix/ctx, which assemble-ctx.sh makes.

(use-modules (guix packages)
             (guix gexp)
             (guix utils)
             (guix build-system gnu)
             ((guix licenses) #:prefix license:)
             (gnu packages)
             (gnu packages bash)
             (gnu packages libevent)
             (gnu packages pkg-config))

;; Defines chez-scheme-at-floor (and evaluates to the dev manifest, unused).
(load (string-append (getcwd) "/manifest.scm"))

(define techo
  (package
    (name "techo")
    (version "0.0.0")
    (source (local-file "ctx" "techo-source" #:recursive? #t))
    (build-system gnu-build-system)
    (arguments
     (list
      #:tests? #f
      #:phases
      #~(modify-phases %standard-phases
          (delete 'configure)
          (replace 'build
            (lambda* (#:key inputs #:allow-other-keys)
              (let ((lib (string-append #$output "/lib/techo"))
                    (scheme (search-input-file inputs "/bin/scheme")))
                ;; chez-libuv's own Makefile builds the release shim straight
                ;; into the output, so config.sls names its final path.
                (invoke "make" "-C" "chez-libuv" "build" "FLAVOR=prod"
                        (string-append "BUILD_DIR=" lib "/chez-libuv")
                        (string-append "CHEZ=" scheme)
                        "CC=gcc"
                        (string-append "SHELL=" (which "sh")))
                (mkdir-p "obj")
                ;; A fixed gensym session key: Chez otherwise draws one at
                ;; random per run, and the program differs on every build.
                (setenv "TECHO_SESSION_KEY" "techobuild-")
                (invoke scheme "--script" "compile.ss" "obj"))))
          (replace 'install
            (lambda* (#:key inputs #:allow-other-keys)
              (let* ((lib (string-append #$output "/lib/techo"))
                     (bin (string-append #$output "/bin"))
                     (scheme (search-input-file inputs "/bin/scheme"))
                     (sqlite (search-input-file inputs "/lib/libsqlite3.so.0"))
                     (sodium (search-input-file inputs "/lib/libsodium.so.26"))
                     (sh (search-input-file inputs "/bin/sh")))
                (copy-file "obj/techo-whole.so" (string-append lib "/techo.so"))
                ;; chez-libuv's build stamps; the shim stays.
                (for-each delete-file
                          (find-files (string-append lib "/chez-libuv")
                                      "^\\.(acquisition|flavor)"))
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
    ;; "sqlite" and "libsodium" by specification, as manifest.scm names them:
    ;; the variable `sqlite` in (gnu packages sqlite) is 3.39.3, below
    ;; chez-sqlite3's floor (3.45.1); the specification picks the newest.
    (inputs (list chez-scheme-at-floor libuv-for-node-lts
                  (specification->package "sqlite")
                  (specification->package "libsodium")
                  bash-minimal))
    (synopsis "Techo, a notes API (spike build)")
    (description "Techo's server and admin CLI, compiled as one Chez program.")
    (home-page "https://github.com/Kiyomi-Computation-Systems/techo")
    (license license:bsd-3)))

(packages->manifest (list techo))
