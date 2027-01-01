#!/bin/bash
# LFS Droid: Linux From Scratch 13.1, aarch64, built on a phone. The diet edition.
# Runs inside the Alpine host chroot as root. Resumable: every finished step is
# a line in $LFS/sources/.lfsdroid-state, so a re-run skips straight to the
# first unfinished one. Progress lines for the app look like:
#   @@LFS step <n> <total> <chapter> <name>
#   @@LFS ok <name> | @@LFS fail <name> <code> | @@LFS done
#
# What's different from the book (on purpose, this is a phone):
#  - musl instead of glibc, in the spirit of the musl-LFS forks. It builds in a
#    couple of minutes where glibc took an hour or more.
#  - No cross toolchain, no temporary tools (chapters 5-7 bootstrap). Alpine's
#    own gcc builds musl into $LFS, then every other package is compiled with
#    that same gcc pointed at $LFS as its sysroot (see s_toolwrap), so it all
#    links against the musl in $LFS, never Alpine's copy.
#  - Only what a root shell + fastfetch needs by default. Set WITH_DESKTOP=1 to
#    also build the optional chapter 10 minimal X11 + suckless Tokyo Night
#    desktop (Xvfb + x11vnc + dwm + st + dmenu + JetBrains Mono).
set -o pipefail
BOOK=13.1
BOOK_URL=https://www.linuxfromscratch.org/lfs/downloads/$BOOK-systemd
FASTFETCH_VER=2.69.0
MUSL_VER=1.2.6
NANO_VER=8.6
FORMAT=3

LFS=${LFS:-/mnt/lfs}
SRC=$LFS/sources
STATE=$SRC/.lfsdroid-state
LOGDIR=$SRC/.logs
TOOLS=$SRC/.toolbin                 # lfs-cc: Alpine's gcc aimed at $LFS
export LFS LC_ALL=POSIX
export CC=$TOOLS/lfs-cc CPP="$TOOLS/lfs-cc -E"
export PKG_CONFIG_LIBDIR=$LFS/usr/lib/pkgconfig:$LFS/usr/share/pkgconfig PKG_CONFIG_SYSROOT_DIR=$LFS
export ACLOCAL_PATH=$LFS/usr/share/aclocal:/usr/share/aclocal
export MAKEFLAGS="-j${JOBS:-$(nproc)}"
export PATH=$TOOLS:/usr/bin:/usr/sbin:/bin:/sbin
export FORCE_UNSAFE_CONFIGURE=1     # root the whole way; the book uses an lfs user
umask 022

is_done() { [ -f "$STATE" ] && grep -qx "$1" "$STATE"; }
mark() { echo "$1" >> "$STATE"; }
tb() { ls "$SRC"/$1-[0-9]*.tar.* 2>/dev/null | grep -v -e docs -e html -e '\.patch' | head -n1; }
ver() { basename "$(tb "$1")" | sed -E "s/^$1-//; s/\.tar\..*//"; }

# ---------------------------------------------------------------- the plan
# chapter:name:tarball-prefix:function   (tarball "-" = no source)
PLAN="
4:layout:-:s_layout
4:sources:-:s_sources
5:toolwrap:-:s_toolwrap
5:linux-headers:linux:s_headers
5:musl:musl:s_musl
6:zlib:zlib:s_zlib
6:ncurses:ncurses:s_ncurses
6:bash:bash:s_bash
6:coreutils:coreutils:s_coreutils
6:grep:grep:s_std
6:sed:sed:s_std
6:gawk:gawk:s_gawk
6:findutils:findutils:s_findutils
6:diffutils:diffutils:s_diffutils
6:tar:tar:s_std
6:gzip:gzip:s_std
6:xz:xz:s_xz
6:file:file:s_file
6:less:less:s_std
6:util-linux:util-linux:s_utillinux
6:procps-ng:procps-ng:s_procps
6:nano:nano:s_nano
6:iana-etc:iana-etc:s_iana
7:config:-:s_config
9:fastfetch:fastfetch:s_fastfetch
9:strip:-:s_strip
9:check:-:s_check
"

# Optional chapter 10: headless Xvfb + x11vnc + suckless Tokyo Night desktop.
DESKTOP_PLAN="
10:desktop-prep:-:s_desktop_prep
10:desktop-sources:-:s_desktop_sources
10:util-macros:util-macros:s_std
10:xorgproto:xorgproto:s_xorgproto
10:xtrans:xtrans:s_std
10:libXau:libXau:s_xlib
10:libXdmcp:libXdmcp:s_xlib
10:xcb-proto:xcb-proto:s_xcbproto
10:libxcb:libxcb:s_libxcb
10:libX11:libX11:s_libx11
10:libXext:libXext:s_xlib
10:libXrender:libXrender:s_xlib
10:libXfixes:libXfixes:s_xlib
10:libXi:libXi:s_xlib
10:libXtst:libXtst:s_xlib
10:expat:expat:s_expat
10:freetype:freetype:s_freetype
10:fontconfig:fontconfig:s_fontconfig
10:libXft:libXft:s_xlib
10:libfontenc:libfontenc:s_xlib
10:libXfont2:libXfont2:s_libxfont2
10:pixman:pixman:s_pixman
10:libxkbfile:libxkbfile:s_xlib
10:xkbcomp:xkbcomp:s_xlib
10:xkeyboard-config:xkeyboard-config:s_xkbconfig
10:libmd:libmd:s_xlib
10:xorg-server:xorg-server:s_xserver
10:libvncserver:libvncserver:s_libvncserver
10:x11vnc:x11vnc:s_x11vnc
10:dwm:dwm:s_dwm
10:st:st:s_st
10:dmenu:dmenu:s_dmenu
10:desktop-config:-:s_desktop_config
10:desktop-strip:-:s_desktop_strip
10:desktop-check:-:s_desktop_check
"

