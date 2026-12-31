#define _DEFAULT_SOURCE
#define _DARWIN_C_SOURCE
#include "sindengun.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#include <math.h>

struct SGGun { int fd; uint8_t rx[256]; int nrx; uint8_t s1, s2; uint8_t slot[SG_BUTTONS]; double last_kick, budget, budget_t; int kick_on; };

static uint8_t phrase_gun[64], phrase_host[64]; static size_t gun_len, host_len;
void sg_set_phrases(const uint8_t *g, size_t gl, const uint8_t *h, size_t hl) {
  gun_len=gl>64?64:gl; host_len=hl>64?64:hl; memcpy(phrase_gun,g,gun_len); memcpy(phrase_host,h,host_len);
}

/* ---------- SHA-256, one short message ---------- */
static uint32_t ror(uint32_t x, int n) { return x>>n|x<<(32-n); }
static void sha256(const uint8_t *a, size_t al, const uint8_t *b, size_t bl, uint8_t out[32]) {
  static const uint32_t K[64]={0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2};
  uint32_t h[8]={0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19};
  uint8_t m[192]={0}; size_t n=al+bl; memcpy(m,a,al); memcpy(m+al,b,bl); m[n]=0x80; size_t tot=(n+9+63)/64*64;
  for (int i=0;i<8;i++) m[tot-1-i]=(uint8_t)((uint64_t)n*8>>(8*i));
  for (size_t o=0;o<tot;o+=64) {
    uint32_t w[64],v[8]; for (int i=0;i<16;i++) w[i]=(uint32_t)m[o+4*i]<<24|m[o+4*i+1]<<16|m[o+4*i+2]<<8|m[o+4*i+3];
    for (int i=16;i<64;i++) w[i]=w[i-16]+(ror(w[i-15],7)^ror(w[i-15],18)^w[i-15]>>3)+w[i-7]+(ror(w[i-2],17)^ror(w[i-2],19)^w[i-2]>>10);
    memcpy(v,h,32);
    for (int i=0;i<64;i++) {
      uint32_t t1=v[7]+(ror(v[4],6)^ror(v[4],11)^ror(v[4],25))+((v[4]&v[5])^(~v[4]&v[6]))+K[i]+w[i], t2=(ror(v[0],2)^ror(v[0],13)^ror(v[0],22))+((v[0]&v[1])^(v[0]&v[2])^(v[1]&v[2]));
      memmove(v+1,v,28); v[4]+=t1; v[0]=t1+t2;
    }
    for (int i=0;i<8;i++) h[i]+=v[i];
  }
  for (int i=0;i<32;i++) out[i]=(uint8_t)(h[i/4]>>(24-8*(i%4)));
}

/* ---------- port ---------- */
static double mono(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC,&t); return t.tv_sec+t.tv_nsec*1e-9; }
static void nap(double s) { struct timespec t={(time_t)s,(long)((s-(time_t)s)*1e9)}; nanosleep(&t,0); }

/* A gun that has stopped listening must never hang the app, so every write has a limit. */
static SGStatus put(SGGun *g, const void *p, size_t n, double limit) {
  const uint8_t *b=p; double end=mono()+limit;
  while (n) {
    ssize_t k=write(g->fd,b,n);
    if (k>0) { b+=k; n-=(size_t)k; continue; }
    if (k<0&&errno!=EAGAIN&&errno!=EINTR) return SG_ERR_IO;
    double left=end-mono(); if (left<=0) return SG_ERR_NOT_READING;
    struct pollfd f={g->fd,POLLOUT,0}; poll(&f,1,(int)(left*1000)+1);
  }
  return SG_OK;
}
static SGStatus frame(SGGun *g, uint8_t c, uint8_t p1, uint8_t p2, uint8_t p3, uint8_t p4) { uint8_t f[7]={0xAA,c,p1,p2,p3,p4,0xBB}; return put(g,f,7,0.15); }
/* Settings sent back to back overrun the gun and freeze it. 15 ms apart is known to be safe. */
static SGStatus slow_frame(SGGun *g, uint8_t c, uint8_t p1, uint8_t p2, uint8_t p3, uint8_t p4) { SGStatus s=frame(g,c,p1,p2,p3,p4); nap(0.015); return s; }
static SGStatus get(SGGun *g, uint8_t *b, size_t n, double limit) {
  double end=mono()+limit;
  while (n) {
    double left=end-mono(); if (left<=0) return SG_ERR_TIMEOUT;
    struct pollfd f={g->fd,POLLIN,0}; if (poll(&f,1,(int)(left*1000)+1)<=0) continue;
    ssize_t k=read(g->fd,b,n); if (k>0) { b+=k; n-=(size_t)k; } else if (k==0) return SG_ERR_IO; else if (errno!=EAGAIN&&errno!=EINTR) return SG_ERR_IO;
  }
  return SG_OK;
}
static void drain(SGGun *g) { uint8_t b[128]; while (read(g->fd,b,sizeof b)>0) {} g->nrx=0; }
static SGStatus ask(SGGun *g, uint8_t c, uint8_t *b, size_t n) { drain(g); SGStatus s=frame(g,c,0,0,0,0); return s?s:get(g,b,n,0.5); }

