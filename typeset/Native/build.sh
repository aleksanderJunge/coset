#!/bin/bash
# Coset's separate pdfTeX-based helper. GPL-2.0-or-later.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C MACOSX_DEPLOYMENT_TARGET=14.0
cd "$(dirname "$0")"
native="$PWD"
mkdir -p "${COSET_TEX_BUILD:-../.build/native}"
cd "${COSET_TEX_BUILD:-../.build/native}"
base="$PWD"
name=texlive-20250308-source
url="https://ftp.math.utah.edu/pub/tex/historic/systems/texlive/2025/$name.tar.xz"
digest=0837c935488b96cfc8dd79f1298f283b467ab68b4163cee9cb04b79e80195982fdc5ae8a80058dc7d3e99206bfda8b3bdd11340425b08f60cbef70d5a0e22702
if [[ ! -f "$name.tar.xz" ]]; then
    if [[ -f "$native/$name.tar.xz" ]]; then
        cp "$native/$name.tar.xz" .
    else
        curl --fail --location --retry 2 "$url" -o "$name.tar.xz.part"
        mv "$name.tar.xz.part" "$name.tar.xz"
    fi
fi
printf '%s  %s\n' "$digest" "$name.tar.xz" | shasum -a 512 -c -
if [[ ! -f "$name/configure" ]]; then tar -xf "$name.tar.xz"; fi
src="$base/$name"
mkdir -p universal-portable
cd universal-portable
# Keep the checkout and extraction directory out of assertion strings.
# Give libtool a conservative command size even in a restricted build.
export lt_cv_sys_max_cmd_len=65536
flags="-arch x86_64 -arch arm64 -O3 -ffile-prefix-map=$base=. -ffile-prefix-map=$native=Native"
export CFLAGS="$flags -fno-common"
export CXXFLAGS="$flags"
if [[ ! -f texk/web2c/pdftex0.c || ! -f texk/web2c/pdftex ]]; then
    "$src/configure" --disable-all-pkgs --disable-shared --enable-static --enable-web2c \
        --disable-luatex --disable-luahbtex --disable-luajittex --disable-luajithbtex \
        --disable-xetex --disable-tex --disable-etex --disable-ptex --disable-uptex --disable-euptex \
        --disable-hitex --disable-aleph --disable-mp --disable-upmp --disable-pmp --disable-texprof \
        --disable-mf --disable-mflua --disable-mfluajit --disable-web-progs --enable-synctex \
        --disable-tie --disable-otangle --enable-pdftex --without-x --without-system-xpdf \
        --without-system-libpng --without-system-zlib --without-system-kpathsea --without-system-libpaper \
        --disable-missing --enable-silent-rules --prefix="$PWD/install"
    # Skip configuration of TeX Live components that are disabled above.
    for f in Makefile {libs,utils,texk}/Makefile; do
        sed -i '' 's/^CONF_SUBDIRS = .*/CONF_SUBDIRS = $(MAKE_SUBDIRS)/' "$f"
    done
    make -j6
fi
python3 -B "$native/patch.py" "$src" "$PWD"
clang $CFLAGS -Wall -Wextra -c "$native/checkpoint.c" -o checkpoint.o
# LIBS is a link argument, not a dependency in the generated makefile.
touch texk/web2c/pdftexdir/pdftexextra.c
make -j6 -C texk/web2c pdftex LIBS="$PWD/checkpoint.o"
cp texk/web2c/pdftex "$base/coset-tex.new"
cd "$base"
strip -S coset-tex.new
lipo coset-tex.new -verify_arch arm64 x86_64
if grep -aFq -e "$HOME/" -e "$base/" -e "$native/" coset-tex.new; then
    echo 'Private path in native helper' >&2
    exit 1
fi
codesign --force --sign - coset-tex.new
mv coset-tex.new coset-tex
mkdir -p Notices
cp "$src/texk/web2c/pdftexdir/COPYINGv2" Notices/GPL-2.txt
cp "$src/texk/web2c/pdftexdir/README" Notices/pdfTeX.txt
cp "$src/texk/kpathsea/COPYING.LESSERv2" Notices/LGPL-2.1.txt
cp "$src/libs/libpng/libpng-src/LICENSE" Notices/libpng.txt
cp "$src/libs/zlib/zlib-src/LICENSE" Notices/zlib.txt
cp "$src/libs/xpdf/xpdf-src/README" Notices/Xpdf.txt
cp "$native/NOTICE.txt" Notices/Coset.txt
./coset-tex --version
echo "$base/coset-tex"