# Sources we actually use out of the book's wget-list.
PKGS="linux zlib ncurses bash coreutils grep sed gawk findutils diffutils tar gzip xz file less util-linux procps-ng iana-etc"

# Pure-C X11 + VNC + suckless + font tarballs for chapter 10.
DESKTOP_URLS="
https://xorg.freedesktop.org/releases/individual/util/util-macros-1.20.2.tar.xz
https://xorg.freedesktop.org/releases/individual/proto/xorgproto-2024.1.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/xtrans-1.5.2.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXau-1.0.12.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXdmcp-1.1.5.tar.xz
https://xorg.freedesktop.org/releases/individual/proto/xcb-proto-1.17.0.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libxcb-1.17.0.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libX11-1.8.10.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXext-1.3.6.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXrender-0.9.11.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXfixes-6.0.1.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXi-1.8.2.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXtst-1.2.5.tar.xz
https://github.com/libexpat/libexpat/releases/download/R_2_6_4/expat-2.6.4.tar.xz
https://download-mirror.savannah.gnu.org/releases/freetype/freetype-2.13.3.tar.xz
https://www.freedesktop.org/software/fontconfig/release/fontconfig-2.15.0.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXft-2.3.8.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libfontenc-1.1.8.tar.xz
https://xorg.freedesktop.org/releases/individual/lib/libXfont2-2.0.7.tar.xz
https://cairographics.org/releases/pixman-0.44.2.tar.gz
https://xorg.freedesktop.org/releases/individual/lib/libxkbfile-1.1.3.tar.xz
https://xorg.freedesktop.org/releases/individual/app/xkbcomp-1.4.7.tar.xz
https://xorg.freedesktop.org/releases/individual/data/xkeyboard-config/xkeyboard-config-2.43.tar.xz
https://libbsd.freedesktop.org/releases/libmd-1.1.0.tar.xz
https://xorg.freedesktop.org/releases/individual/xserver/xorg-server-21.1.15.tar.xz
https://github.com/LibVNC/libvncserver/archive/refs/tags/LibVNCServer-0.9.14.tar.gz
https://github.com/LibVNC/x11vnc/archive/refs/tags/0.9.16.tar.gz
https://dl.suckless.org/dwm/dwm-6.5.tar.gz
https://dl.suckless.org/st/st-0.9.2.tar.gz
https://dl.suckless.org/tools/dmenu-5.3.tar.gz
https://github.com/JetBrains/JetBrainsMono/releases/download/v2.304/JetBrainsMono-2.304.zip
"

# ---------------------------------------------------------------- helpers
# Host and target are both aarch64 musl, so plain native configures work:
# test programs link against $LFS's musl and run fine on the Alpine host.
std_cfg() { ./configure --prefix=/usr "$@"; }
s_std() { std_cfg && make && make DESTDIR=$LFS install; }
s_xlib() { std_cfg --disable-static "$@" && make && make DESTDIR=$LFS install && find $LFS/usr/lib -name '*.la' -delete; }

write_cmake_tc() {
  cat > tc.cmake <<T
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)
set(CMAKE_SYSROOT $LFS)
set(CMAKE_C_COMPILER $TOOLS/lfs-cc)
set(CMAKE_FIND_ROOT_PATH $LFS)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
T
}

# ---------------------------------------------------------------- chapter 4
s_layout() {
  mkdir -pv $LFS/{etc,var,sources,root,tmp,dev,proc,sys,run} $LFS/usr/{bin,lib,sbin,include}
  for i in bin lib sbin; do [ -e $LFS/$i ] || ln -sv usr/$i $LFS/$i; done
  ln -sfv lib $LFS/usr/lib64; ln -sfv usr/lib $LFS/lib64 2>/dev/null; true
}
s_sources() {
  cd $SRC
  wget -nv -O wget-list $BOOK_URL/wget-list && wget -nv -O md5sums $BOOK_URL/md5sums || return 1
  local re; re=$(echo $PKGS | sed 's/ /|/g')
  grep -E "/($re)-[0-9][^/]*\.tar\." wget-list > wget-list.droid
  echo "https://musl.libc.org/releases/musl-$MUSL_VER.tar.gz" >> wget-list.droid
  echo "https://www.nano-editor.org/dist/v${NANO_VER%%.*}/nano-$NANO_VER.tar.xz" >> wget-list.droid
  echo "https://github.com/fastfetch-cli/fastfetch/archive/refs/tags/$FASTFETCH_VER.tar.gz" >> wget-list.droid
  local n=0 t f; t=$(wc -l < wget-list.droid)
  while read -r url; do
    n=$((n+1)); f=${url##*/}
    case $url in *fastfetch*) f=fastfetch-$FASTFETCH_VER.tar.gz;; esac
    echo "@@LFS fetch $n $t $f"
    [ -s "$f" ] && continue
    wget -nv -c -O "$f.part" "$url" && mv "$f.part" "$f" || { echo "download failed: $url"; return 1; }
  done < wget-list.droid
  # Only check the book's files we fetched.
  sed 's@.*/@@' wget-list.droid | grep -Fwf - md5sums | md5sum -c --quiet
}

