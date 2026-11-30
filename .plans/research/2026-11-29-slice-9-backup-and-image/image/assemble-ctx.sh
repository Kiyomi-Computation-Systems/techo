#!/bin/sh
# assemble-ctx.sh DEST: copy the sources Techo's server needs at run time,
# and nothing else, from the checkout into DEST (made afresh). Run from the
# repo root, on the host. Reads the repo; writes only DEST.
set -eu
dest=$1
rm -rf "$dest"; mkdir -p "$dest"
cp techo.sps "$dest/"
cp -R src "$dest/src"
for m in circuit chez-sqlite3 chez-sodium unique-id chez-http-server; do
  mkdir -p "$dest/vendor/$m"; cp -R "vendor/$m/src" "$dest/vendor/$m/src"
done
for t in chez-httparse byte-machine chez-uri jsonparse; do
  mkdir -p "$dest/vendor/akku-trees/$t"; cp -R "vendor/akku-trees/$t/src" "$dest/vendor/akku-trees/$t/src"
done
# chez-libuv: a fresh copy of the fetched tree (not build/chez-libuv, which
# holds the host's shim and a config.sls naming host paths).
mkdir -p "$dest/chez-libuv"
cp -R vendor/akku-trees/chez-libuv/Makefile vendor/akku-trees/chez-libuv/scripts vendor/akku-trees/chez-libuv/src "$dest/chez-libuv/"
rm -f "$dest/chez-libuv/src/libuv/private/config.sls"
cp build/spike-9/image/compile-det.ss "$dest/compile.ss"
find "$dest" -name '*.so' -o -name '*.wpo' | while read -r f; do echo "assemble-ctx: stray object $f" >&2; exit 1; done
echo "assemble-ctx: $(find "$dest" -type f | wc -l) files, $(du -sh "$dest" | cut -f1) in $dest"
