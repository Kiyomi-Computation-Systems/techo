#!r6rs
;;; Prints the API's OpenAPI 3.1.0 description, docs/openapi.yaml's text
;;; (slice 13): (openapi)'s document as (openapi-yaml) writes it, to
;;; standard output, and nothing else. Pure: it reads nothing. `make
;;; openapi` writes the file, and `make check-openapi` fails when the file
;;; is not this text. tests/openapi.sls holds the data;
;;; tests/test-openapi.sps holds it to the build.
(import (rnrs)
        (openapi)
        (openapi-yaml))

(put-string (current-output-port) (yaml-write openapi-document))
(flush-output-port (current-output-port))