# ---------------------------------------------------------------- chapter 5
# The whole "toolchain": Alpine's gcc, told to take headers, crt files and libc
# from $LFS and to use the static libgcc (Alpine's libgcc_s isn't in $LFS).
# --sysroot only moves the headers: Alpine's gcc finds crt files and libc
# relative to itself (= Alpine's /usr/lib), hence -B/-L. Its default loader,
# /lib/ld-musl-aarch64.so.1, is the same path in $LFS.
s_toolwrap() {
  mkdir -p $TOOLS
  cat > $TOOLS/lfs-cc <<W
#!/bin/sh
case " \$* " in *" -E "*|*" -c "*|*" -S "*|*" -M "*) exec gcc --sysroot=$LFS "\$@";; esac
exec gcc --sysroot=$LFS -B$LFS/usr/lib -L$LFS/usr/lib -static-libgcc -Wl,-rpath-link,$LFS/usr/lib "\$@"
W
  chmod 755 $TOOLS/lfs-cc
  # Alpine's gcc spec pulls in -lssp_nonshared; musl has the real stack
  # protector, so an empty one keeps the linker happy.
  mkdir -p $LFS/usr/lib; ar rc $LFS/usr/lib/libssp_nonshared.a
}
s_headers() {
  make mrproper && make ARCH=arm64 headers &&
  find usr/include -type f ! -name '*.h' -delete && cp -r usr/include $LFS/usr
}
s_musl() {
  # musl builds with -nostdinc/-nostdlib, so plain Alpine gcc is all it needs.
  ./configure --prefix=/usr --syslibdir=/usr/lib --disable-static CC=gcc &&
  make && make DESTDIR=$LFS install || return 1
  ln -sfv ../lib/libc.so $LFS/usr/bin/ldd
  # Sanity check, like the book's: does lfs-cc link against OUR musl?
  local log=$LFS/tmp/sanity.log
  mkdir -p $LFS/tmp
  echo 'int main(){return 0;}' | lfs-cc -x c - -o $LFS/tmp/sanity -Wl,-t > $log 2>&1 || { cat $log; return 1; }
  grep -q "^$LFS/.*crt1\.o" $log && grep -q "^$LFS/.*libc\.so" $log &&
  ! grep -E '^/(usr/)?lib/(libc|crt1)' $log &&
  readelf -l $LFS/tmp/sanity | grep -q 'ld-musl-aarch64.so.1' || { echo "toolchain sanity check failed"; cat $log; return 1; }
  rm -f $LFS/tmp/sanity $log
}

# ---------------------------------------------------------------- chapter 6
s_zlib() { ./configure --prefix=/usr && make && make DESTDIR=$LFS install && rm -f $LFS/usr/lib/libz.a; }
s_ncurses() {
  std_cfg --mandir=/usr/share/man --with-shared --without-normal --without-debug --without-cxx --without-cxx-binding \
    --without-ada --without-manpages --disable-stripping --enable-pc-files --with-pkg-config-libdir=/usr/lib/pkgconfig AWK=gawk &&
  make && make DESTDIR=$LFS install || return 1
  for lib in ncurses form panel menu; do ln -sfv lib${lib}w.so $LFS/usr/lib/lib${lib}.so; ln -sfv ${lib}w.pc $LFS/usr/lib/pkgconfig/${lib}.pc; done
  ln -sfv libncursesw.so $LFS/usr/lib/libcurses.so
  sed -e 's/^#if.*XOPEN.*$/#if 1/' -i $LFS/usr/include/curses.h
}
s_bash() { std_cfg --without-bash-malloc --disable-nls && make && make DESTDIR=$LFS install && ln -sfv bash $LFS/usr/bin/sh; }
s_coreutils() {
  std_cfg --disable-nls --enable-install-program=hostname --enable-no-install-program=kill,uptime &&
  make && make DESTDIR=$LFS install && mv -v $LFS/usr/bin/chroot $LFS/usr/sbin
}
s_gawk() { sed -i 's/extras//' Makefile.in; std_cfg --disable-nls && make && make DESTDIR=$LFS install; }
s_findutils() { std_cfg --disable-nls --localstatedir=/var/lib/locate && make && make DESTDIR=$LFS install; }
s_diffutils() { std_cfg --disable-nls && make && make DESTDIR=$LFS install; }
s_xz() { std_cfg --disable-static --disable-nls --disable-doc && make && make DESTDIR=$LFS install && rm -fv $LFS/usr/lib/liblzma.la; }
s_file() {
  # Native build, so the freshly built file compiles its own magic database.
  std_cfg --disable-libseccomp && make && make DESTDIR=$LFS install && rm -fv $LFS/usr/lib/libmagic.la
}
s_utillinux() {
  # Just the everyday tools, no daemons, no logins, no python.
  std_cfg --libdir=/usr/lib --runstatedir=/run --disable-all-programs --disable-nls --disable-static \
    --enable-libblkid --enable-libmount --enable-libsmartcols --enable-libuuid \
    --enable-lsblk --enable-findmnt --enable-mount --enable-dmesg --enable-uuidgen --enable-more \
    --without-python --without-systemd --without-udev --without-tinfo --without-readline \
    --disable-makeinstall-chown --disable-makeinstall-setuid &&
  make && make DESTDIR=$LFS install && find $LFS/usr/lib -name 'lib*.la' -delete
}
s_procps() {
  # musl has no real utmp, so w is useless; drop it like Alpine does.
  std_cfg --disable-static --disable-kill --disable-nls --without-systemd --enable-watch8bit --disable-w &&
  make && make DESTDIR=$LFS install && rm -fv $LFS/usr/lib/libproc2.la
}
s_nano() { std_cfg --sysconfdir=/etc --disable-nls --enable-utf8 && make && make DESTDIR=$LFS install; }
s_iana() { cp services protocols $LFS/etc; }

