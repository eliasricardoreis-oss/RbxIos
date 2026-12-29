#!/usr/bin/env python3
"""Testa o PS Move atraves do daemon do PS Move API ("psmove daemon", UDP 17778).
So usa a biblioteca padrao do Python. Uso: python psmove_teste.py [ip_do_daemon]"""
import socket, struct, sys

PORTA = 17778
COUNT, SET_LEDS, READ_INPUT, GET_SERIAL = 2, 3, 4, 5
BOTOES = [(1 << 4, "Triangulo"), (1 << 5, "Circulo"), (1 << 6, "Xis"), (1 << 7, "Quadrado"),
          (1 << 8, "Select"), (1 << 11, "Start"), (1 << 16, "PS"), (1 << 19, "Move"), (1 << 20, "T")]


class Daemon:
    def __init__(self, host="127.0.0.1", porta=PORTA, timeout=0.15):
        self.addr = (host, porta)
        self.seq = 0
        self.s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.s.settimeout(timeout)

    def _enviar(self, cmd, controle=0, dados=b""):
        self.seq = (self.seq + 1) & 0xFFFFFFFF
        self.s.sendto(struct.pack("<IHH8s", self.seq, cmd, controle, dados), self.addr)

    def _pedir(self, cmd, controle=0):
        """Resposta de 64 bytes, ou None se o daemon nao respondeu."""
        try:
            self._enviar(cmd, controle)
            while True:
                r = self.s.recv(128)
                if len(r) == 64 and struct.unpack_from("<I", r)[0] == self.seq:
                    return r
        except OSError:   # timeout; no Windows tambem "conexao recusada"
            return None

    def contar(self):
        r = self._pedir(COUNT)
        return None if r is None else struct.unpack_from("<I", r, 8)[0]

    def serial(self, c):
        r = self._pedir(GET_SERIAL, c)
        return "?" if r is None else ":".join("%02x" % b for b in reversed(r[8:14]))

    def ler(self, c):
        """Le os relatorios pendentes e devolve o ultimo estado."""
        estado, chegou = None, False
        for _ in range(8):
            r = self._pedir(READ_INPUT, c)
            if r is None:
                break
            novo = struct.unpack_from("<i", r, 8)[0]
            estado = interpretar(r[12:61])
            chegou = chegou or novo != 0
            estado["novo"] = chegou
            if novo == 0:
                break
        return estado

    def leds(self, c, r, g, b, vibrar=0):
        # relatorio HID de LEDs: tipo 0x06, zero, r, g, b, zero, vibracao
        self._enviar(SET_LEDS, c, bytes([0x06, 0, r, g, b, 0, vibrar, 0]))


def interpretar(d):
    """d = relatorio de entrada HID do Move (byte 0 = tipo)."""
    botoes = d[2] | (d[1] << 8) | ((d[3] & 0x01) << 16) | ((d[4] & 0xF0) << 13)
    eixo = lambda i: (d[i] | (d[i + 1] << 8)) - 0x8000
    return {"botoes": [n for bit, n in BOTOES if botoes & bit],
            "gatilho": d[5], "bateria": d[12],
            "acel": [eixo(i) for i in (19, 21, 23)],   # segunda amostra, a mais nova
            "giro": [eixo(i) for i in (31, 33, 35)]}


def texto_bateria(v):
    return {0xEE: "carregando", 0xEF: "cheia"}.get(v, "%d/5" % v)


def janela(host):
    import tkinter as tk

    raiz = tk.Tk()
    raiz.title("Teste do PS Move (daemon)")
    topo = tk.Frame(raiz)
    topo.pack(padx=8, pady=6, fill="x")
    ip = tk.StringVar(value=host)
    tk.Label(topo, text="IP do daemon:").pack(side="left")
    tk.Entry(topo, textvariable=ip, width=16).pack(side="left", padx=4)
    escolha = tk.IntVar(value=0)
    tk.Label(topo, text="Controle:").pack(side="left")
    tk.Spinbox(topo, from_=0, to=6, textvariable=escolha, width=3).pack(side="left")

    cor = [0, 0, 0]
    linha = tk.Frame(raiz)
    linha.pack(pady=4)

    def pintar(rgb):
        cor[:] = rgb

    for nome, rgb in [("Magenta", (150, 0, 150)), ("Ciano", (0, 150, 150)), ("Ciano fraco", (0, 60, 60)), ("Verde", (0, 150, 0)),
                      ("Vermelho", (150, 0, 0)), ("Apagar", (0, 0, 0))]:
        tk.Button(linha, text=nome, command=lambda rgb=rgb: pintar(rgb)).pack(side="left", padx=2)
    vibrar = tk.IntVar()
    tk.Checkbutton(linha, text="Vibrar", variable=vibrar).pack(side="left", padx=6)

    saida = tk.Label(raiz, font=("Consolas", 11), justify="left", anchor="nw", width=56, height=13)
    saida.pack(padx=8, pady=8)

    d = {"daemon": None, "host": None, "volta": 0, "total": None, "novos": 0, "serial": "?"}

    def passo():
        if d["host"] != ip.get():
            d["host"] = ip.get()
            d["daemon"] = Daemon(d["host"].strip() or "127.0.0.1")
            d["volta"] = 0
        m = d["daemon"]
        try:
            c = escolha.get()
        except tk.TclError:
            c = 0
        if d["volta"] % 30 == 0:
            d["total"] = m.contar()
            if d["total"]:
                d["serial"] = m.serial(c)
        d["volta"] += 1
        espera = 16
        if d["total"] is None:
            saida.config(text='Daemon nao respondeu.\nRode "psmove daemon" e libere o firewall (UDP 17778).')
            d["volta"] = 0
            espera = 700
        elif d["total"] == 0:
            saida.config(text="Daemon OK, mas nenhum controle.\nPareie, aperte o botao PS e reinicie o daemon.")
            d["volta"] = 0
            espera = 700
        else:
            c = min(max(c, 0), d["total"] - 1)   # nao pede um controle que nao existe
            escolha.set(c)
            e = m.ler(c)
            if e is None:
                saida.config(text="Controle %d nao responde (total: %d)." % (c, d["total"]))
            else:
                d["novos"] += e["novo"]
                aviso = "" if d["novos"] else ("\n\nMODO CABO: so a luz e a vibracao funcionam (teste\n"
                                               "nos botoes acima). Botoes e sensores so por Bluetooth.")
                m.leds(c, *cor, vibrar=160 if vibrar.get() else 0)
                saida.config(text="Controles: %d   serial: %s\nBotoes:  %s\nGatilho: %3d  %s\nBateria: %s\n"
                                  "Acel:    %6d %6d %6d\nGiro:    %6d %6d %6d\nLeituras novas: %d" % (
                             d["total"], d["serial"], " ".join(e["botoes"]) or "-",
                             e["gatilho"], "#" * (e["gatilho"] // 12), texto_bateria(e["bateria"]),
                             *e["acel"], *e["giro"], d["novos"]) + aviso)
        raiz.after(espera, passo)

    passo()
    raiz.mainloop()


if __name__ == "__main__":
    janela(sys.argv[1] if len(sys.argv) > 1 else "127.0.0.1")
