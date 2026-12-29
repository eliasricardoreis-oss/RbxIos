#!/usr/bin/env python3
"""Junta um APK dividido (.apks/.xapk/.apkm ou a pasta apks/) num APK so.

Jogos recentes costumam vir em pedacos: base (manifesto e classes), um pedaco
com as libs arm64 e outros com os assets. O resto do build espera um arquivo.
Uso: junta_apk.py jogo.apk   (nao faz nada se ja for um APK comum)
"""
import os
import shutil
import sys
import tempfile
import zipfile


def copy(src, info, dst):
    out = zipfile.ZipInfo(info.filename, info.date_time)
    out.compress_type = info.compress_type
    out.external_attr = info.external_attr
    with src.open(info) as r, dst.open(out, "w", force_zip64=True) as w:
        shutil.copyfileobj(r, w, 1 << 20)


def merge(parts, target):
    zips = [zipfile.ZipFile(p) for p in parts]
    try:
        # a base e a que tem o codigo Java; no empate, a maior
        def rank(i):
            names = set(zips[i].namelist())
            return ("classes.dex" in names,
                    os.path.basename(parts[i]) == "base.apk",
                    os.path.getsize(parts[i]))
        order = sorted(range(len(zips)), key=rank, reverse=True)
        seen = set()
        with zipfile.ZipFile(target, "w") as out:
            for n, i in enumerate(order):
                for info in zips[i].infolist():
                    name = info.filename
                    if info.is_dir() or name in seen:
                        continue
                    if n and not name.startswith(("lib/", "assets/")):
                        continue
                    seen.add(name)
                    copy(zips[i], info, out)
    finally:
        for z in zips:
            z.close()
    return seen


def main(target):
    with tempfile.TemporaryDirectory(dir=".") as tmp:
        parts = []
        if os.path.isdir("apks"):
            parts = sorted(os.path.join("apks", f) for f in os.listdir("apks")
                           if f.lower().endswith(".apk"))
        elif zipfile.is_zipfile(target):
            with zipfile.ZipFile(target) as z:
                names = z.namelist()
                if "AndroidManifest.xml" in names:
                    return                      # APK comum
                for n, info in enumerate(i for i in z.infolist()
                                         if i.filename.lower().endswith((".apk", ".obb"))):
                    base = os.path.basename(info.filename)
                    if base.lower().endswith(".obb"):
                        os.makedirs("obb", exist_ok=True)
                        path = os.path.join("obb", base)
                    else:
                        sub = os.path.join(tmp, str(n))
                        os.mkdir(sub)
                        path = os.path.join(sub, base)
                        parts.append(path)
                    with z.open(info) as r, open(path, "wb") as w:
                        shutil.copyfileobj(r, w, 1 << 20)
        if not parts:
            return
        merged = os.path.join(tmp, "junto.apk")
        names = merge(parts, merged)
        os.replace(merged, target)
        print(f"APK dividido: {len(parts)} pedacos juntados")
        if not any(n.startswith("lib/arm64-v8a/") for n in names):
            print("AVISO: nenhum pedaco tem libs arm64 (baixe o split arm64_v8a)")


if __name__ == "__main__":
    main(sys.argv[1])