# ---------------------------------------------------------------- chapter 7: the base files
s_config() {
  mkdir -pv $LFS/{home,mnt,opt,srv} $LFS/var/{cache,lib,log,tmp} $LFS/usr/share/zoneinfo
  install -dv -m 0750 $LFS/root; install -dv -m 1777 $LFS/tmp $LFS/var/tmp
  ln -sfv /run $LFS/var/run; ln -sfv /proc/self/mounts $LFS/etc/mtab
  printf '127.0.0.1 localhost lfs\n::1 localhost\n' > $LFS/etc/hosts
  printf 'root:x:0:0:root:/root:/bin/bash\nbin:x:1:1:bin:/dev/null:/usr/bin/false\nnobody:x:65534:65534:Unprivileged User:/dev/null:/usr/bin/false\n' > $LFS/etc/passwd
  printf 'root:x:0:\nbin:x:1:\nsys:x:2:\ntty:x:5:\ndaemon:x:6:\ndisk:x:8:\nutmp:x:13:\nwheel:x:97:\nusers:x:999:\nnogroup:x:65534:\n' > $LFS/etc/group
  # musl's answer to ld.so.conf
  printf '/usr/lib\n/usr/local/lib\n/opt/lib\n' > $LFS/etc/ld-musl-aarch64.path
  # Time zone data is just data; the host's tzdata is the same upstream release.
  cp -a /usr/share/zoneinfo/. $LFS/usr/share/zoneinfo/ 2>/dev/null
  ln -sfv /usr/share/zoneinfo/${TZ:-UTC} $LFS/etc/localtime
  echo lfs > $LFS/etc/hostname
  branding
  cat > $LFS/etc/profile <<'P'
export LANG=C.UTF-8
export PATH=/usr/bin:/usr/sbin
export PS1='\[\e[38;2;187;154;247m\]\u@lfs\[\e[0m\]:\[\e[38;2;122;162;247m\]\w\[\e[0m\]\$ '
P
  printf 'source /etc/profile\n' > $LFS/root/.bashrc
  printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > $LFS/etc/resolv.conf
  printf '# no kernel, no bootloader: this LFS lives in a chroot on a phone\n' > $LFS/etc/fstab
}

