// MoveHub: le PS Move / Navigation / DualShock no PS4 e manda por UDP para o iPhone.
// Feito com OpenOrbis. Mostra tudo na TV para dar para testar sozinho.
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <orbis/libkernel.h>
#include <orbis/VideoOut.h>
#include <orbis/UserService.h>
#include <orbis/Pad.h>
#include <orbis/NetCtl.h>
#include <orbis/SystemService.h>
#include <stdlib.h>
#include "font.h"

#define PORTA 9123
#define W 1920
#define H 1080

// ---- libSceMove, carregada em tempo de execucao --------------------------
typedef struct {
    float acc[3], gyro[3];
    uint16_t buttons, trigger;
    uint8_t extension[20];     // porta de extensao do Move (nao usada)
    int64_t timestamp;
    int32_t count;
    float temperature;
} MoveData;

static int (*mvInit)(void);
static int (*mvOpen)(int, int, int);
static int (*mvRead)(int, MoveData *);
static int (*mvLight)(int, uint8_t, uint8_t, uint8_t);
static int (*mvRumble)(int, uint8_t);
static char moveStatus[96] = "libSceMove: nao carregada";

static void load_move(void) {
    char path[2][128];
    const char *word = sceKernelGetFsSandboxRandomWord();
    snprintf(path[0], sizeof path[0], "/%s/common/lib/libSceMove.sprx", word ? word : "system");
    snprintf(path[1], sizeof path[1], "/system/common/lib/libSceMove.sprx");
    int handle = -1;
    for (int i = 0; i < 2 && handle <= 0; i++)
        handle = (int)sceKernelLoadStartModule(path[i], 0, NULL, 0, NULL, NULL);
    if (handle <= 0) {
        snprintf(moveStatus, sizeof moveStatus, "libSceMove: nao abriu (0x%08x)", (unsigned)handle);
        return;
    }
    sceKernelDlsym(handle, "sceMoveInit", (void **)&mvInit);
    sceKernelDlsym(handle, "sceMoveOpen", (void **)&mvOpen);
    sceKernelDlsym(handle, "sceMoveReadStateLatest", (void **)&mvRead);
    sceKernelDlsym(handle, "sceMoveSetLightSphere", (void **)&mvLight);
    sceKernelDlsym(handle, "sceMoveSetVibration", (void **)&mvRumble);
    if (!mvInit || !mvOpen || !mvRead) {
        snprintf(moveStatus, sizeof moveStatus, "libSceMove: funcoes nao encontradas");
        mvOpen = NULL;
        return;
    }
    int r = mvInit();
    snprintf(moveStatus, sizeof moveStatus, "libSceMove: ok (init 0x%08x)", (unsigned)r);
}

// ---- tela -----------------------------------------------------------------
static int video;
static uint32_t *buffers[2];
static int back;

static int screen_init(void) {
    video = sceVideoOutOpen(0xFF, 0, 0, 0);
    if (video < 0) return -1;
    const size_t each = 0x800000, total = each * 2;   // 1920x1080x4 cabe em 8 MB
    off_t off = 0;
    void *mem = NULL;
    if (sceKernelAllocateDirectMemory(0, sceKernelGetDirectMemorySize(), total, 0x200000, 3, &off) < 0) return -1;
    if (sceKernelMapDirectMemory(&mem, total, 0x33, 0, off, 0x200000) < 0) return -1;
    buffers[0] = mem;
    buffers[1] = (uint32_t *)((char *)mem + each);
    OrbisVideoOutBufferAttribute attr;
    sceVideoOutSetBufferAttribute(&attr, 0x80000000, 1, 0, W, H, W);
    if (sceVideoOutRegisterBuffers(video, 0, (void *const *)buffers, 2, &attr) != 0) return -1;
    sceVideoOutSetFlipRate(video, 0);
    return 0;
}

static void text(int x, int y, uint32_t color, const char *s) {
    x = x * 3 / 2; y = y * 3 / 2;
    for (; *s; s++, x += 24) {
        unsigned c = (unsigned char)*s;
        if (c < 32 || c > 126 || x + 24 > W || y + 48 > H) continue;
        for (int row = 0; row < 48; row++)
            for (int col = 0; col < 24; col++)
                if (FONT[c - 32][row / 3] & (1 << (col / 3))) buffers[back][(y + row) * W + x + col] = color;
    }
}

