#!/bin/sh
# Linux. Precisa de clang, lld e do OpenOrbis (OO_PS4_TOOLCHAIN=/caminho/PS4Toolchain).
set -e
cd "$(dirname "$0")"
T="${OO_PS4_TOOLCHAIN:?defina OO_PS4_TOOLCHAIN}"
B="$T/bin/linux"
ID=IV0000-QMHB00001_00-MOVEHUB000000000
export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1
mkdir -p out
clang --target=x86_64-pc-freebsd12-elf -fPIC -funwind-tables -O2 -Wall -isysroot "$T" -isystem "$T/include" -c src/main.c -o out/main.o
ld.lld -m elf_x86_64 -pie --script "$T/link.x" --eh-frame-hdr -L"$T/lib" out/main.o "$T/lib/crt1.o" \
  -lc -lkernel -lSceVideoOut -lScePad -lSceUserService -lSceNetCtl -lSceSystemService -o out/movehub.elf
"$B/create-fself" -in=out/movehub.elf -out=out/movehub.oelf --eboot eboot.bin --paid 0x3800000000000011
S=sce_sys/param.sfo
"$B/PkgTool.Core" sfo_new $S
set_() { "$B/PkgTool.Core" sfo_setentry $S "$1" --type "$2" --maxsize "$3" --value "$4"; }
set_ APP_TYPE Integer 4 1
set_ APP_VER Utf8 8 1.02
set_ ATTRIBUTE Integer 4 0
set_ CATEGORY Utf8 4 gd
set_ CONTENT_ID Utf8 48 $ID
set_ DOWNLOAD_DATA_SIZE Integer 4 0
set_ SYSTEM_VER Integer 4 0
set_ TITLE Utf8 128 MoveHub
set_ TITLE_ID Utf8 12 QMHB00001
set_ VERSION Utf8 8 1.02
"$B/create-gp4" -out pkg.gp4 --content-id=$ID --files "eboot.bin sce_sys/about/right.sprx sce_sys/param.sfo sce_sys/icon0.png $(echo sce_module/*)"
"$B/PkgTool.Core" pkg_build pkg.gp4 out
ls -la out/*.pkg
