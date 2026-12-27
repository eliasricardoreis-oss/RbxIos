#!/bin/bash
# Compila o ANGLE (OpenGL ES -> Metal) para iOS. A primeira vez demora; depois vem do cache.
set -eo pipefail
CACHE="$HOME/angle-ios"
if [ ! -d "$CACHE/libGLESv2.framework" ] || [ ! -d "$CACHE/libEGL.framework" ]; then
  command -v ninja >/dev/null || brew install -q ninja
  # depot_tools recem-clonado precisa ser preparado antes do gclient
  mkdir -p vendor
  git clone -q https://chromium.googlesource.com/chromium/tools/depot_tools.git vendor/depot_tools
  git -C vendor/depot_tools checkout -q 6afa997717b2c0e1382e1465bedbe1a6855b9388
  vendor/depot_tools/ensure_bootstrap > bootstrap.log 2>&1 || { tail -30 bootstrap.log >> relatorio.txt; exit 1; }
  make angle-fetch > angle.log 2>&1 || { echo "== erro ao baixar o ANGLE" >> relatorio.txt; tail -30 angle.log >> relatorio.txt; exit 1; }
  # chama o gn e o ninja direto: os atalhos do depot_tools falham na maquina do CI
  GN="$PWD/vendor/buildtools/mac/gn"
  [ -x "$GN" ] || GN=$(find "$PWD/vendor/buildtools" -type f -name gn | head -1)
  [ -x "$GN" ] || { echo "== gn nao encontrado em vendor/buildtools" >> relatorio.txt; exit 1; }
  ARGS='is_debug=false target_os="ios" target_cpu="arm64" target_environment="device" ios_enable_code_signing=false angle_enable_vulkan=false angle_enable_swiftshader=false use_lld=false use_custom_libcxx=false use_custom_libcxx_for_host=false treat_warnings_as_errors=false use_siso=false use_remoteexec=false'
  { (cd vendor && "$GN" gen out/ios --script-executable="$(command -v python3)" --args="$ARGS") &&
    ninja -k 0 -C vendor/out/ios libEGL libGLESv2; } >> angle.log 2>&1 || {
      echo "== erro ao compilar o ANGLE" >> relatorio.txt
      grep -m20 -A3 -E "error:|ERROR" angle.log >> relatorio.txt || true
      tail -15 angle.log >> relatorio.txt; exit 1; }
  mkdir -p "$CACHE"
  cp -R vendor/out/ios/libEGL.framework vendor/out/ios/libGLESv2.framework "$CACHE/"
fi
cp -R "$CACHE/libEGL.framework" "$CACHE/libGLESv2.framework" "$1/Frameworks/"