# ---------------------------------------------------------------- extras
s_fastfetch() {
  write_cmake_tc
  # Fastfetch's optional GUI/GPU bits have nothing to find in here; zlib is there.
  # IS_MUSL skips the glibc-only bits (execinfo backtraces and friends).
  PKG_CONFIG_LIBDIR=$LFS/usr/lib/pkgconfig PKG_CONFIG_SYSROOT_DIR=$LFS \
  cmake -B build -G Ninja -DCMAKE_TOOLCHAIN_FILE=$PWD/tc.cmake -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr \
    -DBUILD_TESTS=OFF -DBUILD_FLASHFETCH=OFF -DENABLE_SYSTEM_YYJSON=OFF -DIS_MUSL=ON -DENABLE_EMBEDDED_PCIIDS=OFF \
    -DCMAKE_JOB_POOLS=j=${JOBS:-$(nproc)} -DCMAKE_JOB_POOL_COMPILE=j &&
  cmake --build build && DESTDIR=$LFS cmake --install build
}
is_elf() { [ "$(head -c4 "$1" 2>/dev/null | tail -c3)" = ELF ]; }
strip_elves() {  # strip_elves <strip flags> -- <dir>...: ELF files only, never fatal
  local flags=$1 f; shift
  local dirs=(); for d in "$@"; do [ -d "$d" ] && dirs+=("$d"); done
  [ ${#dirs[@]} -gt 0 ] || return 0
  find "${dirs[@]}" -type f -print 2>/dev/null | while IFS= read -r f; do
    if [ "$flags" = lib ]; then case $f in *.so|*.so.*) ;; *) continue ;; esac; fi
    is_elf "$f" || continue
    if [ "$flags" = lib ]; then strip --strip-unneeded "$f"; else strip --strip-all "$f"; fi 2>/dev/null || echo "  (left unstripped: ${f#$LFS})"
  done || true
  return 0
}
s_strip() {
  # From the host: there are no binutils inside this LFS. Scripts (ldd's
  # friends, *-config, shell wrappers) aren't ELF and get skipped, and a strip
  # that still balks only leaves that one file as it was. Safe to re-run.
  strip_elves lib $LFS/usr/lib || true
  strip_elves bin $LFS/usr/bin $LFS/usr/sbin $LFS/usr/libexec || true
  rm -rf $LFS/usr/share/{doc,info,man,locale}/* $LFS/usr/lib/libssp_nonshared.a || true
  echo "stripped: $(du -sh $LFS --exclude=sources 2>/dev/null | cut -f1) without sources"
}
s_check() {
  # Host side first: bash must ask for musl's loader, and the loader must be there.
  readelf -l $LFS/usr/bin/bash | grep -q 'ld-musl-aarch64.so.1' || { echo "bash isn't linked against musl"; return 1; }
  [ -e $LFS/lib/ld-musl-aarch64.so.1 ] || { echo "missing /lib/ld-musl-aarch64.so.1"; return 1; }
  enter_lfs
  # musl's ldd prints the loader as its PT_INTERP, "/lib/ld-musl-aarch64.so.1 (0x...)".
  chroot $LFS /usr/bin/env -i HOME=/root PATH=/usr/bin:/usr/sbin /bin/bash -c '
    out=$(ldd /usr/bin/bash 2>&1); echo "$out"
    case $out in *ld-musl-aarch64.so.1*) ;; *) echo "ldd: no musl loader"; exit 1 ;; esac
    ls / >/dev/null || exit 1
    fastfetch --pipe --logo none --structure Title:Separator:OS:Kernel:Shell:Memory || exit 1'
}

# ---------------------------------------------------------------- chapter 10: optional graphical desktop
s_desktop_prep() {
  # Re-create lfs-cc and libssp_nonshared.a in case base s_strip already ran.
  s_toolwrap
  mkdir -p $LFS/usr/share/fonts/TTF $LFS/usr/share/X11/xkb $LFS/var/cache/fontconfig
}

s_desktop_sources() {
  cd $SRC
  local urls=() u
  for u in $DESKTOP_URLS; do urls+=("$u"); done
  local n=0 t=${#urls[@]} f
  for u in "${urls[@]}"; do
    n=$((n+1)); f=${u##*/}
    case $u in
      *LibVNCServer-*) f=libvncserver-${f#LibVNCServer-};;
      */x11vnc/archive/*) f=x11vnc-$f;;
    esac
    echo "@@LFS fetch $n $t $f"
    [ -s "$f" ] && continue
    wget -nv -c -O "$f.part" "$u" && mv "$f.part" "$f" || { echo "download failed: $u"; return 1; }
  done
}

s_xorgproto() {
  meson setup build --prefix=/usr --buildtype=release &&
  ninja -C build && DESTDIR=$LFS ninja -C build install
}
s_xcbproto() { PYTHON=python3 std_cfg && make && make DESTDIR=$LFS install; }
s_libxcb() {
  local pypath; pypath=$(echo $LFS/usr/lib/python*/site-packages)
  PYTHONPATH="$pypath" std_cfg --disable-static --without-doxygen --disable-devel-docs &&
  make XCBPROTO_XCBPYTHONDIR="$pypath" && make XCBPROTO_XCBPYTHONDIR="$pypath" DESTDIR=$LFS install && find $LFS/usr/lib -name '*.la' -delete
}
s_libx11() {
  CC_FOR_BUILD=gcc std_cfg --disable-static --disable-specs --without-xmlto --without-fop --enable-malloc0returnsnull=no &&
  make && make DESTDIR=$LFS install && find $LFS/usr/lib -name '*.la' -delete
}
s_expat() {
  std_cfg --disable-static --without-docbook --without-examples --without-tests &&
  make && make DESTDIR=$LFS install && find $LFS/usr/lib -name '*.la' -delete
}
s_freetype() {
  std_cfg --disable-static --without-harfbuzz --without-bzip2 --without-png --without-brotli &&
  make && make DESTDIR=$LFS install && find $LFS/usr/lib -name '*.la' -delete
}
s_fontconfig() {
  std_cfg --sysconfdir=/etc --localstatedir=/var --disable-static --disable-docs --disable-nls --disable-cache-build &&
  make && make DESTDIR=$LFS install && find $LFS/usr/lib -name '*.la' -delete
}
s_libxfont2() {
  std_cfg --disable-static --disable-devel-docs --enable-builtins --without-bzip2 &&
  make && make DESTDIR=$LFS install && find $LFS/usr/lib -name '*.la' -delete
}
s_pixman() {
  meson setup build --prefix=/usr --libdir=lib --buildtype=release \
    -Dtests=disabled -Ddemos=disabled -Dlibpng=disabled -Dgtk=disabled &&
  ninja -C build && DESTDIR=$LFS ninja -C build install
}
s_xkbconfig() {
  meson setup build --prefix=/usr --buildtype=release -Dxorg-rules-symlinks=true -Dnls=false &&
  ninja -C build && DESTDIR=$LFS ninja -C build install
}
s_xserver() {
  # Headless Xvfb only: pure C, no GLX/DRM/udev/systemd, SHA1 via libmd.
  meson setup build --prefix=/usr --libdir=lib --buildtype=release \
    -Dxvfb=true -Dxorg=false -Dxnest=false -Dxephyr=false -Ddefault_font_path=built-ins \
    -Dglx=false -Dglamor=false -Ddri1=false -Ddri2=false -Ddri3=false -Ddrm=false \
    -Dudev=false -Dudev_kms=false -Dhal=false -Dsystemd_logind=false -Dsuid_wrapper=false \
    -Dxcsecurity=false -Dxselinux=false -Dsecure-rpc=false -Dsha1=libmd \
    -Ddocs=false -Ddevel-docs=false -Ddocs-pdf=false \
    -Dlisten_tcp=false -Dlisten_unix=true -Dlisten_local=true \
    -Dxkb_bin_dir=/usr/bin -Dxkb_dir=/usr/share/X11/xkb -Dxkb_output_dir=/tmp &&
  ninja -C build && DESTDIR=$LFS ninja -C build install
}
s_libvncserver() {
  write_cmake_tc
  PKG_CONFIG_LIBDIR=$LFS/usr/lib/pkgconfig PKG_CONFIG_SYSROOT_DIR=$LFS \
  cmake -B build -G Ninja -DCMAKE_TOOLCHAIN_FILE=$PWD/tc.cmake -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=ON \
    -DWITH_GNUTLS=OFF -DWITH_OPENSSL=OFF -DWITH_GCRYPT=OFF -DWITH_PNG=OFF -DWITH_JPEG=OFF \
    -DWITH_LZO=OFF -DWITH_SASL=OFF -DWITH_SYSTEMD=OFF -DWITH_WEBSOCKETS=OFF \
    -DWITH_TIGHTVNC_FILETRANSFER=OFF -DWITH_GTK=OFF -DWITH_FFMPEG=OFF \
    -DWITH_EXAMPLES=OFF -DWITH_TESTS=OFF \
    -DCMAKE_JOB_POOLS=j=${JOBS:-$(nproc)} -DCMAKE_JOB_POOL_COMPILE=j &&
  cmake --build build && DESTDIR=$LFS cmake --install build
}
s_x11vnc() {
  [ -x ./configure ] || autoreconf -fi
  CFLAGS="-O2 -Wno-implicit-function-declaration -Wno-int-conversion" \
  std_cfg --with-system-libvncserver --without-ssl --without-crypto --without-crypt \
    --without-avahi --without-jpeg --without-png --without-xinerama --without-xrandr \
    --without-xdamage --without-xfixes --without-xcomposite --without-xrecord \
    --without-dpms --without-fbpm --without-uinput --without-mac-opengl &&
  make && make DESTDIR=$LFS install
}
s_dwm() {
  cp config.def.h config.h
  # Tokyo Night palette + JetBrains Mono + Super (Mod4) as MODKEY.
  sed -i \
    -e 's|monospace:size=10|JetBrains Mono:size=11|g' \
    -e 's|#222222|#1a1b26|g' \
    -e 's|#444444|#414868|g' \
    -e 's|#bbbbbb|#c0caf5|g' \
    -e 's|#eeeeee|#1a1b26|g' \
    -e 's|#005577|#7aa2f7|g' \
    -e 's|\[SchemeSel\].*= { col_gray4, col_cyan,  col_cyan  }|[SchemeSel]  = { col_gray4, col_cyan,  "#bb9af7" }|' \
    -e 's|#define MODKEY Mod1Mask|#define MODKEY Mod4Mask|' \
    config.h
  make CC="$TOOLS/lfs-cc" PREFIX=/usr X11INC="$LFS/usr/include" X11LIB="$LFS/usr/lib" \
    FREETYPEINC="$LFS/usr/include/freetype2" XINERAMAFLAGS="" XINERAMALIBS="" &&
  make PREFIX=/usr DESTDIR=$LFS install
}
s_st() {
  cp config.def.h config.h
  # Patch font + Tokyo Night 16-color palette into st 0.9.2 config.h.
  sed -i 's|Liberation Mono:pixelsize=12:antialias=true:autohint=true|JetBrains Mono:pixelsize=15:antialias=true:autohint=true|' config.h
  awk '
    /static const char \*colorname\[\] = \{/ {
      print "static const char *colorname[] = {"
      print "	\"#15161e\", \"#f7768e\", \"#9ece6a\", \"#e0af68\", \"#7aa2f7\", \"#bb9af7\", \"#7dcfff\", \"#a9b1d6\","
      print "	\"#414868\", \"#f7768e\", \"#9ece6a\", \"#e0af68\", \"#7aa2f7\", \"#bb9af7\", \"#7dcfff\", \"#c0caf5\","
      print "	[255] = 0,"
      print "	\"#1a1b26\", \"#c0caf5\", \"#7aa2f7\","
      print "};"
      skip = 1; next
    }
    skip && /^\};/ { skip = 0; next }
    !skip { print }
  ' config.h > config.h.tmp && mv config.h.tmp config.h
  sed -i \
    -e 's|^unsigned int defaultfg = .*;|unsigned int defaultfg = 257;|' \
    -e 's|^unsigned int defaultbg = .*;|unsigned int defaultbg = 256;|' \
    -e 's|^unsigned int defaultcs = .*;|unsigned int defaultcs = 258;|' \
    -e 's|^static unsigned int defaultrcs = .*;|static unsigned int defaultrcs = 256;|' \
    config.h
  make CC="$TOOLS/lfs-cc" PREFIX=/usr X11INC="$LFS/usr/include" X11LIB="$LFS/usr/lib" \
    PKG_CONFIG=pkg-config TIC=true &&
  make PREFIX=/usr DESTDIR=$LFS install TIC=true
}
s_dmenu() {
  cp config.def.h config.h
  sed -i \
    -e 's|monospace:size=10|JetBrains Mono:size=11|g' \
    -e 's|\[SchemeNorm\] = { "#bbbbbb", "#222222" }|[SchemeNorm] = { "#c0caf5", "#1a1b26" }|' \
    -e 's|\[SchemeSel\] = { "#eeeeee", "#005577" }|[SchemeSel] = { "#1a1b26", "#7aa2f7" }|' \
    -e 's|\[SchemeOut\] = { "#000000", "#00ffff" }|[SchemeOut] = { "#1a1b26", "#bb9af7" }|' \
    config.h
  make CC="$TOOLS/lfs-cc" PREFIX=/usr X11INC="$LFS/usr/include" X11LIB="$LFS/usr/lib" \
    FREETYPEINC="$LFS/usr/include/freetype2" XINERAMAFLAGS="" XINERAMALIBS="" &&
  make PREFIX=/usr DESTDIR=$LFS install
}
s_desktop_config() {
  # Install JetBrains Mono TTFs.
  mkdir -p $LFS/usr/share/fonts/TTF
  local z; z=$(ls $SRC/JetBrainsMono-*.zip 2>/dev/null | head -n1)
  if [ -n "$z" ]; then
    unzip -qo -j "$z" 'fonts/ttf/JetBrainsMono-Regular.ttf' 'fonts/ttf/JetBrainsMono-Bold.ttf' \
      'fonts/ttf/JetBrainsMono-Italic.ttf' 'fonts/ttf/JetBrainsMono-BoldItalic.ttf' -d $LFS/usr/share/fonts/TTF/
  fi
  # Minimal Xlib helper to set root background colour and dwm status bar text (avoids xsetroot/libXmu/libXt).
  cat > lfs-setroot.c <<'C'
#include <X11/Xlib.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv) {
  Display *d = XOpenDisplay(NULL);
  if (!d) return 1;
  Window r = DefaultRootWindow(d);
  for (int i = 1; i + 1 < argc; i += 2) {
    if (strcmp(argv[i], "-bg") == 0) {
      XSetWindowBackground(d, r, strtoul(argv[i + 1], NULL, 16));
      XClearWindow(d, r);
    } else if (strcmp(argv[i], "-name") == 0) {
      XStoreName(d, r, argv[i + 1]);
    }
  }
  XFlush(d);
  XCloseDisplay(d);
  return 0;
}
C
  $TOOLS/lfs-cc -O2 lfs-setroot.c -lX11 -o $LFS/usr/bin/lfs-setroot
  desktop_script
  enter_lfs
  chroot $LFS /usr/bin/env -i HOME=/root PATH=/usr/bin:/usr/sbin /usr/bin/fc-cache -f
}
s_desktop_strip() { s_strip; }
s_desktop_check() {
  local bin
  for bin in Xvfb x11vnc dwm st dmenu lfs-setroot; do
    [ -x "$LFS/usr/bin/$bin" ] || { echo "missing /usr/bin/$bin"; return 1; }
    readelf -l "$LFS/usr/bin/$bin" | grep -q 'ld-musl-aarch64.so.1' || { echo "$bin isn't linked against musl"; return 1; }
  done
  [ -x "$LFS/usr/bin/lfs-desktop" ] || { echo "missing /usr/bin/lfs-desktop"; return 1; }
  enter_lfs
  chroot $LFS /usr/bin/env -i HOME=/root PATH=/usr/bin:/usr/sbin /bin/bash -c '
    for bin in Xvfb x11vnc dwm st dmenu; do
      ldd "/usr/bin/$bin" | grep -q "ld-musl-aarch64.so.1" || { echo "ldd failed for $bin"; exit 1; }
    done
    fc-list : family | grep -qi "JetBrains Mono" || echo "warn: JetBrains Mono not in fc-list"
    echo "desktop binaries ok"'
}