SGStatus sg_open_fd(int fd, SGGun **out) {
  SGGun *g=calloc(1,sizeof *g); if (!g) return SG_ERR_OPEN;
  g->fd=fd; fcntl(fd,F_SETFL,fcntl(fd,F_GETFL)|O_NONBLOCK); g->last_kick=-1e9; g->budget=10;
  /* bit = value & 15, second byte when 16 is set. Firmware 2.1 order; see sg_set_slots */
  static const uint8_t def[SG_BUTTONS]={0,2,4,3,5,16,17,18,19,1}; memcpy(g->slot,def,sizeof def);
  *out=g; return SG_OK;
}
SGStatus sg_open(const char *path, SGGun **out) {
  int fd=open(path,O_RDWR|O_NOCTTY|O_NONBLOCK); if (fd<0) return SG_ERR_OPEN;
  struct termios t; if (ioctl(fd,TIOCEXCL)<0||tcgetattr(fd,&t)<0) { close(fd); return SG_ERR_OPEN; }
  cfmakeraw(&t); t.c_cflag|=CLOCAL|CREAD; t.c_cflag&=~(tcflag_t)(CSTOPB|PARENB|CRTSCTS); t.c_cc[VMIN]=0; t.c_cc[VTIME]=0;
  cfsetspeed(&t,B115200); if (tcsetattr(fd,TCSANOW,&t)<0) { close(fd); return SG_ERR_OPEN; }
  int bits=TIOCM_DTR|TIOCM_RTS; ioctl(fd,TIOCMBIS,&bits);
  return sg_open_fd(fd,out);
}

SGStatus sg_handshake(SGGun *g) {
  if (!gun_len||!host_len) return SG_ERR_NO_KEYS;
  uint8_t m[39]={0xAA,110,0,0,0,0,0xBB}, r[32], e[32], v[5]; SGStatus s;
  int f=open("/dev/urandom",O_RDONLY); if (f<0||read(f,m+7,32)!=32) { if (f>=0) close(f); return SG_ERR_IO; } close(f);
  drain(g);
  /* one write: a request that arrives without its 32 bytes freezes the gun */
  if ((s=put(g,m,39,0.5))||(s=get(g,r,32,2))) return s;
  sha256(m+7,32,phrase_gun,gun_len,e); if (memcmp(r,e,32)) return SG_ERR_NOT_A_GUN;
  drain(g); if ((s=frame(g,109,0,0,0,0))||(s=get(g,r,32,2))) return s;
  sha256(r,32,phrase_host,host_len,e); if ((s=put(g,e,32,0.5))||(s=get(g,v,5,2))) return s;
  return memcmp(v,"true",4)?SG_ERR_REFUSED:SG_OK;
}
SGStatus sg_firmware(SGGun *g, int *a, int *b) { uint8_t r[2]; SGStatus s=ask(g,101,r,2); if (!s) { *a=r[0]; *b=r[1]; } return s; }
SGStatus sg_unique_id(SGGun *g, char out[65]) {
  drain(g); SGStatus s=frame(g,111,0,0,0,0); if (s) return s;
  int n=0; double end=mono()+0.5, quiet=0; out[0]=0;
  while (n<64&&mono()<end) {                               /* length varies: stop once it goes quiet */
    struct pollfd f={g->fd,POLLIN,0}; if (poll(&f,1,20)<=0) { if (n&&mono()-quiet>0.06) break; continue; }
    uint8_t b[32]; ssize_t k=read(g->fd,b,sizeof b); if (k<=0) continue;
    quiet=mono(); for (int i=0;i<k&&n<64;i++) out[n++]=(char)('0'+b[i]%10);
  }
  out[n]=0; return n?SG_OK:SG_ERR_TIMEOUT;
}
SGStatus sg_bore(SGGun *g, double *x, double *y) {
  double *o[2]={x,y};
  for (int i=0;i<2;i++) { uint8_t r[2]; SGStatus s=ask(g,(uint8_t)(104+i),r,2); if (s) return s; double v=((r[0]<<8|r[1])-10000)/100.0; *o[i]=fabs(v)>99?0:v; }
  return SG_OK;
}

