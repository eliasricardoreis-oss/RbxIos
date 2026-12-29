#!/bin/bash
# Coloca o jogo dentro do .app: converte cada .so (ELF) em framework Mach-O de iOS.
set -eo pipefail
APP="$1"; MVKFW="$2"
mkdir -p "$APP/Frameworks"
cp -R "$MVKFW" "$APP/Frameworks/"

if [ -n "$APK_URL" ]; then
  code=$(curl -sSL --retry 3 -w '%{http_code}' "$APK_URL" -o jogo.apk) || code="falha de conexao"
  # o APK e um zip: se veio pagina de erro no lugar, para aqui com o motivo
  if [ "$code" != 200 ] || ! unzip -tqq jogo.apk >/dev/null 2>&1; then
    echo "== APK_URL nao baixou o APK (HTTP $code). O link venceu ou o site bloqueou; troque a variavel APK_URL no Codemagic por um link direto novo." >> relatorio.txt
    exit 1
  fi
fi
# APK dividido (.apks/.xapk/.apkm ou pasta apks/) vira um jogo.apk so
if [ -d apks ] || [ -f jogo.apk ]; then
  python3 -I tools/junta_apk.py jogo.apk >> relatorio.txt 2>err.txt \
    || { echo "== falhou juntar o APK dividido" >> relatorio.txt; cat err.txt >> relatorio.txt; exit 1; }
fi
if [ ! -f jogo.apk ]; then echo "sem jogo.apk/APK_URL: app gerado sem jogo" >> relatorio.txt; exit 0; fi

INC=""
for d in runtime runtime/{jni,libc,gfx,xr,media,guest,diag}; do INC="$INC -I$d"; done
xcrun --sdk macosx clang -O2 -arch arm64 $INC tools/klepton_ld.c runtime/kl_x18.c runtime/kl_env.c \
  runtime/guest/kl_guestpatch.c -o klepton-ld 2>err.txt || { grep -m10 "error:" err.txt >> relatorio.txt; exit 1; }

rm -rf apk && mkdir apk
unzip -q jogo.apk 'lib/arm64-v8a/*' -d apk || { echo "APK sem libs arm64" >> relatorio.txt; exit 1; }
# descobre o motor do jogo para o app iniciar do jeito certo
L=apk/lib/arm64-v8a
if [ -f $L/libroblox.so ]; then KIND=roblox; ENTRY=libroblox
  echo "AVISO: modo Roblox experimental: pode nao passar do log na tela" >> relatorio.txt
elif [ -f $L/libunity.so ]; then KIND=unity; ENTRY=libmain
elif [ -f $L/libUnreal.so ]; then KIND=ue; ENTRY=libUnreal
elif [ -f $L/libUE4.so ]; then KIND=ue; ENTRY=libUE4
else
  KIND=native; ENTRY=""
  for so in $L/*.so; do
    case "$so" in *openxr*|*ovr*|*vrapi*|*c++_shared*) continue;; esac
    if LC_ALL=C grep -q ANativeActivity_onCreate "$so"; then ENTRY=$(basename "$so" .so); break; fi
  done
  [ -n "$ENTRY" ] || { echo "== motor nao suportado (nem Unity, nem Unreal, nem NativeActivity)" >> relatorio.txt; exit 1; }
  echo "AVISO: jogo nativo e experimental" >> relatorio.txt
fi
[ -f $L/libvrapi.so ] && echo "AVISO: o APK usa a API antiga VrApi, que pode nao funcionar" >> relatorio.txt
echo "motor: $KIND ($ENTRY)" >> relatorio.txt

for so in apk/lib/arm64-v8a/*.so; do
  name=$(basename "$so" .so)
  case "$name" in libOVRPlugin|libovrplatformloader|libvrapi|libfrda|libscript) continue;; esac
  fw=$(printf '%s' "$name" | tr '+' 'x')
  dir="$APP/Frameworks/$fw.framework"; mkdir -p "$dir"
  ./klepton-ld "$so" -o "$dir/$fw" --platform ios --install-name "@rpath/$fw.framework/$fw" --quiet 2>err.txt \
    || { echo "== falhou converter $name" >> relatorio.txt; cat err.txt >> relatorio.txt
         # so as libs do motor derrubam o build; um plugin que falha fica de fora
         case "$name" in libmain|libunity|libil2cpp|libUnreal|libUE4|libroblox|"$ENTRY") exit 1;; esac
         echo "AVISO: $name ficou de fora; o jogo pode falhar se precisar dele" >> relatorio.txt
         rm -rf "$dir"; continue; }
  id=$(printf '%s' "$name" | tr -c 'A-Za-z0-9.-' '-')
  cat > "$dir/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$fw</string>
<key>CFBundleIdentifier</key><string>com.teste.guest.$id</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>17.0</string>
</dict></plist>
EOF
  echo "convertido: $name" >> relatorio.txt
done

cp jogo.apk "$APP/jogo.apk"
unzip -q jogo.apk 'assets/*' -d apk
cp -R apk/assets "$APP/jogo-assets"
# OBB opcional: pasta obb/ no repo (nome original) ou OBB_URL + OBB_NOME
if [ -n "$OBB_URL" ]; then mkdir -p obb; curl -fL "$OBB_URL" -o "obb/${OBB_NOME:?defina OBB_NOME}"; fi
if [ -d obb ]; then cp -R obb "$APP/obb"; fi

# o Unreal procura o OBB em Android/obb/<pacote>; o pacote esta no nome do arquivo
OBBREL=obb
if [ $KIND = ue ]; then
  f=$(ls obb/*.obb 2>/dev/null | head -1 || true)
  if [ -n "$f" ]; then
    PKG=$(basename "$f" .obb | sed -E 's/^(main|patch)\.[0-9]+\.//')
    OBBREL="Android/obb/$PKG"
  fi
fi
printf 'KL_JOGO_KIND=%s\nKL_JOGO_ENTRY=%s\nKL_JOGO_OBB=%s\n' "$KIND" "$ENTRY" "$OBBREL" > "$APP/jogo.conf"
