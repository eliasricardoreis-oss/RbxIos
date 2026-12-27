#!/usr/bin/env python3
# Descobre o motor do APK e ajusta o alvo "jogo" do Klepton antes de compilar.
import re, struct, sys, zipfile

def pacote(d):
    u32 = lambda o: struct.unpack_from('<I', d, o)[0]
    u16 = lambda o: struct.unpack_from('<H', d, o)[0]
    utf8, ini = u32(24) & 0x100, u32(28)
    def texto(i):
        o = 8 + ini + u32(36 + 4 * i)
        if utf8:
            o += 2 if d[o] & 0x80 else 1
            n = d[o]; o += 1
            if n & 0x80: n = ((n & 0x7f) << 8) | d[o]; o += 1
            return d[o:o+n].decode('utf-8', 'replace')
        return d[o+2:o+2+2*u16(o)].decode('utf-16le', 'replace')
    o = 8 + u32(12)
    while o < len(d):
        if u16(o) == 0x102 and texto(u32(o + 20)) == 'manifest':
            a = o + 16 + u16(o + 24)
            for k in range(u16(o + 28)):
                e = a + 20 * k
                if texto(u32(e + 4)) == 'package': return texto(u32(e + 8))
        o += u32(o + 4)
    return ''

z = zipfile.ZipFile(sys.argv[1])
libs = {n.split('/')[-1] for n in z.namelist() if n.startswith('lib/arm64-v8a/')}
pkg = pacote(z.read('AndroidManifest.xml'))
ue = next((l for l in ('libUE4.so', 'libUnreal.so') if l in libs), None)
if 'libunity.so' in libs:
    motor, tipo, entrada, obb = 'Unity', 'KL_GUEST_UNITY', 'libmain', 'obb'
elif ue:
    if not re.fullmatch(r'[\w.]+', pkg): sys.exit('nao li o nome do pacote do APK')
    motor, tipo, entrada, obb = 'Unreal', 'KL_GUEST_UE4', ue[:-3], 'Android/obb/' + pkg
else:
    sys.exit('motor nao suportado (so Unity e Unreal arm64). Libs: ' + ' '.join(sorted(libs)))

tabela = 'runtime/kl_target_table.h'
s = open(tabela).read()
linha = (f'KL_TARGET_ROW("jogo", "jogo", "jogo.apk", "jogo/assets", "jogo/lib/arm64-v8a", '
         f'"{entrada}", "jogo", "{obb}", {tipo})')
s, n = re.subn(r'KL_TARGET_ROW\("jogo",[^\n]*\)', linha, s)
if n != 1: sys.exit('linha "jogo" nao encontrada em ' + tabela)
open(tabela, 'w').write(s)
open('obbrel.txt', 'w').write(obb)
print(f'motor: {motor} | pacote: {pkg}')