SGConfig sg_default_config(void) {
  SGConfig c; memset(&c,0,sizeof c); c.kick_strength=60;
  c.button[SG_TRIGGER]=(SGMapping){SG_MOUSE_LEFT,0,1}; c.button[SG_PUMP]=(SGMapping){SG_MOUSE_RIGHT,0,0};
  c.button[SG_FRONT_LEFT]=(SGMapping){SG_MOUSE_RIGHT,0,0}; c.button[SG_FRONT_RIGHT]=(SGMapping){SG_MOUSE_MIDDLE,0,0};
  c.button[SG_REAR_LEFT].action='1'; c.button[SG_REAR_RIGHT].action='5';
  c.button[SG_RIGHT].action=215; c.button[SG_LEFT].action=216; c.button[SG_DOWN].action=217; c.button[SG_UP].action=218;
  return c;
}
/* Reads what the gun says meanwhile. Its answers don't matter, but a button let go now must not be missed. */
static void catch_up(SGGun *g) { SGButtons b; while (sg_poll(g,&b)) {} }
SGStatus sg_configure(SGGun *g, const SGConfig *c) {
  SGStatus s=SG_OK;
  if (!c->kick_enabled) { if ((s=slow_frame(g,161,0,0,0,0))||(s=slow_frame(g,172,0,0,0,0))) return s; g->kick_on=0; }  /* before anything else */
  s=slow_frame(g,55,0,0,0,0);                              /* off-screen reload is the app's job */
  for (int pass=0;pass<4&&!s;pass++) for (int i=0;i<SG_BUTTONS&&!s;i++)
    s=slow_frame(g,60,0,(uint8_t)(100+10*pass+i),0,pass<2?c->button[i].action:c->button[i].modifier);
  if (!s) s=slow_frame(g,60,0,140,0,0);
  int k=c->kick_enabled, st=c->kick_strength<0?0:c->kick_strength>100?100:c->kick_strength; uint8_t lv=(uint8_t)(k?st*5/2:0);
#define B(x) (uint8_t)(k&&c->button[x].kick)
  /* The usual order switches the kick on before setting it up. With the kick off that would leave a
   * moment where a trigger pull kicks on the gun's remembered settings, so switch it off first. */
  uint8_t set[9][5]={{161,(uint8_t)(k?1:0),0,0,0},{162,40,0,40,13},{167,lv,0,0,0},{163,(uint8_t)(k&&c->kick_repeat?1:0),0,0,0},
    {164,B(SG_TRIGGER),B(SG_TRIGGER),B(SG_PUMP),0},{165,B(SG_FRONT_LEFT),B(SG_REAR_LEFT),B(SG_FRONT_RIGHT),B(SG_REAR_RIGHT)},
    {171,4,4,4,0},{161,(uint8_t)(k?1:0),0,0,0},{172,lv,0,0,0}};
#undef B
  for (int i=0;i<9&&!s;i++) { s=slow_frame(g,set[i][0],set[i][1],set[i][2],set[i][3],set[i][4]); catch_up(g); }
  static const uint8_t end[][2]={{180,0},{50,0},{181,0}};  /* no accidental calibration; button reports on; d-pad can't toggle the kick */
  for (int i=0;i<3&&!s;i++) s=slow_frame(g,end[i][0],end[i][1],0,0,0);
  if (!s) s=slow_frame(g,182,(uint8_t)(c->joystick?1:0),0,0,0);
  if (!s) s=slow_frame(g,183,0,0,0,0);
  g->kick_on=k; return s;
}
SGStatus sg_start(SGGun *g) {
  SGStatus s=frame(g,121,0,0,0,0); if (s) return s;
  nap(0.15); if ((s=frame(g,121,0,0,0,0))) return s;
  nap(0.015); return frame(g,50,0,0,0,0);                  /* firmware 1.9 may forget button reports when streaming starts */
}
SGStatus sg_swap_trigger(SGGun *g, int step, const SGMapping *m, int pump_kick) {
  uint8_t k=(uint8_t)(g->kick_on&&m->kick);
  switch (step) {
    case 0: return frame(g,60,0,100,0,m->action);   case 1: return frame(g,60,0,110,0,m->action);
    case 2: return frame(g,60,0,120,0,m->modifier); case 3: return frame(g,60,0,130,0,m->modifier);
    default: return frame(g,164,k,k,(uint8_t)(g->kick_on&&pump_kick),0);
  }
}
void sg_raw_buttons(const SGGun *g, uint8_t *first, uint8_t *second) { *first=g->s1; *second=g->s2; }
SGStatus sg_position(SGGun *g, double x, double y) {
  x=x<0?0:x>1?1:x; y=y<0?0:y>1?1:y; int a=(int)lrint(x*32767), b=(int)lrint(y*32767);
  return frame(g,40,(uint8_t)(a>>8),(uint8_t)a,(uint8_t)(b>>8),(uint8_t)b);
}
SGStatus sg_kick(SGGun *g, double now) {
  /* the gun has no known protection for its solenoid: at most 10 in a burst, then 4 a second */
  if (g->budget_t>0) g->budget+=(now-g->budget_t)*4;
  if (g->budget>10) g->budget=10;
  g->budget_t=now;
  if (!g->kick_on||now-g->last_kick<0.08||g->budget<1) return SG_OK;
  g->last_kick=now; g->budget-=1; return frame(g,168,0,0,0,0);
}
void sg_set_slots(SGGun *g, const uint8_t b[SG_BUTTONS]) { memcpy(g->slot,b,SG_BUTTONS); }
int sg_poll(SGGun *g, SGButtons *o) {
  uint8_t was1=g->s1, was2=g->s2, b[64]; ssize_t k; int changed=0;
  if (g->nrx<(int)sizeof g->rx-64&&(k=read(g->fd,b,sizeof b))>0) { memcpy(g->rx+g->nrx,b,(size_t)k); g->nrx+=(int)k; }
  int i=0;
  while (i<g->nrx) {
    if (g->rx[i]!=0xFE) { i++; continue; }
    if (g->nrx-i<4) break;
    if (g->rx[i+3]!=0x96) { i++; continue; }
    g->s1=g->rx[i+1]; g->s2=g->rx[i+2]; i+=4;
    if (g->s1!=was1||g->s2!=was2) { changed=1; break; }   /* one change per call, so quick taps are kept */
  }
  memmove(g->rx,g->rx+i,(size_t)(g->nrx-i)); g->nrx-=i;
  for (int q=0;q<SG_BUTTONS;q++) { int s=g->slot[q]; o->down[q]=((s&16?g->s2:g->s1)>>(s&15))&1; }
  o->changed=changed; return changed;
}
void sg_kick_off(SGGun *g) { slow_frame(g,161,0,0,0,0); slow_frame(g,172,0,0,0,0); slow_frame(g,167,0,0,0,0); g->kick_on=0; }
/* Non-blocking plus a flush, or closing a frozen gun can hang for minutes. */
void sg_close(SGGun *g) { if (!g) return; tcflush(g->fd,TCOFLUSH); close(g->fd); free(g); }
