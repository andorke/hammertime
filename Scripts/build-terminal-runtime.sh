#!/bin/bash
# Offline build of unmodified releases; never downloads or uses Homebrew.
set -euo pipefail
build_sources="$(cd "$(dirname "$0")/../Vendor/terminal-runtime-sources" && pwd)"
build_work="${1:?Usage: build-terminal-runtime.sh NEW_BUILD_DIRECTORY}"
if [[ -e "$build_work" ]]; then
  printf 'Build directory must not exist: %s\n' "$build_work" >&2
  exit 1
fi
mkdir -p "$build_work"
build_work="$(cd "$build_work" && pwd)"
build_prefix="$build_work/prefix"
verify_archive() {
  local archive="$1" expected="$2" actual
  [[ -f "$build_sources/$archive" ]] || { printf 'Missing local archive: %s\n' "$archive" >&2; exit 1; }
  actual="$(shasum -a 256 "$build_sources/$archive")"
  [[ "${actual%% *}" == "$expected" ]] || { printf 'Checksum mismatch: %s\n' "$archive" >&2; exit 1; }
  tar -xf "$build_sources/$archive" -C "$build_work"
}
verify_archive tmux-3.8.tar.gz e79c699c7e949dccd0a4a125e17b8d1261e311b16979dbc8eb34542f3966d82e
verify_archive libevent-2.1.13-stable.tar.gz f7e9383b8c0baa81b687e5b5eecc01beefaf1b19b64151d95ed61647fe7a315c
verify_archive jemalloc-5.4.0.tar.bz2 200776fac271093e7c2f21edd6d62657ecd2be578d9328633f2a86bfa6ef4f1d
export MACOSX_DEPLOYMENT_TARGET=15.0
(
  cd "$build_work/libevent-2.1.13-stable"
  ./configure --prefix="$build_prefix" --disable-shared --disable-openssl --disable-libevent-regress --disable-samples
  make -j4
  make install
)
(
  cd "$build_work/jemalloc-5.4.0"
  ./configure --prefix="$build_prefix" --enable-shared --disable-static --disable-doc --disable-cxx --with-jemalloc-prefix=
  make -j4
  make install
)
(
  cd "$build_work/tmux-3.8"
  CPPFLAGS="-I$build_prefix/include" LDFLAGS="-L$build_prefix/lib" \
    JEMALLOC_CFLAGS="-I$build_prefix/include" JEMALLOC_LIBS="$build_prefix/lib/libjemalloc.dylib" \
    ./configure --prefix="$build_prefix" --disable-utf8proc --enable-jemalloc
  # The release includes the parser. Keep it instead of invoking old system Bison.
  make -o cmd-parse.y -j4
)
mkdir -p "$build_work/runtime/bin" "$build_work/runtime/lib" "$build_work/runtime/licenses"
cp "$build_work/tmux-3.8/tmux" "$build_work/runtime/bin/tmux"
cp "$build_prefix/lib/libjemalloc.2.dylib" "$build_work/runtime/lib/"
cp "$build_work/tmux-3.8/COPYING" "$build_work/runtime/licenses/tmux-COPYING"
cp "$build_work/libevent-2.1.13-stable/LICENSE" "$build_work/runtime/licenses/libevent-LICENSE"
cp "$build_work/jemalloc-5.4.0/COPYING" "$build_work/runtime/licenses/jemalloc-COPYING"
install_name_tool -change "$build_prefix/lib/libjemalloc.2.dylib" \
  '@executable_path/../lib/libjemalloc.2.dylib' "$build_work/runtime/bin/tmux"
install_name_tool -id '@rpath/libjemalloc.2.dylib' "$build_work/runtime/lib/libjemalloc.2.dylib"
codesign --force --sign - "$build_work/runtime/lib/libjemalloc.2.dylib"
codesign --force --sign - "$build_work/runtime/bin/tmux"
codesign --verify --strict "$build_work/runtime/lib/libjemalloc.2.dylib"
codesign --verify --strict "$build_work/runtime/bin/tmux"
"$build_work/runtime/bin/tmux" -V