// aviso no canto da TV: aparece mesmo se o video falhar
static void notify(const char *msg) {
    OrbisNotificationRequest n;
    memset(&n, 0, sizeof n);
    n.type = NotificationRequest;
    n.targetId = -1;
    snprintf(n.message, sizeof n.message, "MoveHub: %s", msg);
    sceKernelSendNotificationRequest(0, &n, sizeof n, 0);
}

static int videoOk;
static int frameNo;
static char steps[12][96];
static int stepCount;

static void present(void) {
    if (!videoOk) return;
    sceVideoOutSubmitFlip(video, back, 1, frameNo++);
}

// mostra o passo ANTES de executar: se travar, o ultimo da lista e o culpado
static void step(const char *what) {
    printf("MoveHub: %s\n", what);
    notify(what);
    if (stepCount < 12) snprintf(steps[stepCount++], 96, "%s", what);
    if (!videoOk) return;
    back ^= 1;
    memset(buffers[back], 0, (size_t)W * H * 4);
    text(40, 30, 0xFF00E0E0, "MoveHub - iniciando");
    for (int i = 0; i < stepCount; i++) text(40, 90 + i * 40, 0xFFFFFFFF, steps[i]);
    present();
    sceKernelUsleep(700000);
}

static void rect(int x, int y, int w, int h, uint32_t color) {   // coordenadas 1280x720
    x = x * 3 / 2; y = y * 3 / 2; w = w * 3 / 2; h = h * 3 / 2;
    for (int j = y < 0 ? 0 : y; j < y + h && j < H; j++)
        for (int i = x < 0 ? 0 : x; i < x + w && i < W; i++) buffers[back][j * W + i] = color;
}

// o que o iPhone ve: posicao de cada bolinha em relacao a cabeca (metros)
typedef struct __attribute__((packed)) { uint8_t seen; float x, y, z; } Ball;

// quadro visto de cima (x, frente) ou de frente (x, altura)
static void view(int left, const char *title, const Ball *balls, int top) {
    rect(left, 30, 180, 170, 0xFF303040);
    text(left + 6, 34, 0xFFB0B0B0, title);
    int cx = left + 90, cy = top ? 190 : 100;
    rect(cx - 5, cy - 5, 10, 10, 0xFFFFFFFF);                     // cabeca
    for (int i = 0; i < 2; i++) {
        if (!balls[i].seen) continue;
        float v = top ? balls[i].z : -balls[i].y;                  // z negativo = para a frente
        int px = cx + (int)(balls[i].x * 130), py = cy + (int)(v * 130);
        px = px < left + 8 ? left + 8 : px > left + 172 ? left + 172 : px;
        py = py < 70 ? 70 : py > 192 ? 192 : py;
        rect(px - 8, py - 8, 16, 16, i ? 0xFFFF40FF : 0xFF00FFFF);
    }
}

// ---- pacotes (o mesmo formato esta em App/PSLink.swift) --------------------
typedef struct __attribute__((packed)) {
    uint8_t ok, trigger; uint16_t buttons; float acc[3], gyro[3];
} MovePacket;                                     // 28 bytes
typedef struct __attribute__((packed)) {
    uint8_t ok, ds4, l2, r2; uint32_t buttons; uint8_t lx, ly, rx, ry;
} PadPacket;                                      // 12 bytes
typedef struct __attribute__((packed)) {
    char magic[4]; uint32_t seq; MovePacket move[2]; PadPacket pad[2];
} Packet;                                         // 88 bytes

