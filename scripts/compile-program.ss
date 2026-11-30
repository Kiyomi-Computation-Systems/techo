;;; compile-program.ss LIBDIRS OUT [PROGRAM]: compile PROGRAM (techo.sps)
;;; and every library it imports, and fold them into one file, OUT/techo.so,
;;; which `scheme --program` runs with no library path.
;;;
;;;   scheme --script scripts/compile-program.ss "$(make -s libdirs)" build/program
;;;
;;; LIBDIRS is the library path, colon separated. The libraries' objects go
;;; under OUT/obj, never beside their sources. `make program` runs this; so
;;; does the image's Guix package (guix/techo.scm).
;;;
;;; - One process compiles everything: compile-imported-libraries, and
;;;   generate-wpo-files, which compile-whole-program folds. Without the
;;;   first the fold cannot find a library; without the second there is
;;;   nothing to fold.
;;; - The same sources give the same bytes. Chez names what it generates by
;;;   a session key it draws at random, so two builds would differ. The key
;;;   is set to a fixed string here: `$session-key` is Chez's own internal
;;;   (10.4.1), and `make check-program` fails if two builds differ.
;;;   Nothing compiled apart from this program with the same key may be
;;;   loaded beside it: its names could clash. Techo loads no code at run
;;;   time.
;;; - It fails, with a line, when the fold leaves a library out: the
;;;   program would then want a library path.
(import (chezscheme))

(define args (cdr (command-line)))
(unless (<= 2 (length args) 3)
  (display "usage: compile-program.ss LIBDIRS OUT [PROGRAM]\n" (current-error-port))
  (exit 2))
(define libdirs (car args))
(define out (cadr args))
(define program (if (null? (cddr args)) "techo.sps" (caddr args)))
(define obj (string-append out "/obj"))

(#%$set-top-level-value! '$session-key "techobuild-")

;; mkdir-p : String -> Void. Makes DIR and its parents.
(define (mkdir-p dir)
  (unless (or (string=? dir "") (file-directory? dir))
    (mkdir-p (path-parent dir))
    (mkdir dir)))

;; split : String -> (Listof String), at each colon.
(define (split s)
  (let loop ((i 0) (start 0) (acc '()))
    (cond ((= i (string-length s)) (reverse (cons (substring s start i) acc)))
          ((char=? (string-ref s i) #\:) (loop (+ i 1) (+ i 1) (cons (substring s start i) acc)))
          (else (loop (+ i 1) start acc)))))

;; Each source directory gets an object directory of its own under OUT/obj,
;; by its place in the path: two directories never share one.
(library-directories
 (let loop ((dirs (split libdirs)) (n 0) (acc '()))
   (if (null? dirs)
       (reverse acc)
       (loop (cdr dirs) (+ n 1)
             (cons (cons (car dirs) (string-append obj "/" (number->string n))) acc)))))
(compile-imported-libraries #t)
(generate-wpo-files #t)

(mkdir-p obj)
(compile-program program (string-append obj "/program.so"))
(let ((left (compile-whole-program (string-append obj "/program.wpo")
                                   (string-append out "/techo.so"))))
  (unless (null? left)
    (display "compile-program: the fold left libraries out: " (current-error-port))
    (write left (current-error-port))
    (newline (current-error-port))
    (exit 1)))
