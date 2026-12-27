import json, sys, xml.etree.ElementTree as ET
rows = []
spawn = None
for it in ET.parse(sys.argv[1]).iter('Item'):
    if it.get('class') not in ('Part', 'SpawnLocation'): continue
    p = {e.get('name'): e for e in it.find('Properties')}
    cf = p.get('CFrame'); size = p.get('size')
    if cf is None or size is None: continue
    v = lambda n, d: float(p[n].text) if n in p else d
    m = [float(cf.find(k).text) for k in 'X Y Z R00 R01 R02 R10 R11 R12 R20 R21 R22'.split()]
    s = [float(size.find(k).text) for k in 'XYZ']
    solid = 0 if 'CanCollide' in p and p['CanCollide'].text == 'false' else 1
    rows.append([round(x, 3) for x in m + s] + [int(v('BrickColor', 194)), int(v('shape', 1)), v('Transparency', 0), solid])
    if it.get('class') == 'SpawnLocation': spawn = [m[0], m[1] + s[1] / 2, m[2]]
# spawn solto no ceu: nasce no chao embaixo dele, para nao cair 40 m em VR
if spawn:
    tops = [r[1] + r[13] / 2 for r in rows if r[18] and abs(spawn[0] - r[0]) < r[12] / 2
            and abs(spawn[2] - r[2]) < r[14] / 2 and r[1] < spawn[1]]
    if tops and spawn[1] - max(tops) > 10: spawn[1] = max(tops)
json.dump({'spawn': spawn or [0, 10, 0], 'parts': rows}, open('App/mapa.json', 'w'), separators=(',', ':'))
print(len(rows), spawn)