int main(void) {
    setvbuf(stdout, NULL, _IONBF, 0);
    notify("abriu");
    videoOk = screen_init() == 0;
    if (!videoOk) notify("o video falhou; sigo sem tela");
    sceSystemServiceHideSplashScreen();

    step("1 usuario");
    sceUserServiceInitialize(NULL);
    int user = -1;
    sceUserServiceGetInitialUser(&user);
    step("2 controles (scePad)");
    scePadInit();
    step("3 carregar libSceMove");
    load_move();
    step(moveStatus);

    step("4 abrir os Moves");
    int moves[2] = {-1, -1};
    if (mvOpen)
        for (int i = 0; i < 2; i++) moves[i] = mvOpen(user, 0, i);

    // um controle comum (DualShock ou Navigation) por usuario logado
    int users[4] = {-1, -1, -1, -1}, pads[4] = {-1, -1, -1, -1}, isDs4[4] = {0};

    step("5 rede");
    char ip[32] = "sem rede";
    OrbisNetCtlInfo info;
    memset(&info, 0, sizeof info);
    sceNetCtlInit();
    if (sceNetCtlGetInfo(ORBIS_NET_CTL_INFO_IP_ADDRESS, &info) == 0)
        snprintf(ip, sizeof ip, "%.16s", (const char *)&info);

    int sock = socket(AF_INET, SOCK_DGRAM, 0);
    struct sockaddr_in me, phone;
    memset(&me, 0, sizeof me);
    me.sin_family = AF_INET;
    me.sin_port = htons(PORTA);
    int bound = bind(sock, (struct sockaddr *)&me, sizeof me);

    step("6 pronto");
    int haveFrom = 0, silence = 1000;
    uint32_t frame = 0;
    uint8_t rumble[2] = {0, 0};
    Ball balls[2];
    memset(balls, 0, sizeof balls);

    for (;; frame++) {
        // iPhone avisando que esta ali: "QMH1", vibracao do 0 e do 1, posicao das bolinhas
        for (;;) {
            uint8_t in[64];
            struct sockaddr_in from;
            socklen_t len = sizeof from;
            int n = (int)recvfrom(sock, in, sizeof in, MSG_DONTWAIT, (struct sockaddr *)&from, &len);
            if (n <= 0) break;
            if (n >= 6 && !memcmp(in, "QMH1", 4)) {
                phone = from; haveFrom = 1; silence = 0;
                rumble[0] = in[4]; rumble[1] = in[5];
                if (n >= 6 + (int)sizeof balls) memcpy(balls, in + 6, sizeof balls);
            }
        }
        if (++silence > 120) rumble[0] = rumble[1] = 0;
        if (silence >= 180) memset(balls, 0, sizeof balls);

        if (frame % 60 == 0) {      // usuarios podem entrar depois (botao PS)
            OrbisUserServiceLoginUserIdList list;
            if (sceUserServiceGetLoginUserIdList(&list) == 0) {
                const int *ids = (const int *)&list;
                for (int i = 0; i < 4; i++) {
                    if (ids[i] == users[i]) continue;
                    if (pads[i] >= 0) scePadClose(pads[i]);
                    users[i] = ids[i]; pads[i] = -1; isDs4[i] = 0;
                    if (ids[i] >= 0) pads[i] = scePadOpen(ids[i], 0, 0, NULL);
                }
            }
        }

        Packet p;
        memset(&p, 0, sizeof p);
        memcpy(p.magic, "QMV1", 4);
        p.seq = frame;

        unsigned moveError[2] = {0, 0};
        for (int i = 0; i < 2; i++) {
            if (moves[i] < 0) { moveError[i] = (unsigned)moves[i]; continue; }
            MoveData d;
            memset(&d, 0, sizeof d);
            int r = mvRead(moves[i], &d);
            moveError[i] = (unsigned)r;
            if (r != 0) continue;
            p.move[i].ok = 1;
            p.move[i].buttons = d.buttons;
            p.move[i].trigger = d.trigger > 255 ? 255 : (uint8_t)d.trigger;
            for (int a = 0; a < 3; a++) { p.move[i].acc[a] = d.acc[a]; p.move[i].gyro[a] = d.gyro[a]; }
            if (frame % 20 == 0 && mvLight) mvLight(moves[i], i ? 150 : 0, i ? 0 : 150, 150);
            if (frame % 6 == 0 && mvRumble) mvRumble(moves[i], rumble[i]);
        }

        // DualShock vai no pad[0]; Navigation (sem analogico direito) no pad[1]
        for (int i = 0; i < 4; i++) {
            if (pads[i] < 0) continue;
            OrbisPadData d;
            memset(&d, 0, sizeof d);
            if (scePadReadState(pads[i], &d) != 0 || !d.connected) continue;
            int rx = d.rightStick.x - 128, ry = d.rightStick.y - 128;
            // so o DualShock tem analogico direito, R1/R2/R3, direcional a parte e touchpad
            if (rx > 50 || rx < -50 || ry > 50 || ry < -50 || (d.buttons & (0x4 | 0x200 | 0x800)) || d.touch.fingers)
                isDs4[i] = 1;
            PadPacket *out = &p.pad[isDs4[i] ? 0 : 1];
            out->ok = 1; out->ds4 = (uint8_t)isDs4[i];
            out->l2 = d.analogButtons.l2; out->r2 = d.analogButtons.r2;
            out->buttons = d.buttons;
            out->lx = d.leftStick.x; out->ly = d.leftStick.y;
            out->rx = d.rightStick.x; out->ry = d.rightStick.y;
        }

        if (haveFrom && silence < 180)
            sendto(sock, &p, sizeof p, 0, (struct sockaddr *)&phone, sizeof phone);

        if (frame % 4 == 0 && videoOk) {
            char line[128];
            back ^= 1;
            memset(buffers[back], 0, (size_t)W * H * 4);
            text(40, 30, 0xFF00E0E0, "MoveHub - PS Move para o iPhone");
            snprintf(line, sizeof line, "IP do PS4: %s   porta %d%s", ip, PORTA, bound ? "  (ERRO no bind)" : "");
            text(40, 80, 0xFFFFFFFF, line);
            if (haveFrom && silence < 180) {
                char who[24] = "?";
                inet_ntop(AF_INET, &phone.sin_addr, who, sizeof who);
                rect(30, 110, 520, 44, 0xFF108030);
                snprintf(line, sizeof line, "IPHONE CONECTADO  %s", who);
                text(40, 116, 0xFFFFFFFF, line);
            } else {
                text(40, 116, 0xFF909090, "esperando o iPhone...");
            }
            view(880, "de cima", balls, 1);
            view(1075, "de frente", balls, 0);
            for (int i = 0; i < 2; i++) {
                if (balls[i].seen)
                    snprintf(line, sizeof line, "  posicao (cm): lado %4d  altura %4d  frente %4d", (int)(balls[i].x * 100),
                             (int)(balls[i].y * 100), (int)(-balls[i].z * 100));
                else
                    snprintf(line, sizeof line, "  posicao: o iPhone nao ve a bolinha %s", i ? "magenta" : "ciano");
                text(40, 285 + i * 110, balls[i].seen ? 0xFFFFD060 : 0xFF707070, line);
            }
            text(40, 165, 0xFFFFD060, moveStatus);
            for (int i = 0; i < 2; i++) {
                const MovePacket *m = &p.move[i];
                if (m->ok) {
                    snprintf(line, sizeof line, "Move %d (%s): botoes %04x  T %3d", i, i ? "magenta" : "ciano", m->buttons, m->trigger);
                    text(40, 215 + i * 110, 0xFF40FF40, line);
                    snprintf(line, sizeof line, "  acel %6.2f %6.2f %6.2f  giro %6.2f %6.2f %6.2f",
                             m->acc[0], m->acc[1], m->acc[2], m->gyro[0], m->gyro[1], m->gyro[2]);
                    text(40, 250 + i * 110, 0xFFB0B0B0, line);
                } else {
                    snprintf(line, sizeof line, "Move %d: sem controle (0x%08x)", i, moveError[i]);
                    text(40, 215 + i * 110, 0xFFFF6060, line);
                }
            }
            for (int i = 0; i < 4; i++) {
                if (users[i] < 0) continue;
                OrbisPadData d;
                memset(&d, 0, sizeof d);
                int ok = pads[i] >= 0 && scePadReadState(pads[i], &d) == 0 && d.connected;
                snprintf(line, sizeof line, "Pad usuario %d: %s  botoes %08x  L %3d,%3d  L2 %3d", i + 1,
                         !ok ? "nada     " : isDs4[i] ? "DualShock" : "Navigation?", d.buttons,
                         d.leftStick.x, d.leftStick.y, d.analogButtons.l2);
                text(40, 450 + i * 40, ok ? 0xFFFFFFFF : 0xFF707070, line);
            }
            text(40, 650, 0xFF909090, "Navigation: aperte PS nele e escolha OUTRO usuario. Sair: PS do DualShock.");
            present();
        }
        sceKernelUsleep(16000);
    }
}
