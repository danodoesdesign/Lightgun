/* Runs the gun code against a pretend gun on a pseudo terminal. */
#define _GNU_SOURCE
#include "../Sources/SindenGun/sindengun.c"
#include <pthread.h>
#include <stdio.h>
static int fail;
#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n",__LINE__,#c); fail=1; } } while(0)
static uint8_t map[256], kickset[256][4]; static int frames, bad, kicks, started, authed, joy; static double tightest=9; static int lastx, lasty, ever_kick;
static uint8_t G[]="pretend-gun-phrase", H[]="pretend-host-phrase"; static int mfd; static volatile int stop;
static void rd(uint8_t *b, int n) { while (n&&!stop) { ssize_t k=read(mfd,b,n); if (k>0) { b+=k; n-=k; } else usleep(200); } }
static void *gun(void *a) { (void)a; double last=0; uint8_t f[7], x[32], o[32];
  while (!stop) { rd(f,7); if (stop) break; if (f[0]!=0xAA||f[6]!=0xBB) { bad++; continue; }
    double n=mono(); if (f[1]==60) { if (last&&n-last<tightest) tightest=n-last; last=n; map[f[3]]=f[5]; }
    frames++; switch (f[1]) {
      case 110: rd(x,32); sha256(x,32,G,sizeof G-1,o); (void)!write(mfd,o,32); break;
      case 109: for (int i=0;i<32;i++) x[i]=i*7; (void)!write(mfd,x,32); { uint8_t r[32]; rd(r,32); sha256(x,32,H,sizeof H-1,o); authed=!memcmp(r,o,32); (void)!write(mfd,authed?"true\n":"nope\n",5); } break;
      case 101: (void)!write(mfd,"\x02\x01",2); break;
      case 104: (void)!write(mfd,"\x28\x59",2); break;  case 105: (void)!write(mfd,"\x27\x55",2); break;
      case 111: (void)!write(mfd,"\x00\x09\x04\x02",4); break;
      case 121: started++; break; case 161: if (f[2]) ever_kick=1; memcpy(kickset[161],f+2,4); break; case 168: kicks++; break; case 182: joy=f[2]; break;
      case 40: lastx=f[2]<<8|f[3]; lasty=f[4]<<8|f[5]; break;
      case 167: case 172: (void)!write(mfd,"ok",2); /* fall through */
      default: memcpy(kickset[f[1]],f+2,4); } }
  return 0; }
int main(void) {
  uint8_t z[32]={0}, o[32]; sha256((const uint8_t*)"abc",3,z,0,o); CHECK(o[0]==0xba&&o[1]==0x78&&o[31]==0xad);
  mfd=posix_openpt(O_RDWR|O_NOCTTY); grantpt(mfd); unlockpt(mfd); fcntl(mfd,F_SETFL,O_NONBLOCK);
  struct termios t; int s=open(ptsname(mfd),O_RDWR|O_NOCTTY); tcgetattr(s,&t); cfmakeraw(&t); tcsetattr(s,TCSANOW,&t);
  pthread_t th; pthread_create(&th,0,gun,0); SGGun *g=0; CHECK(sg_open_fd(s,&g)==SG_OK);
  CHECK(sg_handshake(g)==SG_ERR_NO_KEYS); sg_set_phrases(G,sizeof G-1,H,sizeof H-1); CHECK(sg_handshake(g)==SG_OK); CHECK(authed);
  int a,b; CHECK(sg_firmware(g,&a,&b)==SG_OK&&a==2&&b==1); double x,y; CHECK(sg_bore(g,&x,&y)==SG_OK&&fabs(x-3.29)<.001&&fabs(y-.69)<.001);
  char id[65]; CHECK(sg_unique_id(g,id)==SG_OK&&!strcmp(id,"0942"));
  SGConfig quiet=sg_default_config(); CHECK(sg_configure(g,&quiet)==SG_OK); usleep(50000);
  CHECK(!ever_kick&&kickset[172][0]==0&&kickset[167][0]==0&&kickset[164][0]==0); sg_kick(g,1); usleep(20000); CHECK(kicks==0);  /* kick off means never on, not even for a moment */
  SGConfig c=sg_default_config(); c.kick_enabled=1; c.joystick=1; c.button[SG_FRONT_LEFT]=(SGMapping){'z',SG_MOD_COMMAND,1}; c.button[SG_TRIGGER].kick=0;
  CHECK(sg_configure(g,&c)==SG_OK); CHECK(sg_start(g)==SG_OK); CHECK(sg_position(g,.5,1.7)==SG_OK); usleep(50000);
  CHECK(map[100]==255&&map[101]=='z'&&map[111]=='z'&&map[121]==0x83&&map[131]==0x83&&map[109]==253&&map[105]==218);
  CHECK(kickset[164][0]==0&&kickset[165][0]==1&&kickset[165][1]==0&&kickset[172][0]==150&&kickset[161][0]==1&&kickset[181][0]==0&&joy==1);
  CHECK(started==2&&lastx==16384&&lasty==32767&&tightest>0.012&&bad==0);
  SGButtons sb; uint8_t ev[]={0xFE,1,0,0x96,0xFE,0,0,0x96,0xFE,4,1,0x96,0xFE}; (void)!write(mfd,ev,sizeof ev); usleep(20000);
  CHECK(sg_poll(g,&sb)&&sb.down[SG_TRIGGER]); CHECK(sg_poll(g,&sb)&&!sb.down[SG_TRIGGER]); CHECK(sg_poll(g,&sb)&&sb.down[SG_FRONT_LEFT]&&sb.down[SG_UP]&&!sb.down[SG_PUMP]); CHECK(!sg_poll(g,&sb));
  for (int i=0;i<600;i++) sg_kick(g,100+i*.01); usleep(50000); printf("kicks in 6 s of hammering: %d\n",kicks); CHECK(kicks>20&&kicks<=36);
  sg_kick_off(g); usleep(30000); CHECK(kickset[161][0]==0&&kickset[172][0]==0);
  SGMapping reload={'r',SG_MOD_SHIFT,1}; for (int i=0;i<SG_SWAP_STEPS;i++) { CHECK(sg_swap_trigger(g,i,&reload,1)==SG_OK); usleep(15000); } usleep(30000);
  CHECK(map[100]=='r'&&map[110]=='r'&&map[120]==0x81&&map[130]==0x81&&kickset[164][0]==0&&kickset[164][2]==0);  /* the kick is off by now */
  stop=1; pthread_join(th,0); double t0=mono(); SGStatus st=SG_OK; for (int i=0;i<20000&&!st;i++) st=sg_position(g,.1,.1);  /* gun has frozen */
  CHECK(st==SG_ERR_NOT_READING&&mono()-t0<1); t0=mono(); sg_close(g); CHECK(mono()-t0<.5);
  puts(fail?"FAILED":"gun tests passed"); return fail; }
