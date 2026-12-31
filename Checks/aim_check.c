/* Matches simulated camera pictures to screen pictures with known answers. Run from the kit folder. */
#include "aimcore.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
static unsigned char *pgm(const char *p, int *w, int *h) { FILE *f=fopen(p,"rb"); if (!f||fscanf(f,"P5 %d %d 255",w,h)!=2) { printf("missing %s\n",p); exit(1); } fgetc(f); size_t n=(size_t)*w**h; unsigned char *b=malloc(n); if (fread(b,1,n,f)!=n) exit(1); fclose(f); return b; }
int main(void) {
  FILE *a=fopen("Checks/pictures/answers.txt","r"); int i,j,bad=0; double x,y; if (!a) { puts("run this from the kit folder"); return 1; }
  while (fscanf(a,"%d %d %lf %lf",&i,&j,&x,&y)==4) {
    char p[99]; int w,h,cw,ch; snprintf(p,99,"Checks/pictures/%d-screen.pgm",i); unsigned char *s=pgm(p,&w,&h); snprintf(p,99,"Checks/pictures/%d-camera-%d.pgm",i,j); unsigned char *c=pgm(p,&cw,&ch);
    AimEye *eye=eye_create(cw,ch,-0.1489); AimTracker *t=aim_create(w,h); aim_push_screen(t,s,w,0); clock_t q=clock(); eye_see(eye,c,cw,0,0); AimResult r=aim_process(t,eye,0,AIM_SEARCH); double first=(clock()-q)*1e3/CLOCKS_PER_SEC; aim_push_screen(t,s,w,1/60.); q=clock(); eye_see(eye,c,cw,0,1/60.); AimResult r2=aim_process(t,eye,0,AIM_SEARCH); double next=(clock()-q)*1e3/CLOCKS_PER_SEC;
    double e=100*hypot(r2.x-x,(r2.y-y)*h/w); int ok=r.state==AIM_ACQUIRED&&!r.trusted&&r2.state==AIM_TRACKING&&e<0.4; bad+=!ok;
    printf("%s screen %d picture %d: off by %.3f%% of the width, found in %.0f ms, followed in %.1f ms\n",ok?"ok  ":"FAIL",i,j,e,first,next); aim_destroy(t); eye_destroy(eye); free(s); free(c);
  }
  puts(bad?"FAILED":"aim checks passed"); return bad!=0; }