# Installs/refreshes /usr/bin/lfs-desktop inside $LFS so updates reach existing trees.
desktop_script() {
  cat > $LFS/usr/bin/lfs-desktop <<'D'
#!/bin/sh
# Headless Tokyo Night dwm desktop on :1, exposed over localhost-only VNC.
# Usage: lfs-desktop [WIDTHxHEIGHT] [PORT]
set -u
GEOM="${1:-720x1280}"
PORT="${2:-5901}"
DISP=":1"

cleanup() {
  for p in "${VNC_PID:-}" "${STATUS_PID:-}" "${DWM_PID:-}" "${XVFB_PID:-}"; do
    [ -n "$p" ] && kill "$p" 2>/dev/null
  done
  rm -f /tmp/.X1-lock /tmp/.X11-unix/X1
}
trap cleanup EXIT INT TERM

mkdir -p /tmp/.X11-unix
chmod 1777 /tmp /tmp/.X11-unix
rm -f /tmp/.X1-lock /tmp/.X11-unix/X1

Xvfb "$DISP" -screen 0 "${GEOM}x24" -nolisten tcp -noreset >/tmp/xvfb.log 2>&1 &
XVFB_PID=$!

i=0
while [ ! -S /tmp/.X11-unix/X1 ] && [ $i -lt 50 ]; do
  kill -0 "$XVFB_PID" 2>/dev/null || { cat /tmp/xvfb.log; exit 1; }
  sleep 0.1
  i=$((i + 1))
done
[ -S /tmp/.X11-unix/X1 ] || { echo "Xvfb failed to start"; cat /tmp/xvfb.log; exit 1; }

export DISPLAY="$DISP"
export HOME=/root
export PATH=/usr/bin:/usr/sbin
export TERM=xterm-256color

[ -x /usr/bin/lfs-setroot ] && lfs-setroot -bg 1a1b26 -name "LFS 13.1 · dwm"

(
  while kill -0 "$XVFB_PID" 2>/dev/null; do
    t=$(date +%H:%M 2>/dev/null || echo "")
    [ -x /usr/bin/lfs-setroot ] && lfs-setroot -name "LFS 13.1 · $t" 2>/dev/null
    sleep 15
  done
) &
STATUS_PID=$!

dwm >/tmp/dwm.log 2>&1 &
DWM_PID=$!

# Open a welcome st terminal running fastfetch so the desktop isn't an empty screen.
sleep 0.3
st -e /bin/bash -lc 'fastfetch; exec /bin/bash --login' >/tmp/st.log 2>&1 &

x11vnc -display "$DISP" -rfbport "$PORT" -listen 127.0.0.1 -localhost -nopw \
  -forever -shared -noxdamage -noxfixes -noxrecord -ncache 0 &
VNC_PID=$!
wait "$VNC_PID"
D
  chmod 755 $LFS/usr/bin/lfs-desktop
}

