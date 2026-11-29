#!r6rs
(import (rnrs) (only (chezscheme) current-time time-second time-nanosecond real-time))
(let ((t (current-time 'time-monotonic)))
  (display (list 'time-monotonic-s (time-second t) 'real-time-ms (real-time))) (newline))
