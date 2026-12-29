set -eu
cd "$(cygpath -u "$(pwd -W)")"
export PATH="$(cd dist/m20/ucrt64/bin && pwd):/usr/bin:/ucrt64/bin:/c/Windows/System32"
export PYTHONDONTWRITEBYTECODE=1

unset AR LIB INCLUDE
export PIP_CACHE_DIR="$(cygpath -m dist/m20/pip)"
cd "dist/m20/$1"
src=../upstream
flags="--disable-opengl --disable-virglrenderer --disable-sdl"
if [ "$1" = winq ] || [ "$1" = display ]; then
    src=../port
    if [ "$1" = display ]; then src=../scan; fi
    flags="--with-pkgversion=winq-11.2 --enable-opengl --enable-virglrenderer --enable-sdl"
fi
case "$1" in
    native-min|native-compat)
        src=../native
        sdl=disable
        if [ "$1" = native-compat ]; then sdl=enable; fi
        flags="--with-pkgversion=winq-11.2 --enable-opengl --enable-virglrenderer --${sdl}-sdl"
        if [ "$1" = native-min ]; then
            flags="$flags --disable-dbus-display --disable-curses --disable-vnc"
        fi
        ;;
esac
if [ ! -f build.ninja ]; then
    $src/configure --cc=gcc --cxx=g++ --target-list=x86_64-softmmu --enable-whpx $flags --enable-slirp --disable-docs --disable-plugins --disable-werror --disable-gtk --disable-tools --disable-guest-agent --disable-tcg --disable-debug-info >configure.log 2>&1 || { tail -20 configure.log; exit 1; }
fi
ninja -j12 qemu-system-x86_64.exe >build.log 2>&1 || { tail -10 build.log; exit 1; }