# os-release + fastfetch look; rerun on every shell so old trees pick up changes
branding() {
  printf 'NAME="Linux From Scratch"\nVERSION="%s"\nVERSION_ID="%s"\nID=lfs\nPRETTY_NAME="Linux From Scratch %s"\n' "$BOOK" "$BOOK" "$BOOK" > $LFS/etc/os-release
  echo "$BOOK" > $LFS/etc/lfs-release
  printf 'DISTRIB_ID="Linux From Scratch"\nDISTRIB_RELEASE="%s"\nDISTRIB_DESCRIPTION="Linux From Scratch %s"\n' "$BOOK" "$BOOK" > $LFS/etc/lsb-release
  mkdir -p $LFS/etc/xdg/fastfetch
  cat > $LFS/etc/xdg/fastfetch/config.jsonc <<'F'
{
  "modules": [
    "title", "separator", "os", "host", "kernel", "uptime", "packages", "shell", "display",
    { "type": "terminal", "format": "LFS Droid" },
    "cpu", "gpu", "memory", "swap", "disk", "localip", "battery", "locale", "break", "colors"
  ]
}
F
}

# ---------------------------------------------------------------- running
enter_lfs() {  # mount the virtual filesystems, once per namespace
  for d in dev proc sys run dev/pts; do mkdir -p $LFS/$d; done
  mountpoint -q $LFS/dev || mount -o bind /dev $LFS/dev
  mountpoint -q $LFS/dev/pts || mount -t devpts -o gid=5,mode=0620 devpts $LFS/dev/pts
  mountpoint -q $LFS/proc || mount -t proc proc $LFS/proc
  mountpoint -q $LFS/sys || mount -t sysfs sysfs $LFS/sys
  mountpoint -q $LFS/run || mount -t tmpfs tmpfs $LFS/run
  mkdir -p $LFS/dev/shm; mountpoint -q $LFS/dev/shm || mount -t tmpfs -o nosuid,nodev tmpfs $LFS/dev/shm
  cp -L /etc/resolv.conf $LFS/etc/resolv.conf 2>/dev/null; true
}

