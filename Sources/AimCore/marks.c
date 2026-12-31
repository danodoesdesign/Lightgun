/* What the marks look like, and where they go. The finder works from the same description, so it looks for exactly what's drawn. */
#include "finder.h"
#include <math.h>
#include <string.h>

/* Sizes are for a screen 1920 pixels wide. */
#define BOX 44           /* a black square with a white dot */
#define DOT 16
#define TARGET 60        /* a square in a square, black in white or white in black */
#define WHITE_FRAME 8
#define BLACK_FRAME 18
#define CODE 80          /* a black square in a white one, with 4 x 4 cells in it */
#define CODE_FRAME 8
#define CODE_RING 16
#define CELL 8
#define CODE_INSET 16    /* codes keep this far from the edge of the screen */

/* Where the boxes go on each of three screens, clockwise from the top, on a screen 1920 x 1080. All boxes look the same, so the
 * gaps between them say which is which, and which screen it is. No layout looks like another, or like itself upside down. */
static const short BOXES[MARK_SCREENS][8][2]={
  {{800,60},{1060,60},{1860,360},{1860,740},{1520,1020},{360,1020},{60,620},{60,380}},
  {{860,60},{1060,60},{1860,430},{1860,640},{1560,1020},{780,1020},{60,880},{60,220}},
  {{860,60},{1240,60},{1860,380},{1860,860},{1320,1020},{560,1020},{60,780},{60,430}}};
/* Which targets are dark in the middle: a bit for each of the first six. The one opposite is always the other way round, so
 * upside down is never mistaken. */
static const uint8_t TARGETS[MARK_SCREENS]={0x05,0x1e,0x2c};
/* A code for every place on every screen, all as different from each other as they can be whichever way they're turned. */
static const uint16_t CODES[MARK_SCREENS][8]={
  {0xe801,0x2899,0x0663,0x1136,0x550c,0x12b1,0x3901,0x9131},
  {0x60e2,0x232c,0x2836,0xa28c,0xa845,0x14c9,0x218d,0x690a},
  {0xab80,0x058e,0x828b,0x910d,0x2781,0x415c,0x260d,0x7405}};
static const int8_t CODE_PLACE[8][2]={{-1,-1},{1,-1},{1,1},{-1,1},{0,-1},{1,0},{0,1},{-1,0}};   /* corners, then the middle of each edge */

void plan_make(MarkStyle style, int screen, double aspect, Plan *p) {
  plan_make_scaled(style,screen,aspect,1,p);
}
void plan_make_scaled(MarkStyle style, int screen, double aspect, double scale, Plan *p) {
  scale=isfinite(scale)?fmax(.55,fmin(scale,1.)):1.;
  memset(p,0,sizeof *p); p->aspect=aspect; screen=(screen%MARK_SCREENS+MARK_SCREENS)%MARK_SCREENS;
  if (style==MARKS_BOXES) {
    p->n=8; p->s=scale*BOX/1920.; p->core[0]=(double)DOT/BOX;
    for (int i=0;i<8;i++) { p->x[i]=BOXES[screen][i][0]/960.-1; p->y[i]=(BOXES[screen][i][1]/540.-1)*aspect; }
  } else if (style==MARKS_TARGETS) {
    static const double along[5]={-1,-.6,0,.6,1};                      /* five along the top, five along the bottom, one on each side */
    p->n=12; p->s=scale*TARGET/1920.; p->core[0]=1-2.*BLACK_FRAME/TARGET; p->core[1]=1-2.*WHITE_FRAME/TARGET;
    for (int i=0;i<6;i++) {
      p->x[i]=(1-p->s)*(i<5?along[i]:1); p->y[i]=i<5?p->s-aspect:0; p->dark[i]=TARGETS[screen]>>i&1;
      p->x[6+i]=-p->x[i]; p->y[6+i]=-p->y[i]; p->dark[6+i]=!p->dark[i];
      /* On small targets a thin white ring can blur into a dot. Break
       * the half-turn symmetry with spacing as well as polarity, while
       * preserving the original full-size layout and old recordings. */
      if (scale<1) {
        static const double lower[5]={.84,.43,-.14,-.45,-.98};
        if (i<5) p->x[6+i]=lower[i]*(1-p->s);
        else p->y[6+i]=.39*(aspect-p->s);
      }
    }
  } else if (style==MARKS_CORNERS || style==MARKS_EDGES) {
    /* Four near-corner spots or six edge spots. Staggering the gaps
     * identifies each display and distinguishes it from its rotation. */
    static const short points[MARK_SCREENS][6][2]={
      {{-100,-100},{100,-68},{66,100},{-100,92},{8,-100},{-33,100}},
      {{-71,-100},{100,-97},{100,56},{-96,100},{35,-100},{-6,100}},
      {{-100,-79},{74,-100},{100,99},{-60,100},{-31,-100},{31,100}}};
    p->n=style==MARKS_CORNERS?4:6;
    p->s=scale*TARGET/1920.; p->core[0]=style==MARKS_CORNERS?.65:.60;
    for (int i=0;i<p->n;i++) {
      p->x[i]=(1-p->s)*points[screen][i][0]*.01;
      p->y[i]=(aspect-p->s)*points[screen][i][1]*.01;
    }
  } else if (style==MARKS_CODES) {
    p->n=8; p->s=scale*CODE/1920.; p->core[1]=1-2.*CODE_FRAME/CODE; double in=p->s+CODE_INSET/960.;
    for (int i=0;i<8;i++) { p->x[i]=CODE_PLACE[i][0]*(1-in); p->y[i]=CODE_PLACE[i][1]*(aspect-in); p->dark[i]=1; p->cells[i]=CODES[screen][i]; }
  }
}
int marks_places(MarkStyle style, int screen, double aspect, MarkPlace *out) {
  Plan p; plan_make(style,screen,aspect,&p); for (int i=0;i<p.n;i++) out[i]=(MarkPlace){p.x[i],p.y[i],p.s}; return p.n;
}
int marks_layout(MarkStyle style, int screen, int w, int h, MarkRect *out) {
  return marks_layout_scaled(style,screen,w,h,1,out);
}
int marks_layout_scaled(MarkStyle style, int screen, int w, int h, double scale, MarkRect *out) {
  if (w<=0 || h<=0 || !out) return 0;
  Plan p; plan_make_scaled(style,screen,(double)h/w,scale,&p); int n=0; const double half=w*.5;
  /* edges are rounded, not sizes, so nothing drifts */
  #define RECT(x0,y0,x1,y1,c) do { int a=(int)lrint(x0), b=(int)lrint(y0); out[n++]=(MarkRect){a,b,(int)lrint(x1)-a,(int)lrint(y1)-b,c}; } while (0)
  for (int i=0;i<p.n;i++) {
    double x=(p.x[i]+1)*half, y=(p.y[i]+p.aspect)*half, s=p.s*half, c=s*p.core[p.dark[i]];
    RECT(x-s,y-s,x+s,y+s,p.dark[i]); RECT(x-c,y-c,x+c,y+c,!p.dark[i]);
    if (p.cells[i]) for (int k=0;k<16;k++) if (p.cells[i]>>k&1) { double q=2*s*CELL/CODE; RECT(x+(k%4-2)*q,y+(k/4-2)*q,x+(k%4-1)*q,y+(k/4-1)*q,1); }
  }
  #undef RECT
  return n;
}
