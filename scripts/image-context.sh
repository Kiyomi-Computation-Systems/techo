#!/bin/sh
# scripts/image-context.sh DEST: copy what the image's program is compiled
# from, and nothing else, into DEST (made afresh), for guix/techo.scm.
# `make image` runs it, on the host, from the checkout's root, and passes
# the Makefile's LIBDIRS, LIBUV_DIR and LIBUV_TREE. It reads the checkout
# and writes only DEST.
#
# DEST mirrors the checkout: techo.sps, src/, each library directory at its
# own path, scripts/compile-program.ss. Two files are DEST's own:
#
#   libdirs    the context's library path, one line: LIBDIRS less the
#              directories below, which the program does not import
#   licenses/  Techo's LICENSE, and each copied library's LICENSE (and
#              NOTICE, where it has one) under the library's name
#
# The library list is LIBDIRS itself, so a library added to the Makefile
# comes with it. Two checks hold it from the other side: the compile fails
# when a directory left out here is imported after all, and guix/techo.scm
# fails when a directory copied here folds nothing into the program.
#
# chez-libuv's place on the path is LIBUV_DIR, the copy `make deps` builds
# its shim in, whose config.sls names this machine's paths. DEST gets a
# fresh copy of LIBUV_TREE there instead (its Makefile, scripts and src),
# so the Guix build makes the shim and config.sls with the store's paths.
#
# It fails on a stray compiled object (*.so, *.wpo) under DEST: Chez would
# load it in place of the source.
set -eu

die() { printf 'image-context: %s\n' "$*" >&2; exit 1; }

[ $# -eq 1 ] || { echo "usage: scripts/image-context.sh DEST" >&2; exit 2; }
: "${LIBDIRS:?LIBDIRS is not set: run it through make image}"
: "${LIBUV_DIR:?LIBUV_DIR is not set: run it through make image}"
: "${LIBUV_TREE:?LIBUV_TREE is not set: run it through make image}"
dest=$1
case $dest in ''|/|.|..) die "DEST '$dest' would be removed whole: name a directory of its own" ;; esac

# On LIBDIRS, and not imported by techo.sps: the test libraries
# ((techo-testing), SRFI-64), chez-curl (the tests' HTTP client),
# chez-websocket, threading and hashing (vendor/akku). Each must be on
# LIBDIRS, or this list is stale.
left_out="tests vendor/chez-curl/src vendor/akku-trees/chez-websocket/src vendor/akku-trees/threading/src build/scheme-libs vendor/akku"

on_path() { # DIR: is DIR an entry of LIBDIRS?
  case ":$LIBDIRS:" in *":$1:"*) return 0 ;; *) return 1 ;; esac
}
for d in $left_out; do
  on_path "$d" || die "$d is left out of the image, but LIBDIRS no longer holds it: update left_out in $0"
done
[ -e LICENSE ] || die "no LICENSE here: run it from the checkout's root"

rm -rf "$dest"
mkdir -p "$dest/licenses" "$dest/scripts"
cp techo.sps "$dest/"
cp scripts/compile-program.ss "$dest/scripts/"
cp LICENSE "$dest/licenses/LICENSE"

# licence NAME DIR: DIR's LICENSE, and its NOTICE when it has one, into
# licenses/NAME.
licence() {
  [ -f "$2/LICENSE" ] || die "$2 has no LICENSE"
  mkdir -p "$dest/licenses/$1"
  cp "$2/LICENSE" "$dest/licenses/$1/LICENSE"
  if [ -f "$2/NOTICE" ]; then cp "$2/NOTICE" "$dest/licenses/$1/NOTICE"; fi
}

path=
old_ifs=$IFS
IFS=:
for d in $LIBDIRS; do
  IFS=$old_ifs
  skip=
  for x in $left_out; do [ "$d" = "$x" ] && skip=1; done
  if [ -z "$skip" ]; then
    case $d in
      "$LIBUV_DIR/src")
        mkdir -p "$dest/$LIBUV_DIR"
        cp -R "$LIBUV_TREE/Makefile" "$LIBUV_TREE/scripts" "$LIBUV_TREE/src" "$dest/$LIBUV_DIR/"
        # make's product, naming this machine's paths; the Guix build
        # writes its own.
        rm -f "$dest/$LIBUV_DIR/src/libuv/private/config.sls"
        licence chez-libuv "$LIBUV_TREE"
        ;;
      src)
        cp -R src "$dest/src"
        ;;
      */src)
        [ -d "$d" ] || die "$d, on LIBDIRS, is not a directory: run make deps (or make submodules and make fetch)"
        mkdir -p "$dest/$d"
        cp -R "$d/." "$dest/$d/"
        lib=${d%/src}
        licence "${lib##*/}" "$lib"
        ;;
      *)
        die "$d, on LIBDIRS, is not a library's src/: say in $0 whether the image needs it"
        ;;
    esac
    path=${path:+$path:}$d
  fi
  IFS=:
done
IFS=$old_ifs
printf '%s\n' "$path" > "$dest/libdirs"

strays=$(find "$dest" -type f \( -name '*.so' -o -name '*.wpo' \))
[ -z "$strays" ] || die "a stray compiled object would be loaded in place of its source: $strays"

echo "image-context: $(find "$dest" -type f | wc -l | tr -d ' ') files, $(du -sh "$dest" | cut -f1) in $dest"
echo "image-context: library path $path"