# Builds one step: unpack, run its function, clean up.
build_one() {
  local name=$1 pkg=$2 fn=$3 dir
  dir=$(mktemp -d "${TMPDIR:-/tmp}/lfs.XXXX") || return 1
  cd "$dir" || return 1
  if [ "$pkg" != - ]; then
    local t; t=$(tb "$pkg"); [ -n "$t" ] || { echo "no source tarball for $pkg"; return 1; }
    tar -xf "$t" || return 1
    cd "$(ls -d */ | head -n1)" || return 1
  fi
  ( set -e; $fn ); local rc=$?
  cd /; rm -rf "$dir"
  return $rc
}

# Builds from 0.1.x (full book) and 0.2.x (glibc) left a different state file.
# Mixing the two would be a mess, so start the LFS tree over and keep the
# downloaded tarballs: same book, same files.
migrate_old() {
  [ -s "$STATE" ] || return 0
  head -n1 "$STATE" | grep -qx "#format $FORMAT" && return 0
  echo "@@LFS migrate old-build"
  echo "== Found a build from an older LFS Droid. The 0.3 (musl) build is different, so the LFS tree"
  echo "== is wiped and started over. Downloaded sources in $SRC are kept."
  for m in dev/shm dev/pts dev proc sys run; do umount -l $LFS/$m 2>/dev/null; done
  find $LFS -mindepth 1 -maxdepth 1 ! -name sources -exec rm -rf {} +
  rm -rf "$STATE" "$LOGDIR" $TOOLS
}

ACTIVE_PLAN="$PLAN"
[ "${WITH_DESKTOP:-0}" = 1 ] && ACTIVE_PLAN="$PLAN$DESKTOP_PLAN"

[ "$1" = plan ] && { echo "$ACTIVE_PLAN" | grep -v '^$'; exit 0; }
[ "$1" = shell ] && { branding; enter_lfs; exec chroot $LFS /usr/bin/env -i HOME=/root TERM=${TERM:-xterm-256color} PATH=/usr/bin:/usr/sbin /bin/bash --login; }
[ "$1" = desktop ] && { branding; desktop_script; enter_lfs; exec chroot $LFS /usr/bin/env -i HOME=/root TERM=xterm-256color PATH=/usr/bin:/usr/sbin /usr/bin/lfs-desktop "${2:-720x1280}" "${3:-5901}"; }

mkdir -p "$SRC"; migrate_old
mkdir -p "$LOGDIR"; [ -s "$STATE" ] || echo "#format $FORMAT" > "$STATE"
total=$(echo "$ACTIVE_PLAN" | grep -c .)
n=0
for line in $ACTIVE_PLAN; do
  n=$((n+1))
  IFS=: read -r ch name pkg fn <<< "$line"
  key="$ch:$name"
  is_done "$key" && continue
  echo "@@LFS step $n $total $ch $name"
  log=$LOGDIR/$(printf '%03d' $n)-ch$ch-$name.log
  build_one "$name" "$pkg" "$fn" 2>&1 | tee "$log"
  rc=${PIPESTATUS[0]}
  if [ "$rc" -ne 0 ]; then echo "@@LFS fail $key $rc"; echo "log: $log"; exit "$rc"; fi
  mark "$key"; echo "@@LFS ok $key"
done
echo "@@LFS done"
