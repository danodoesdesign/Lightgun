/* How it works
 *   1. Marks drawn on the screen are the quickest and surest thing to go by, and finder.c finds them. The rest is for
 *      when there are none, or they're out of view or can't be made out: it goes by what the screen shows.
 *   2. The newest screen picture is given a dark margin, so the lit edge of the screen itself
 *      becomes part of the pattern. That is what stands in for a white border. Its pale tones are
 *      squeezed the way an over-exposed camera squeezes them, so what the camera can't see doesn't count.
 *   3. Screen and camera pictures are contrast-normalised, so exposure, projector gamma, room
 *      light and vignetting mostly cancel out.
 *   4. If there is no previous aim, the way the picture's straight lines run gives the camera's tilt
 *      and roll. The picture is squared up by that, and the screen is slid over it at several sizes.
 *   5. The match is refined to a full perspective fit (coarse to fine), and scored. A flat rectangle
 *      seen by a camera whose lens is known can only look certain ways, which keeps plain screens
 *      steady and rules out most things that aren't the screen. */
#define _GNU_SOURCE
#include "aimcore.h"
#include "finder.h"
#include "geometry.h"
#include <stdlib.h>
#ifdef __APPLE__
#include <dispatch/dispatch.h>
#endif

#define NREF 11          /* screen pyramid, each level 1/sqrt(2) of the last */
#define NCAM 4           /* camera pyramid, each level half of the last */
#define NHIST 12         /* recent screen pictures kept, for scrolling and video */
#define MAXPTS 2200
#define MARGIN 0.12      /* dark margin, as a share of the screen width */
#define RAD 7            /* contrast window radius, pixels */
#define WIN (2*RAD+1)
#define NEDGE 2400       /* bits of edge used to find the tilt */
#define NLINE 3          /* camera angles worked out from the picture's lines */
#define NVIEW 6          /* and with the last known one and a couple of spares */
#define VW 112           /* the squared-up picture, about the resolution of the smallest camera level */
#define VH 84
#define NSIZE 20         /* screen sizes tried */
#define REACH 1.15       /* how far past the edge of the screen the aim may be, 1 = on the edge */
#define NCAND 20
#define LOOSE 0.004      /* how far the aim may slip without the match minding, in half screen widths */
#define TURNED 0.1       /* how much better a match must be to believe the gun is on its side or upside down */
#define COARSE_PTS 110
#define COVER 0.25f      /* how much it counts that a place explains the whole picture */
#define LANES 4          /* the search is shared between this many cores */

typedef struct { int w, h; float *p; } Img;
typedef struct { float x, y, t, gx, gy; } Pt;     /* x, y: screen half-widths from the centre */
typedef struct { double time; int valid, ready, dark; Pt *pts[NREF]; int npts[NREF]; uint8_t *raw; } Ref;   /* ready: a bit for each level whose points have been picked */
typedef struct { double H[9], score, size, cx, cy; int quad; } Cand;
typedef struct { float l[3], w; } Edge;           /* a bit of straight edge: the plane through it and the camera, and how clean it is */
typedef struct { double R[9], support; float *pic, *sq, *in, *sum; } Square;   /* a guess at the camera's angle, and the picture squared up by it. sum: totals of sq up and left of each place */
typedef struct { float *a, *b, *line[6], *ring; int *xi; } Work;   /* room to work in: two whole pictures and some rows */
typedef struct { double H[9], score, loose; int used, ref; } Match;
static const double OK=0.55, WEAK=0.7, GOOD=0.85;

/* What doesn't depend on any screen. Nothing is made before it's needed: while the marks are in sight, most of it never is. */
struct AimEye {
  int w, h; double k1, shutter, time; uint8_t *luma;
  Img grey[NCAM], cam[NCAM]; int made, ready; float low; Work k;    /* the picture at each size, and the same contrast-normalised. made: how many of the first, ready: a bit for each of the second */
  Square view[NVIEW]; int lines; Edge *edge; float *lane[LANES]; size_t room;   /* lines: how many of the views come from the picture's lines, -1 if they haven't been looked at */
  Finder *finder; MarkStyle style; Plan plan[MARK_SCREENS]; int screens;
  Sight found[MARK_SCREENS], held[MARK_SCREENS]; int looked;        /* the marks found by looking everywhere, and those the trackers follow */
};
struct AimTracker {
  int sw, sh; double bore[2]; Ref ref[NHIST]; int cur;
  Img lv[NREF]; double scr[NREF]; int of, upto; float low, tone[256]; Work k;   /* one screen picture shrunk step by step: which one, how far, and its contrast floor */
  double H[9], V[9]; int have, sure, agree, lostrun, known, spare, weak; double home, last[9];   /* home: the roll it was last sure of, 0 = upright. last: that camera angle. weak: how many pictures in a row have barely matched */
  double tlast, tprev, lag;                                         /* lag: how old the screen picture is when the camera sees it */
  Track track; double plain; int beat;                              /* its marks, and how well it would do without them */
};

/* ---------- small helpers ---------- */
static void unit(double *H) { double k=1/H[8]; for (int i=0;i<9;i++) H[i]*=k; }
static int solve8(double *A, double *b) {
  enum { n=8 };
  for (int c=0;c<n;c++) {
    int p=c;
    for (int r=c+1;r<n;r++) if (fabs(A[r*n+c])>fabs(A[p*n+c])) p=r;
    if (!(fabs(A[p*n+c])>1e-14)) return 0;
    if (p!=c) { for (int k=0;k<n;k++){double t=A[c*n+k];A[c*n+k]=A[p*n+k];A[p*n+k]=t;} double t=b[c];b[c]=b[p];b[p]=t; }
    for (int r=c+1;r<n;r++) { double f=A[r*n+c]/A[c*n+c]; for (int k=c;k<n;k++) A[r*n+k]-=f*A[c*n+k]; b[r]-=f*b[c]; }
  }
  for (int r=n-1;r>=0;r--) { double s=b[r]; for (int k=r+1;k<n;k++) s-=A[r*n+k]*b[k]; b[r]=s/A[r*n+r]; }
  return 1;
}
static int work_make(Work *k, int w, int h) {
  const size_t n=(size_t)w*h, row=(size_t)w+64; int ok=(k->a=calloc(n,4))&&(k->b=calloc(n,4))&&(k->ring=calloc(row*2*WIN,4))&&(k->xi=calloc(row,sizeof(int)));
  for (int i=0;i<6;i++) ok=(k->line[i]=calloc(row,4))&&ok;
  return ok;
}
static void work_free(Work *k) { free(k->a); free(k->b); free(k->ring); free(k->xi); for (int i=0;i<6;i++) free(k->line[i]); }

/* ---------- pictures ---------- */
/* Contrast floor: a share of the picture's own bright level, so dim clutter around a bright screen
 * stays quiet while a dark room or a dark game still counts. */
static float floor_for(const float *s, int n, float low) {
  int hist[64]={0}; for (int i=0;i<n;i+=7) { int k=(int)(s[i]*0.25f); hist[k<0?0:k>63?63:k]++; }
  int left=n/7/250, k=63; while (k>0&&(left-=hist[k])>0) k--;
  float f=0.045f*(k*4+2); return f<low?low:f;
}
/* Sums of 15 neighbours. 15 = 3 x 5, so two short sums do it, which the compiler turns into SIMD; a running total it can't. */
static void row15(const float *restrict p, float *restrict o, float *restrict m, int w) {
  for (int x=0;x<w+12;x++) m[x]=p[x]+p[x+1]+p[x+2];
  for (int x=0;x<w;x++) o[x]=m[x]+m[x+3]+m[x+6]+m[x+9]+m[x+12];
}
/* How far each spot is from the average of the 15 x 15 window round it, measured against how much that window varies. */
static void contrast(const Work *k, const float *s, float *d, int w, int h, float floor_sd) {
  float *ms=k->line[0], *qs=k->line[1], *pad=k->line[2], *pq=k->line[3], *m=k->line[4], *in=k->line[5];
  memset(ms,0,(size_t)w*4); memset(qs,0,(size_t)w*4); memset(pad,0,(size_t)(w+2*RAD)*4); memset(pq,0,(size_t)(w+2*RAD)*4);
  for (int x=0;x<w;x++) in[x]=1.0f/((x+RAD<w?x+RAD:w-1)-(x>RAD?x-RAD:0)+1);
  for (int y=0;y<h+RAD;y++) {
    float *a=k->ring+(size_t)(y%WIN)*2*w, *b=a+w;
    if (y>=WIN) for (int x=0;x<w;x++) { ms[x]-=a[x]; qs[x]-=b[x]; }
    if (y<h) {
      const float *q=s+(size_t)y*w; for (int x=0;x<w;x++) { pad[x+RAD]=q[x]; pq[x+RAD]=q[x]*q[x]; }
      row15(pad,a,m,w); row15(pq,b,m,w); for (int x=0;x<w;x++) { ms[x]+=a[x]; qs[x]+=b[x]; }
    } else memset(a,0,(size_t)2*w*4);
    int o=y-RAD; if (o<0) continue;
    float iy=1.0f/((o+RAD<h?o+RAD:h-1)-(o>RAD?o-RAD:0)+1), *z=d+(size_t)o*w; const float *q=s+(size_t)o*w;
    for (int x=0;x<w;x++) { float n=in[x]*iy, u=ms[x]*n, v=qs[x]*n-u*u, e=(q[x]-u)/(sqrtf(v>0?v:0)+floor_sd); z[x]=e>2.5f?2.5f:e<-2.5f?-2.5f:e; }
  }
}
static void smooth(const Work *k, const float *s, float *d, int w, int h) {
  float *m=k->a;
  for (int y=0;y<h;y++) {
    const float *a=s+(size_t)y*w; float *b=m+(size_t)y*w; b[0]=a[0]; b[w-1]=a[w-1];
    for (int x=1;x<w-1;x++) b[x]=0.25f*a[x-1]+0.5f*a[x]+0.25f*a[x+1];
  }
  for (int y=0;y<h;y++) {
    const float *a=m+(size_t)(y?y-1:0)*w, *b=m+(size_t)y*w, *c=m+(size_t)(y<h-1?y+1:h-1)*w; float *o=d+(size_t)y*w;
    for (int x=0;x<w;x++) o[x]=0.25f*a[x]+0.5f*b[x]+0.25f*c[x];
  }
}
static inline float sample(const Img *im, float x, float y) {
  int xi=(int)x, yi=(int)y; float fx=x-xi, fy=y-yi; const float *p=im->p+(size_t)yi*im->w+xi;
  return (p[0]*(1-fx)+p[1]*fx)*(1-fy)+(p[im->w]*(1-fx)+p[im->w+1]*fx)*fy;
}
/* Shrinks s (w x h) by k about its middle. */
static void shrink(const Work *t, const float *s, int w, int h, float *d, int W, int H, double k) {
  float *f=t->line[0], *row=t->line[1]; int *xi=t->xi;
  for (int x=0;x<W;x++) { float q=(float)((x+.5-W*.5)*k+w*.5-.5); q=q<0?0:q>w-1.01f?w-1.01f:q; xi[x]=(int)q; f[x]=q-xi[x]; }
  for (int y=0;y<H;y++) {
    float q=(float)((y+.5-H*.5)*k+h*.5-.5); q=q<0?0:q>h-1.01f?h-1.01f:q; int yi=(int)q; float g=q-yi; const float *a=s+(size_t)yi*w, *b=a+w; float *o=d+(size_t)y*W;
    for (int x=0;x<w;x++) row[x]=a[x]+(b[x]-a[x])*g;
    for (int x=0;x<W;x++) { const float *p=row+xi[x]; o[x]=p[0]+(p[1]-p[0])*f[x]; }
  }
}
/* The camera's picture at one size, contrast-normalised. */
static const Img *camera(AimEye *e, int l) {
  static const float quiet[NCAM]={3,2,1.2f,0.8f};                  /* noise averages out as the picture shrinks */
  for (;e->made<=l;e->made++) {
    const int i=e->made, w=e->grey[i].w, h=e->grey[i].h; float *o=e->grey[i].p;
    if (!i) { for (int k=0;k<w*h;k++) o[k]=e->luma[k]; smooth(&e->k,o,o,w,h); e->low=floor_for(o,w*h,0); continue; }
    const Img *p=&e->grey[i-1]; const int pw=p->w; smooth(&e->k,p->p,e->k.b,pw,p->h);
    for (int y=0;y<h;y++) { const float *q=e->k.b+(size_t)2*y*pw; float *r=o+(size_t)y*w; for (int x=0;x<w;x++) r[x]=.25f*(q[2*x]+q[2*x+1]+q[2*x+pw]+q[2*x+pw+1]); }
  }
  if (!(e->ready>>l&1)) { e->ready|=1<<l; contrast(&e->k,e->grey[l].p,e->cam[l].p,e->cam[l].w,e->cam[l].h,e->low>quiet[l]?e->low:quiet[l]); }
  return &e->cam[l];
}

static void add_point(const AimTracker *t, Ref *r, const Img *im, int l, int i) {
  const int w=im->w; const double hs=t->scr[l]*0.5; if (r->npts[l]>=MAXPTS) return;
  Pt *p=&r->pts[l][r->npts[l]++];
  p->x=(float)((i%w+0.5-w*0.5)/hs); p->y=(float)((i/w+0.5-im->h*0.5)/hs); p->t=im->p[i];
  p->gx=0.5f*(im->p[i+1]-im->p[i-1])*(float)hs; p->gy=0.5f*(im->p[i+w]-im->p[i-w])*(float)hs;
}
/* Two points per cell, so they are spread over the picture: the strongest edge, which steers the
 * fit, and an ordinary one. The ordinary ones catch detail that should not be there. */
static void pick_points(const AimTracker *t, Ref *r, const Img *im, int l) {
  const int w=im->w, h=im->h; r->npts[l]=0;
  int cell=(int)ceil(sqrt((double)w*h/(MAXPTS*0.5))); if (cell<1) cell=1;
  unsigned rnd=12345; float *g=t->k.a;
  for (int y0=1;y0<h-1;y0+=cell) {
    int y1=y0+cell<h-1?y0+cell:h-1;
    for (int y=y0;y<y1;y++) { const float *p=im->p+(size_t)y*w; float *o=g+(size_t)(y-y0)*w; for (int x=1;x<w-1;x++) { float a=p[x+1]-p[x-1], b=p[x+w]-p[x-w]; o[x]=a*a+b*b; } }
    for (int x0=1;x0<w-1;x0+=cell) {
      float best=0.12f; int bi=-1, x1=x0+cell<w-1?x0+cell:w-1;
      for (int y=y0;y<y1;y++) {
        const float *o=g+(size_t)(y-y0)*w; float m=0; for (int x=x0;x<x1;x++) m=o[x]>m?o[x]:m;
        if (m>best) { best=m; int x=x0; while (x<x1-1&&o[x]<m) x++; bi=y*w+x; }
      }
      rnd=rnd*1103515245u+12345u; int x=x0+(int)((rnd>>16)%(unsigned)cell), y=y0+(int)((rnd>>24)%(unsigned)cell);
      if (x>w-2) x=w-2;
      if (y>h-2) y=h-2;
      if (bi>=0) add_point(t,r,im,l,bi);
      if (y*w+x!=bi) add_point(t,r,im,l,y*w+x);
    }
  }
}
/* Makes one level of a screen picture ready to match against. Most pictures of most screens are never needed, or only at two or three sizes. */
static void need(AimTracker *t, Ref *r, int l) {
  if (r->ready>>l&1) return;
  const int of=(int)(r-t->ref); float *b=t->k.b; if (t->of!=of) { t->of=of; t->upto=-1; }
  while (t->upto<l) {
    const Img *im=&t->lv[++t->upto], *p=im-1;
    if (t->upto) { smooth(&t->k,p->p,b,p->w,p->h); shrink(&t->k,b,p->w,p->h,im->p,im->w,im->h,t->scr[t->upto-1]/t->scr[t->upto]); continue; }
    const int mg=(im->w-t->sw)/2; memset(im->p,0,(size_t)im->w*im->h*4);
    for (int y=0;y<t->sh;y++) { const uint8_t *a=r->raw+(size_t)y*t->sw; float *o=im->p+(size_t)(y+mg)*im->w+mg; for (int x=0;x<t->sw;x++) o[x]=t->tone[a[x]]; }
    smooth(&t->k,im->p,im->p,im->w,im->h); t->low=floor_for(im->p,im->w*im->h,3.5f);
  }
  const Img o={t->lv[l].w,t->lv[l].h,b}; contrast(&t->k,t->lv[l].p,b,o.w,o.h,t->low); pick_points(t,r,&o,l); r->ready|=1<<l;
}
/* The level where the screen is about this many pixels wide. */
static int level_for(const AimTracker *t, double wide) { double bd=1e9; int l=0; for (int i=0;i<NREF;i++) { double d=fabs(log(t->scr[i]/wide)); if (d<bd) { bd=d; l=i; } } return l; }

void aim_push_screen(AimTracker *t, const uint8_t *luma, int stride, double time) {
  Ref *c=&t->ref[t->cur]; const int w=t->sw, h=t->sh;
  if (c->valid) {                                   /* nothing visible changed: keep it */
    int diff=0, n=0;
    for (int y=0;y<h;y+=2) for (int x=(y>>1)&1;x<w;x+=2) { diff+=abs(luma[(size_t)y*stride+x]-c->raw[(size_t)y*w+x])>8; n++; }
    if (diff*4000L<n) { c->time=time; return; }
  }
  t->cur=(t->cur+1)%NHIST; Ref *r=&t->ref[t->cur]; r->time=time; r->valid=1; r->ready=0; if (t->of==t->cur) t->of=-1;
  for (int y=0;y<h;y++) memcpy(r->raw+(size_t)y*w,luma+(size_t)y*stride,(size_t)w);
  /* A black rectangle and its 180-degree rotation look the same. On a
   * mostly black screen, only the marks can disambiguate a new pose.
   * Sample inside the outer band so the marks themselves don't count. */
  r->dark=1;
  for (int y=h/8;y<h-h/8&&r->dark;y+=1+h/18) for (int x=w/8;x<w-w/8;x+=1+w/32) {
    if (r->raw[(size_t)y*w+x]>26) { r->dark=0; break; }
  }
}

/* ---------- could a hand-held gun really see the screen like this? ---------- */
/* A flat rectangle seen through this lens. c[0]: how far its sides are from square, c[1]: how far its shape is off, as a
 * share. Both are 0 for a perfect one. dc: how they change with the eight numbers fit() solves for. */
static void shape(const double *H, double *c, double (*dc)[8]) {
  double m[3][3]; for (int j=0;j<3;j++) { m[j][0]=H[j]/FOCAL; m[j][1]=H[3+j]/FOCAL; m[j][2]=H[6+j]; }
  double aa=dot3(m[0],m[0]), bb=dot3(m[1],m[1]), n=1/sqrt(aa*bb); c[0]=dot3(m[0],m[1])*n; c[1]=0.5*log(aa/bb);
  if (!dc) return;
  memset(dc,0,16*sizeof(double));
  for (int r=0;r<3;r++) for (int j=0;j<2;j++) {
    double own=-dot3(m[r],m[j])/(j?bb:aa); dc[0][r*3+j]=-dot3(m[r],m[!j])*n-c[0]*own; dc[1][r*3+j]=j?-own:own;
  }
}
static int sane(const AimTracker *t, const double *H) {
  double a=(double)t->sh/t->sw, c[2];
  for (int i=0;i<4;i++) if (H[6]*(i&1?1:-1)+H[7]*(i&2?a:-a)+H[8]<=0.05) return 0;
  if (!(H[0]*H[4]-H[1]*H[3]>0)) return 0;                          /* a mirror image */
  shape(H,c,0); double size=hypot(H[0],H[3]);
  return fabs(c[0])<0.14&&fabs(c[1])<0.14&&size>0.12&&size<6;
}

/* ---------- fit the screen picture to the camera picture ---------- */
enum { FIT_SHIFT, FIT_FULL };
/* The screen level whose pixels are the size of the camera's, near where the gun aims. */
static int level_near(const AimTracker *t, const double *H, const double *Hi, int cam_w) {
  double cx, cy, u0, v0, u1, v1, a=(double)t->sh/t->sw;
  app(Hi,0,0,&cx,&cy); cx=cx<-.7?-.7:cx>.7?.7:cx; cy=cy<-.7*a?-.7*a:cy>.7*a?.7*a:cy;
  app(H,cx-.05,cy,&u0,&v0); app(H,cx+.05,cy,&u1,&v1); return level_for(t,hypot(u1-u0,v1-v0)/0.1*cam_w);
}
/* loose: if not 0, gets how loosely the picture holds the aim, in screen half widths */
static double fit(AimTracker *t, AimEye *e, Ref *r, double *H, int cl, int iters, int mode, int every, int *used, double *loose) {
  const Img *ci=camera(e,cl); const double s=ci->w*0.5, hx=ci->w*0.5-0.5, hy=ci->h*0.5-0.5, k1=e->k1;
  double Hi[9]; if (used) *used=0;
  if (loose) *loose=9;
  if (!inv3(H,Hi)) return 0;
  const int l=level_near(t,H,Hi,ci->w); need(t,r,l);
  const Pt *pts=r->pts[l]; int n=r->npts[l], m=0, step=every>0?n/every+1:1; double score=0, sig=0.8;
  float cv[MAXPTS]; int id[MAXPTS];
  for (int it=0;it<=iters;it++) {
    double A[64]={0}, b[8]={0}, tc=0, cc=0, tt=0, all=0, ab=0; m=0;
    for (int i=0;i<n;i+=step) {
      const Pt *p=&pts[i]; all+=p->t*p->t; double w=H[6]*p->x+H[7]*p->y+H[8]; if (w<1e-3) continue;
      double u=(H[0]*p->x+H[1]*p->y+H[2])/w, v=(H[3]*p->x+H[4]*p->y+H[5])/w, r2=u*u+v*v; if (r2>3) continue;
      double f=bend(k1,r2)*s; float x=(float)(u*f+hx), y=(float)(v*f+hy);
      if (!(x>=1&&y>=1&&x<ci->w-2&&y<ci->h-2)) continue;
      float c=sample(ci,x,y); cv[m]=c; id[m++]=i; tc+=c*p->t; cc+=c*c; tt+=p->t*p->t;
    }
    if (m<30||tt<0.08*all) return 0;
    score=tc/sqrt(cc*tt+1e-9);
    if (it==iters&&!loose) break;
    double g=tc/(cc+1e-9); g=g<0.5?0.5:g>2?2:g;
    for (int k=0;k<m;k++) {
      const Pt *p=&pts[id[k]]; double d=g*cv[k]-p->t, ae=fabs(d), wt=ae<sig?1:sig/ae; ab+=ae; if (ae>3*sig) wt*=0.3;
      double x=p->x, y=p->y, gx=p->gx, gy=p->gy, gg=gx*x+gy*y, J[8]={gx*x,gx*y,gx,gy*x,gy*y,gy,-gg*x,-gg*y};
      if (mode==FIT_SHIFT) { J[0]=gg; J[1]=gy*x-gx*y; J[3]=J[4]=J[6]=J[7]=0; }   /* shift, size and roll */
      for (int i=0;i<8;i++) { double wj=wt*J[i]; b[i]+=wj*d; for (int c=i;c<8;c++) A[i*8+c]+=wj*J[c]; }
    }
    sig=1.2*ab/m; if (sig<0.2) sig=0.2;
    double tr=0; for (int i=0;i<8;i++) { tr+=A[i*9]; for (int c=0;c<i;c++) A[i*8+c]=A[c*8+i]; }
    if (mode==FIT_FULL) {                                          /* keep it a rectangle, as far as the picture allows */
      double c[2], dc[2][8], k=4*sig*sig/(0.012*0.012); shape(H,c,dc);
      for (int q=0;q<2;q++) for (int i=0;i<8;i++) { b[i]-=k*dc[q][i]*c[q]; for (int j=0;j<8;j++) A[i*8+j]+=k*dc[q][i]*dc[q][j]; }
    }
    if (it==iters) {                                               /* how far could the aim move without the match minding? */
      double z=0; for (int i=0;i<8;i++) A[i*9]+=1e-7*tr;
      if (!inv3(H,Hi)) return 0;
      for (int q=0;q<2;q++) {
        double X=Hi[2]/Hi[8], Y=Hi[5]/Hi[8], J[8]={q?0:X,q?0:Y,!q,q?X:0,q?Y:0,q,-X*(q?Y:X),-Y*(q?Y:X)}, B[64], v[8];
        memcpy(B,A,sizeof B); memcpy(v,J,sizeof v); if (!solve8(B,v)) { z=1e9; break; }
        for (int i=0;i<8;i++) z+=J[i]*v[i];
      }
      *loose=sig*sqrt(z>0?z:0); break;
    }
    /* a plain screen can leave the perspective terms loose: lean on the starting view */
    for (int i=0;i<8;i++) A[i*9]+=tr*(i>=6?2e-4:2e-6);
    if (mode==FIT_SHIFT) A[3*9]=A[4*9]=A[6*9]=A[7*9]=1;
    if (!solve8(A,b)) return 0;
    double D[9]={1+b[0],b[1],b[2],b[3],1+b[4],b[5],b[6],b[7],1}, Di[9];
    if (mode==FIT_SHIFT) { D[1]=-b[1]; D[3]=b[1]; D[4]=1+b[0]; }
    if (!inv3(D,Di)) return 0;
    mul3(H,Di,H); unit(H);
    if ((fabs(b[2])+fabs(b[5]))*t->scr[l]<0.015) it=iters-1;
  }
  if (used) *used=m;
  return score>0?score:0;
}
/* How well the picture matches where no mark covers the screen. */
static double match_without(AimTracker *t, AimEye *e, Ref *r, const double *H, const Plan *p) {
  const Img *ci=camera(e,1); const double s=ci->w*0.5; double Hi[9], tc=0, cc=0, tt=0, all=0; if (!inv3(H,Hi)) return 0;
  const int l=level_near(t,H,Hi,ci->w); need(t,r,l); const double over=p->s+4/t->scr[l];
  for (int i=0;i<r->npts[l];i++) {
    const Pt *q=&r->pts[l][i]; int own=0; for (int k=0;k<p->n;k++) own|=fabs(q->x-p->x[k])<over&&fabs(q->y-p->y[k])<over;
    if (own) continue;
    all+=q->t*q->t; double w=H[6]*q->x+H[7]*q->y+H[8]; if (w<1e-3) continue;
    double u=(H[0]*q->x+H[1]*q->y+H[2])/w, v=(H[3]*q->x+H[4]*q->y+H[5])/w, r2=u*u+v*v; if (r2>3) continue;
    double f=bend(e->k1,r2)*s; float x=(float)(u*f+s-.5), y=(float)(v*f+ci->h*.5-.5); if (!(x>=1&&y>=1&&x<ci->w-2&&y<ci->h-2)) continue;
    float c=sample(ci,x,y); tc+=c*q->t; cc+=c*c; tt+=q->t*q->t;
  }
  return tt<0.08*all||tc<0?0:tc/sqrt(cc*tt+1e-9);
}

/* ---------- which way is the camera turned? ---------- */
/* Screens are full of straight lines, and so is their lit edge, and they all run along or down the screen. Seen by a tilted
 * camera they fan out, so the way they run gives the tilt and the roll, apart from which way up the screen is. */
static double turn_diff(double a, double b) { return fabs(remainder(a-b,2*M_PI)); }
static double roll_of(const double *H) { return atan2(H[3],H[0]); }
static int find_edges(AimEye *e, Edge *out) {
  enum { C=8 }; int n=0;
  for (int l=2;l>=1;l--) {
    const Img *im=camera(e,l); const int w=im->w, h=im->h, st=l==2?C/2:C; const double hs=w*0.5;
    for (int y0=2;y0+C<=h-2;y0+=st) for (int x0=2;x0+C<=w-2;x0+=st) {
      float xx=0, xy=0, yy=0, sx=0, sy=0;
      for (int y=0;y<C;y++) {
        const float *p=im->p+(size_t)(y0+y)*w+x0;
        for (int x=0;x<C;x++) { float gx=p[x+1]-p[x-1], gy=p[x+w]-p[x-w], g=gx*gx+gy*gy; xx+=gx*gx; xy+=gx*gy; yy+=gy*gy; sx+=g*x; sy+=g*y; }
      }
      float en=xx+yy, clean=sqrtf((xx-yy)*(xx-yy)+4*xy*xy)/(en+1e-6f); if (en<1.5f||clean<0.2f||n==NEDGE) continue;
      double th=0.5*atan2(2*xy,xx-yy), u=(x0+sx/en+.5-hs)/hs, v=(y0+sy/en+.5-h*.5)/hs, ex=-sin(th)*.02, ey=cos(th)*.02, A[3], B[3], L[3];
      double fa=unbend(e->k1,(u+ex)*(u+ex)+(v+ey)*(v+ey))/FOCAL, fb=unbend(e->k1,(u-ex)*(u-ex)+(v-ey)*(v-ey))/FOCAL;
      A[0]=(u+ex)*fa; A[1]=(v+ey)*fa; A[2]=1; B[0]=(u-ex)*fb; B[1]=(v-ey)*fb; B[2]=1; cross3(A,B,L); double k=1/sqrt(dot3(L,L));
      out[n]=(Edge){{(float)(L[0]*k),(float)(L[1]*k),(float)(L[2]*k)},clean*clean*sqrtf(sqrtf(en))}; n++;
    }
  }
  return n;
}
static void columns(const double *x, const double *y, const double *z, double *R) { for (int i=0;i<3;i++) { R[i*3]=x[i]; R[i*3+1]=y[i]; R[i*3+2]=z[i]; } }
/* Makes x and y square to each other and of length 1, with z square to both. */
static void straight(double *x, double *y, double *z) {
  double k=1/sqrt(dot3(x,x)); for (int j=0;j<3;j++) x[j]*=k;
  k=dot3(x,y); for (int j=0;j<3;j++) y[j]-=k*x[j];
  k=1/sqrt(dot3(y,y)); for (int j=0;j<3;j++) y[j]*=k;
  cross3(x,y,z);
}
/* The camera's angle if the screen faces along n and is turned by `roll`. */
static void facing(double p, double q, double roll, double *R) {
  double k=1/sqrt(1+p*p+q*q), n[3]={p*k,q*k,k}, s=1/(1+k), co=cos(roll), si=sin(roll), x[3], y[3];
  double a[3]={1-n[0]*n[0]*s,-n[0]*n[1]*s,-n[0]}, b[3]={-n[0]*n[1]*s,1-n[1]*n[1]*s,-n[1]};
  for (int i=0;i<3;i++) { x[i]=co*a[i]+si*b[i]; y[i]=co*b[i]-si*a[i]; }
  columns(x,y,n,R);
}
/* Angle of (x, y) as a share of a quarter turn, 0 to 1, good to a quarter of a degree. */
static inline float quarter(float y, float x) {
  float ax=fabsf(x), ay=fabsf(y), hi=ax>ay?ax:ay, r=(ax<ay?ax:ay)/(hi+1e-12f), a=r*(0.5f+0.1738f*(1-r));
  if (ay>ax) a=1-a;
  if ((x<0)!=(y<0)) a=1-a;
  return a<0.9999f?a:0;
}
static float line_up(const Edge *e, int n, double p, double q, double *roll) {
  enum { B=60 }; double R[9]; facing(p,q,0,R); float a=(float)R[0], b=(float)R[3], c=(float)R[6], d=(float)R[1], f=(float)R[4], g=(float)R[7], h[B+4]={0}, best=0; int at=0;
  for (int i=0;i<n;i+=3) h[(int)(quarter(d*e[i].l[0]+f*e[i].l[1]+g*e[i].l[2],a*e[i].l[0]+b*e[i].l[1]+c*e[i].l[2])*B)+2]+=e[i].w;
  h[1]=h[B+1]; h[0]=h[B]; h[B+2]=h[2]; h[B+3]=h[3];
  for (int i=2;i<B+2;i++) { float s=h[i-1]+2*h[i]+h[i+1]; if (s>best) { best=s; at=i-2; } }
  double r=(at+.5)/B*(M_PI/2); *roll=r>M_PI/4?r-M_PI/2:r; return best;
}
/* Small turns that bring every edge square to one side of the screen or the other. */
static double square_up(const Edge *e, int n, double *R) {
  double sum=0;
  for (int it=0;it<=6;it++) {
    double s=it<2?.06:it<4?.035:.02, A[9]={0}, g[3]={0}; sum=0;
    for (int i=0;i<n;i++) {
      const float *l=e[i].l; double a=R[0]*l[0]+R[3]*l[1]+R[6]*l[2], b=R[1]*l[0]+R[4]*l[1]+R[7]*l[2], c=R[2]*l[0]+R[5]*l[1]+R[8]*l[2];
      int along=a*a<b*b; double r=along?a:b, J[3]={along?0:c,along?-c:0,along?b:-a}, m=a*a+b*b+1e-12, z=r*r/(m*s*s), wt=e[i].w/(1+z*z);
      sum+=wt; if (z>9) continue; wt/=m;
      for (int j=0;j<3;j++) { g[j]-=wt*J[j]*r; for (int k=0;k<3;k++) A[j*3+k]+=wt*J[j]*J[k]; }
    }
    if (it==6) break;
    double k=(A[0]+A[4]+A[8])*1e-3+1e-9, I[9], w[3], x[3], y[3], z[3]; A[0]+=k; A[4]+=k; A[8]+=k*.01; if (!inv3(A,I)) break;
    for (int j=0;j<3;j++) w[j]=I[j*3]*g[0]+I[j*3+1]*g[1]+I[j*3+2]*g[2];
    k=sqrt(dot3(w,w)); if (k>.2) for (int j=0;j<3;j++) w[j]*=.2/k;
    double W[9]={1,-w[2],w[1],w[2],1,-w[0],-w[1],w[0],1}, Q[9]; mul3(R,W,Q);
    for (int j=0;j<3;j++) { x[j]=Q[j*3]; y[j]=Q[j*3+1]; }
    straight(x,y,z); columns(x,y,z,R);
  }
  return sum;
}
/* The camera's angle in a match. */
static void angle_of(const double *H, double *R) {
  double x[3]={H[0]/FOCAL,H[3]/FOCAL,H[6]}, y[3]={H[1]/FOCAL,H[4]/FOCAL,H[7]}, z[3]; straight(x,y,z); columns(x,y,z,R);
}
/* The turn between two camera angles, not minding quarter turns of roll. */
static double turn_between(const double *A, const double *B) {
  double M[9]; for (int i=0;i<3;i++) for (int j=0;j<3;j++) M[i*3+j]=A[i]*B[j]+A[3+i]*B[3+j]+A[6+i]*B[6+j];   /* A' B */
  double c=M[0]+M[4], d=M[3]-M[1], q=fabs(c)>fabs(d)?fabs(c):fabs(d), k=(q+M[8]-1)*.5; return acos(k>1?1:k<-1?-1:k);
}
/* The likeliest few camera angles, best first. */
static int find_views(AimEye *e) {
  enum { G=12 }; struct { double p, q, roll, s; } g[G]; int n=find_edges(e,e->edge), ng=0, nv=0; if (n<12) return 0;
  for (int j=-7;j<=7;j++) for (int i=-7;i<=7;i++) {
    if (i*i+j*j>50) continue;
    double p=i*.2, q=j*.2, roll, s=line_up(e->edge,n,p,q,&roll)*(1-.075*(p*p+q*q)); if (ng==G&&s<=g[G-1].s) continue;
    int m=ng<G?ng++:G-1; while (m>0&&g[m-1].s<s) { g[m]=g[m-1]; m--; } g[m].p=p; g[m].q=q; g[m].roll=roll; g[m].s=s;
  }
  double R[NLINE][9], S[NLINE];
  for (int i=0;i<ng;i++) {
    double M[9]; facing(g[i].p,g[i].q,g[i].roll,M); double s=square_up(e->edge,n,M); int dup=-1; if (M[8]<.3) continue;
    for (int m=0;m<nv;m++) if (turn_between(R[m],M)<.07) dup=m;
    if (dup>=0) { if (s<=S[dup]) continue; for (int m=dup;m<nv-1;m++) { memcpy(R[m],R[m+1],72); S[m]=S[m+1]; } nv--; }
    if (nv==NLINE&&s<=S[nv-1]) continue;
    int m=nv<NLINE?nv++:NLINE-1; while (m>0&&S[m-1]<s) { memcpy(R[m],R[m-1],72); S[m]=S[m-1]; m--; } memcpy(R[m],M,72); S[m]=s;
  }
  for (int m=0;m<nv;m++) { memcpy(e->view[m].R,R[m],72); e->view[m].support=S[m]; }
  return nv;
}

/* ---------- find the screen with no idea where it is ---------- */
/* Slide a small copy of the screen over the squared-up picture, at several sizes. Each point adds one shifted row at a time,
 * which the compiler turns into fast SIMD. Only part of the screen need be in view. */
typedef struct { const AimTracker *t; const AimEye *e; const Ref *r; int go[NVIEW*4][2], ng; Cand out[LANES][NCAND]; int n[LANES]; } Job;
static double size_at(int i) { return 18*pow(1.11,i); }            /* screen width, in pixels of the squared-up picture */
static double view_step(const AimEye *e) { return 2/(e->cam[NCAM-1].w*FOCAL); }

/* The camera's angle and where the screen's middle is, turned into a match. */
static void pose(const AimEye *e, const double *R, int quad, double size, double cx, double cy, double *H) {
  double st=view_step(e), k=size*.5*st, co=quad==0?1:quad==2?-1:0, si=quad==1?1:quad==3?-1:0, ax=R[6]/R[8]+cx*st, ay=R[7]/R[8]+cy*st;
  for (int i=0;i<3;i++) { double f=i<2?FOCAL:1; H[i*3]=f*k*(co*R[i*3]+si*R[i*3+1]); H[i*3+1]=f*k*(co*R[i*3+1]-si*R[i*3]); H[i*3+2]=f*(R[i*3+2]+ax*R[i*3]+ay*R[i*3+1]); }
  unit(H);
}
/* Keeps the best of each neighbourhood, best first. */
static int keep(Cand *out, int nc, const Cand *c) {
  if (nc==NCAND&&c->score<=out[nc-1].score) return nc;
  int dup=-1;
  for (int i=0;i<nc;i++) if (out[i].quad==c->quad&&fabs(log(out[i].size/c->size))<.17&&hypot(out[i].cx-c->cx,out[i].cy-c->cy)<1.5+.05*c->size) { dup=i; break; }
  if (dup>=0) { if (c->score<=out[dup].score) return nc; memmove(out+dup,out+dup+1,(size_t)(nc-dup-1)*sizeof *out); nc--; }
  int i=nc<NCAND?nc++:NCAND-1; while (i>0&&out[i-1].score<c->score) { out[i]=out[i-1]; i--; }
  out[i]=*c; return nc;
}
static void square_picture(AimEye *e, Square *v) {
  const Img *im=camera(e,NCAM-1); const double *R=v->R, st=view_step(e), ax=R[6]/R[8], ay=R[7]/R[8], hs=im->w*.5;
  for (int y=0;y<VH;y++) for (int x=0;x<VW;x++) {
    double X=ax+(x-VW/2)*st, Y=ay+(y-VH/2)*st, z=R[6]*X+R[7]*Y+R[8]; int i=y*VW+x; v->pic[i]=v->sq[i]=v->in[i]=0; if (z<.1) continue;
    double u=FOCAL*(R[0]*X+R[1]*Y+R[2])/z, w=FOCAL*(R[3]*X+R[4]*Y+R[5])/z, r2=u*u+w*w; if (r2>3) continue;
    double f=bend(e->k1,r2)*hs; float px=(float)(u*f+hs-.5), py=(float)(w*f+im->h*.5-.5); if (!(px>=0&&py>=0&&px<im->w-1.01f&&py<im->h-1.01f)) continue;
    float q=sample(im,px,py); v->pic[i]=q; v->sq[i]=q*q; v->in[i]=1;
  }
  for (int y=0;y<VH;y++) { float run=0, *o=v->sum+(size_t)(y+1)*(VW+1); for (int x=0;x<VW;x++) { run+=v->sq[y*VW+x]; o[x+1]=o[x-VW]+run; } }
}
static void search_lane(void *ctx, size_t lane) {
  Job *j=ctx; const AimTracker *t=j->t; const AimEye *e=j->e; float *num=e->lane[lane], *den=num+e->room, *tpl=den+e->room; Cand *out=j->out[lane]; int nc=0; const double a=(double)t->sh/t->sw;
  for (int si=0;si<NSIZE;si++) {
    double wide=size_at(si), hs=wide*.5; const int l=level_for(t,wide), np=j->r->npts[l], step=np/COARSE_PTS+1; const Pt *pts=j->r->pts[l]; if (np<20) continue;
    for (int g=0;g<j->ng;g++) {
      if ((size_t)(si+g)%LANES!=lane) continue;
      const Square *v=&e->view[j->go[g][0]]; const int quad=j->go[g][1]; const float co=quad==0?1:quad==2?-1:0, sn=quad==1?1:quad==3?-1:0;
      const int px=(int)(REACH*hs*(quad&1?a:1))+1, py=(int)(REACH*hs*(quad&1?1:a))+1, W=2*px+1, Hh=2*py+1; const size_t M=(size_t)W*Hh; if (M>e->room) continue;
      double all=0; memset(num,0,M*4); memset(den,0,M*4); memset(tpl,0,M*4);
      for (int k=(si+g)%step;k<np;k+=step) {
        const Pt *p=&pts[k]; int dx=(int)lrintf((co*p->x-sn*p->y)*(float)hs)+VW/2-px, dy=(int)lrintf((sn*p->x+co*p->y)*(float)hs)+VH/2-py; float q=p->t, q2=q*q; all+=q2;
        int x0=dx<0?-dx:0, x1=VW-dx<W?VW-dx:W, y0=dy<0?-dy:0, y1=VH-dy<Hh?VH-dy:Hh;
        for (int y=y0;y<y1;y++) {
          float *restrict n=num+(size_t)y*W, *restrict d=den+(size_t)y*W, *restrict c=tpl+(size_t)y*W; size_t o=(size_t)(y+dy)*VW; const float *s=v->pic+o+dx, *s2=v->sq+o+dx, *in=v->in+o+dx;
          for (int x=x0;x<x1;x++) { n[x]+=q*s[x]; d[x]+=s2[x]; c[x]+=q2*in[x]; }
        }
      }
      /* A good place has most of the screen in view, and leaves little of the picture's pattern unexplained. Without the second
       * part, a tiny screen that happens to agree with one corner of the picture beats the real one when you stand close. */
      const float least=(float)(0.22*all), full=(float)(0.40/all), part=COVER/(v->sum[(VH+1)*(VW+1)-1]+1e-3f); const int hw=(int)((quad&1?a:1)*hs+2), hh=(int)((quad&1?1:a)*hs+2);
      for (int y=0;y<Hh;y++) {
        int y0=y-py+VH/2-hh, y1=y-py+VH/2+hh+1; const float *top=v->sum+(size_t)(y0<0?0:y0>VH?VH:y0)*(VW+1), *bot=v->sum+(size_t)(y1<0?0:y1>VH?VH:y1)*(VW+1); float *n=num+(size_t)y*W, *d=den+(size_t)y*W, *c=tpl+(size_t)y*W;
        for (int x=0;x<W;x++) {
          int x0=x-px+VW/2-hw, x1=x-px+VW/2+hw+1; x0=x0<0?0:x0>VW?VW:x0; x1=x1<0?0:x1>VW?VW:x1;
          n[x]=c[x]>=least&&n[x]>0?n[x]/sqrtf(d[x]*c[x]+1e-6f)*(0.60f+full*c[x])*(1-COVER+part*(bot[x1]-bot[x0]-top[x1]+top[x0])):0;
        }
      }
      for (int k=0;k<3;k++) {                                      /* the best few places at this size */
        size_t at=0; float top=0; for (size_t i=0;i<M;i++) if (num[i]>top) { top=num[i]; at=i; }
        if (!(top>.2f)||(nc==NCAND&&top<=out[nc-1].score)) break;
        int cx=(int)(at%W), cy=(int)(at/W), gap=(int)(2+.06*wide); Cand c={.score=top,.size=wide,.cx=cx-px,.cy=cy-py,.quad=quad};
        pose(e,v->R,quad,wide,c.cx,c.cy,c.H); nc=keep(out,nc,&c);
        for (int y=cy-gap<0?0:cy-gap;y<=cy+gap&&y<Hh;y++) for (int x=cx-gap<0?0:cx-gap;x<=cx+gap&&x<W;x++) num[(size_t)y*W+x]=0;
      }
    }
  }
  j->n[lane]=nc;
}
/* Looks at `ng` of the views, each some way up. */
static int search(AimTracker *t, AimEye *e, Ref *r, const int (*go)[2], int ng, Cand *out) {
  Job j={.t=t,.e=e,.r=r,.ng=ng}; memcpy(j.go,go,(size_t)ng*sizeof *go); for (int i=0;i<NSIZE;i++) need(t,r,level_for(t,size_at(i)));
#ifdef __APPLE__
  dispatch_apply_f(LANES,DISPATCH_APPLY_AUTO,&j,search_lane);
#else
  for (size_t i=0;i<LANES;i++) search_lane(&j,i);
#endif
  int nc=0; for (int i=0;i<LANES;i++) for (int k=0;k<j.n[i];k++) nc=keep(out,nc,&j.out[i][k]);
  return nc;
}
/* Two starts that settled on the same answer: the screen's middle and right edge land together. */
static int same_place(const double *A, const double *B) {
  for (int i=0;i<2;i++) { double u,v,p,q; app(A,i,0,&u,&v); app(B,i,0,&p,&q); if (!(hypot(u-p,v-q)<0.03)) return 0; }
  return 1;
}
/* Plain screens look much the same upside down, and even on their side if part is out of view. */
static double handicap(const AimTracker *t, const double *H) { return turn_diff(roll_of(H),t->home)>M_PI/4?TURNED:0; }
/* Which views to search, and which ways up, in two lots. First the likely ones: the views from the lines, turned the way nearest
 * the last known roll, and the last known view. Then the best two turned the other ways, and two spares, for pictures without
 * straight lines. Returns how many, and how many of them are likely. */
static int pick_views(AimTracker *t, AimEye *e, int (*go)[2], int *likely) {
  if (e->lines<0) { e->lines=find_views(e); for (int i=0;i<e->lines;i++) square_picture(e,&e->view[i]); }
  int n=0; const int lines=e->lines; int nv=lines;
  for (int k=0;k<4;k++) {
    for (int v=0;v<lines&&(!k||v<2);v++) {
      double R=atan2(e->view[v].R[3],e->view[v].R[0]); int near=(int)lrint((t->home-R)/(M_PI/2)); go[n][0]=v; go[n++][1]=((near+k)%4+4)%4;
    }
    if (k) continue;
    if (t->known) { memcpy(e->view[nv].R,t->last,72); go[n][0]=nv++; go[n++][1]=0; }
    *likely=n;
  }
  for (int k=0;k<2;k++) {
    static const double p[15][2]={{0,0},{-.3,0},{.3,0},{0,.25},{0,-.25},{-.6,0},{.6,0},{-.3,.25},{.3,-.25},{-.3,-.25},{.3,.25},{-.6,.25},{.6,-.25},{-.6,-.25},{.6,.25}};
    const double *q=p[t->spare++%15], co=cos(t->home), si=sin(t->home); double T[9]; facing(co*q[0]-si*q[1],si*q[0]+co*q[1],t->home,T); memcpy(e->view[nv].R,T,72); go[n][0]=nv++; go[n++][1]=0;
  }
  for (int i=lines;i<nv;i++) square_picture(e,&e->view[i]);
  return n;
}
/* The same match with the camera a little closer (k), turned about its axis (z) or round to the side (x, y) of where it aims. */
static int moved(const double *H, double k, double x, double y, double z, double *P) {
  double Hi[9], u, v; if (!inv3(H,Hi)) return 0;
  app(Hi,0,0,&u,&v); u=u<-1?-1:u>1?1:u; v=v<-1?-1:v>1?1:v;
  double a[3]={H[0]/FOCAL,H[3]/FOCAL,H[6]}, b[3]={H[1]/FOCAL,H[4]/FOCAL,H[7]}, n[3]; cross3(a,b,n); double s=1/sqrt(dot3(a,a));
  for (int i=0;i<3;i++) {
    double f=i<2?FOCAL:1, p=k*(a[i]+z*b[i]-y*n[i]*s), q=k*(b[i]-z*a[i]+x*n[i]*s), c=H[i*3+2]/f+a[i]*u+b[i]*v-p*u-q*v;
    P[i*3]=p*f; P[i*3+1]=q*f; P[i*3+2]=c*f;
  }
  if (!(P[8]>.05)) return 0;
  unit(P); return 1;
}
/* A closer look at one start, on a small camera picture: every shift of a few pixels, a few sizes, and small turns. */
static void nudge(AimTracker *t, AimEye *e, Ref *r, double *H, int cl) {
  enum { N=8, PTS=260 }; const Img *im=camera(e,cl); const int w=im->w, h=im->h, l=level_for(t,hypot(H[0],H[3])*w); const double s=w*0.5; double best=0; need(t,r,l);
  const Pt *pts=r->pts[l]; const int np=r->npts[l], step=np/PTS+1; int turn=0;
  static const char way[]="szxys"; static const double by[5]={.035,.04,.05,.05,.018};
  for (int pass=0;pass<5;pass++) {
    double from[9]; memcpy(from,H,72);
    for (int z=-2;z<=2;z++) {
      if (!z&&pass) continue;
      double d=z*by[pass], P[9]; if (!moved(from,way[pass]=='s'?1+d:1,way[pass]=='x'?d:0,way[pass]=='y'?d:0,way[pass]=='z'?d:0,P)) continue;
      float num[N*N]={0}, den[N*N]={0}, tt=1e-6f, all=1e-6f;
      for (int i=turn++%step;i<np;i+=step) {
        const Pt *p=&pts[i]; float v=p->t; all+=v*v; double q=P[6]*p->x+P[7]*p->y+P[8]; if (q<1e-3) continue;
        double a=(P[0]*p->x+P[1]*p->y+P[2])/q, b=(P[3]*p->x+P[4]*p->y+P[5])/q, r2=a*a+b*b; if (r2>3) continue;
        double f=bend(e->k1,r2)*s; int x=(int)lrint(a*f+s-.5)-N/2, y=(int)lrint(b*f+h*.5-.5)-N/2; if (x<0||y<0||x+N>w||y+N>h) continue;
        tt+=v*v;
        for (int j=0;j<N;j++) { const float *c=im->p+(size_t)(y+j)*w+x; float *n=num+j*N, *g=den+j*N; for (int m=0;m<N;m++) { n[m]+=v*c[m]; g[m]+=c[m]*c[m]; } }
      }
      if (tt<0.12f*all) continue;
      int at=-1; for (int i=0;i<N*N;i++) { double sc=num[i]/sqrt(den[i]*tt+1e-6)*(0.60+0.40*tt/all); if (sc>best) { best=sc; at=i; } }
      if (at<0) continue;
      double u=(at%N-N/2)/s, v=(at/N-N/2)/s; for (int i=0;i<3;i++) { P[i]+=u*P[6+i]; P[3+i]+=v*P[6+i]; }
      unit(P); memcpy(H,P,72);
    }
  }
}

/* ---------- from a start to a match ---------- */
/* Down to the half size picture, which is the one that judges: at full size a moving hand's blur, noise and the camera's
 * own sharpening spoil a true match. */
static double settle(AimTracker *t, AimEye *e, Ref *r, const double *H0, double *H, int from, int *used, double *loose) {
  memcpy(H,H0,72);
  if (from>=3) fit(t,e,r,H,3,8,FIT_SHIFT,500,0,0);
  if (from>=2) { fit(t,e,r,H,2,8,FIT_SHIFT,800,0,0); if (fit(t,e,r,H,2,8,FIT_FULL,0,0,0)<0.2) return 0; }
  double s=fit(t,e,r,H,1,6,FIT_FULL,0,used,loose); return sane(t,H)?s:0;
}
/* Settles one start, and keeps it if it's the best yet. */
static void consider(AimTracker *t, AimEye *e, int ref, const double *H0, int from, Match *best) {
  Match m={.ref=ref}; m.score=settle(t,e,&t->ref[ref],H0,m.H,from,&m.used,&m.loose)-handicap(t,m.H);
  if (m.score>best->score+(best->score>0&&same_place(best->H,m.H)?.02:0)) *best=m;
}
/* Searches some of the views. Each start gets a closer look, and the promising ones are settled as soon as they turn up, so the
 * usual picture is done after one or two. */
static void look_for(AimTracker *t, AimEye *e, int ref, const int (*go)[2], int ng, Match *best) {
  Ref *r=&t->ref[ref]; Cand c[NCAND]; int n=search(t,e,r,go,ng,c);
  for (int i=0;i<n&&best->score<GOOD;i++) {
    nudge(t,e,r,c[i].H,3); nudge(t,e,r,c[i].H,2); fit(t,e,r,c[i].H,2,5,FIT_SHIFT,400,0,0); c[i].score=fit(t,e,r,c[i].H,2,5,FIT_FULL,700,0,0)-handicap(t,c[i].H);
    for (int k=0;k<i;k++) if (same_place(c[k].H,c[i].H)) { c[i].score=0; break; }
    if (c[i].score>.6) { consider(t,e,ref,c[i].H,1,best); c[i].score=0; }
  }
  for (int k=0;k<5&&best->score<GOOD;k++) {
    int m=-1; for (int i=0;i<n;i++) if (c[i].score>.2&&(m<0||c[i].score>c[m].score)) m=i;
    if (m<0) break;
    consider(t,e,ref,c[m].H,1,best); c[m].score=0;
  }
}
/* The last bit of accuracy, from the full size picture if it's sharp enough. */
static void polish(AimTracker *t, AimEye *e, Match *m) {
  double F[9]; int u; memcpy(F,m->H,72); double s=fit(t,e,&t->ref[m->ref],F,0,5,FIT_FULL,0,&u,0); if (s>0.4&&sane(t,F)&&same_place(F,m->H)) { memcpy(m->H,F,72); m->used=u; }
}

/* ---------- public ---------- */
AimEye *eye_create(int w, int h, double k1) {
  AimEye *e=calloc(1,sizeof *e); if (!e) return 0;
  e->w=w; e->h=h; e->k1=k1; e->lines=-1; int ok=(e->luma=calloc(w,h))!=0; ok=work_make(&e->k,w,h)&&ok; ok=(e->edge=calloc(NEDGE,sizeof(Edge)))&&ok; ok=(e->finder=finder_create(w,h))&&ok;
  for (int l=0;l<NCAM;l++) { const int a=w>>l, b=h>>l; e->grey[l]=(Img){a,b,calloc((size_t)a*b,4)}; e->cam[l]=(Img){a,b,calloc((size_t)a*b,4)}; ok=ok&&e->grey[l].p&&e->cam[l].p; }
  for (int i=0;i<NVIEW;i++) { Square *v=&e->view[i]; v->pic=calloc(VW*VH*3+(VW+1)*(VH+1),4); if (!v->pic) { ok=0; continue; } v->sq=v->pic+VW*VH; v->in=v->sq+VW*VH; v->sum=v->in+VW*VH; }
  const double big=2*REACH*size_at(NSIZE-1)*.5+3; e->room=(size_t)(big*big*16/9); for (int i=0;i<LANES;i++) ok=(e->lane[i]=calloc(e->room*3,4))&&ok;
  if (!ok) { eye_destroy(e); return 0; }
  return e;
}
void eye_destroy(AimEye *e) {
  if (!e) return;
  for (int l=0;l<NCAM;l++) { free(e->grey[l].p); free(e->cam[l].p); }
  for (int i=0;i<NVIEW;i++) free(e->view[i].pic);
  for (int i=0;i<LANES;i++) free(e->lane[i]);
  finder_destroy(e->finder); work_free(&e->k); free(e->edge); free(e->luma); free(e);
}
void eye_set_lens(AimEye *e, double k1) { e->k1=k1; }
void eye_set_shutter(AimEye *e, double seconds) { e->shutter=seconds; }
void eye_set_marks(AimEye *e, MarkStyle style, const double *aspects, int screens) {
  eye_set_marks_scaled(e,style,aspects,screens,1);
}
void eye_set_marks_scaled(AimEye *e, MarkStyle style, const double *aspects, int screens, double scale) {
  e->style=style; e->screens=style==MARKS_NONE?0:screens<MARK_SCREENS?screens:MARK_SCREENS;
  for (int i=0;i<e->screens;i++) plan_make_scaled(style,i,aspects[i],scale,&e->plan[i]);
}
void eye_see(AimEye *e, const uint8_t *luma, int stride, int upside_down, double time) {
  const int w=e->w, h=e->h;
  for (int y=0;y<h;y++) {
    const uint8_t *a=luma+(size_t)(upside_down?h-1-y:y)*stride; uint8_t *o=e->luma+(size_t)y*w;
    if (upside_down) for (int x=0;x<w;x++) o[x]=a[w-1-x]; else memcpy(o,a,(size_t)w);
  }
  e->time=time; e->made=e->ready=e->looked=0; e->lines=-1; memset(e->found,0,sizeof e->found); memset(e->held,0,sizeof e->held);
  if (e->screens) finder_see(e->finder,e->luma,e->k1,e->shutter,time);
}
/* Looks for every screen's marks, once in each picture. */
static void find_marks(AimEye *e) { if (e->screens&&!e->looked) { e->looked=1; finder_find(e->finder,e->style,e->plan,e->screens,e->found); } }
int eye_marks(const AimEye *e, int n) { return n>=0&&n<e->screens?e->found[n].seen:0; }

AimTracker *aim_create(int sw, int sh) {
  AimTracker *t=calloc(1,sizeof *t); if (!t) return 0;
  t->sw=sw; t->sh=sh; t->of=-1; const int mg=(int)(MARGIN*sw+.5), W=sw+2*mg, H=sh+2*mg; int ok=work_make(&t->k,W,H);
  for (int i=0;i<256;i++) t->tone[i]=(float)(6+249*0.976*sqrt((1-exp(-4*(pow(i/255.0,2.2)+.01)))/(1-exp(-4))));   /* black still glows a little */
  for (int l=0;l<NREF;l++) { const double f=pow(2,-0.5*l); t->scr[l]=sw*f; const int w=l?(int)ceil(W*f):W, h=l?(int)ceil(H*f):H; t->lv[l]=(Img){w,h,calloc((size_t)w*h,4)}; ok=ok&&t->lv[l].p; }
  for (int k=0;k<NHIST;k++) { ok=(t->ref[k].raw=calloc(sw,sh))&&ok; for (int l=0;l<NREF;l++) ok=(t->ref[k].pts[l]=calloc(MAXPTS,sizeof(Pt)))&&ok; }
  if (!ok) { aim_destroy(t); return 0; }
  return t;
}
void aim_destroy(AimTracker *t) {
  if (!t) return;
  for (int k=0;k<NHIST;k++) { free(t->ref[k].raw); for (int l=0;l<NREF;l++) free(t->ref[k].pts[l]); }
  for (int l=0;l<NREF;l++) free(t->lv[l].p);
  work_free(&t->k); free(t);
}
void aim_set_bore(AimTracker *t, double dx, double dy) { t->bore[0]=dx; t->bore[1]=dy; }
int aim_locate(const AimTracker *t, const AimEye *e, double x, double y, double *dx, double *dy) {
  if (!t->have) return 0;
  double sx=2*x-1, sy=(2*y-1)*t->sh/t->sw, u, v; if (!(t->H[6]*sx+t->H[7]*sy+t->H[8]>1e-6)) return 0;
  app(t->H,sx,sy,&u,&v); double g=bend(e->k1,u*u+v*v)*.5; *dx=u*g; *dy=v*g*e->w/e->h; return 1;
}
void aim_reset(AimTracker *t) { t->have=t->sure=t->agree=t->lostrun=t->known=t->spare=t->weak=0; t->home=0; t->track=(Track){0}; t->plain=0; t->beat=0; }

/* Recent screen pictures, the likeliest first: the projector shows a picture a little late, so
 * while things move on screen the camera matches one from a few frames ago. */
static int recent(const AimTracker *t, double time, int *ord) {
  int n=0;
  for (int k=0;k<NHIST;k++) { int i=(t->cur-k+NHIST)%NHIST; if (t->ref[i].valid&&(k==0||time-t->ref[i].time<0.35)) ord[n++]=i; }
  for (int i=1;i<n;i++) { int o=ord[i], j=i-1; double d=fabs(time-t->ref[o].time-t->lag); while (j>=0&&fabs(time-t->ref[ord[j]].time-t->lag)>d+1e-9) { ord[j+1]=ord[j]; j--; } ord[j+1]=o; }
  return n;
}
/* Where the screen should be by now, if the gun kept moving as it was. */
static void expect(const AimTracker *t, double time, double *P) {
  double dt=t->tlast>t->tprev?(time-t->tlast)/(t->tlast-t->tprev):0, V[9]; if (dt<0||dt>3) dt=0;
  for (int i=0;i<9;i++) { double o=i%4==0; V[i]=o+dt*(t->V[i]-o); }
  mul3(V,t->H,P); unit(P);
}
/* Follows on from the last picture, by what the screen shows. */
static void go_on(AimTracker *t, AimEye *e, const int *ord, int n, const double *P, Match *m) {
  const int few=n<3?n:3;
  for (int a=0;a<(m->score<OK?n:few);a++) {
    const int first=m->score<OK; Ref *r=&t->ref[ord[a]]; Match q={.ref=ord[a]}; q.score=settle(t,e,r,first?P:m->H,q.H,first?2:1,&q.used,&q.loose);
    if (first&&q.score<OK) q.score=settle(t,e,r,t->H,q.H,3,&q.used,&q.loose);
    if (q.score>m->score) *m=q;
  }
}
/* Looks everywhere for what the screen shows. What it was following has to keep winning. */
static void look_around(AimTracker *t, AimEye *e, const int *ord, int n, Match *m) {
  int go[NVIEW*4][2], likely; if (m->score>0) m->score-=handicap(t,m->H);
  if (m->score<GOOD) {
    const int ng=pick_views(t,e,go,&likely);
    for (int a=0;a<n&&a<2&&m->score<GOOD;a++) { look_for(t,e,ord[a],go,likely,m); if (m->score<GOOD) look_for(t,e,ord[a],go+likely,ng-likely,m); }
  }
  if (m->score>0&&handicap(t,m->H)>0) {                            /* would it fit as well the other way up? */
    double T[9]; for (int i=0;i<9;i++) T[i]=i%3==2?m->H[i]:-m->H[i];
    consider(t,e,m->ref,T,2,m);
  }
}
/* How well the picture matches in a place the marks gave. It has to stay there. */
static Match compare(AimTracker *t, AimEye *e, const int *ord, int n, const double *H) {
  Match m={.loose=9,.ref=ord[0]}; for (int a=0;a<n&&a<3;a++) consider(t,e,ord[a],H,1,&m);
  if (m.score>0&&!same_place(m.H,H)) m.score=0;
  return m;
}
/* Whether marks that have just been found are to be believed. A barred window or a row of lamps can look like three or four of them,
 * but then what's between them is nothing like the picture. In made-up rooms the false ones had evidence under 14 and a match of 0,
 * and the true ones with as little had a match of .6 or more. */
static int settled(AimTracker *t, AimEye *e, const int *ord, int n, const double *M, const Sight *s) {
  const double match=compare(t,e,ord,n,M).score; return match>=OK||s->sure>=2*SURELY||(s->sure>=SURELY&&match>=.3);
}
/* Another screen's marks are where this one seems to be, so this one is only showing something like it. */
static int taken(const AimTracker *t, const AimEye *e, int number, const double *H) {
  double Hi[9], as=(double)t->sh/t->sw; if (!inv3(H,Hi)) return 0;
  for (int i=0;i<e->screens;i++) if (i!=number) for (int k=0;k<2;k++) {
    const Sight *s=k?&e->held[i]:&e->found[i]; double G[9], I[9], u, v, x, y; if (!s->seen||s->sure<SURELY) continue;
    view_H(&s->v,G); if (!inv3(G,I)) continue;
    app(G,0,0,&u,&v); app(Hi,u,v,&x,&y); if (fabs(x)<1&&fabs(y)<as) return 1;
    app(H,0,0,&u,&v); app(I,u,v,&x,&y); if (fabs(x)<1&&fabs(y)<e->plan[i].aspect) return 1;
  }
  return 0;
}

AimResult aim_process(AimTracker *t, AimEye *e, int number, AimEffort effort) {
  AimResult R; memset(&R,0,sizeof R); if (!t->ref[t->cur].valid) return R;
  const double time=e->time; const Plan *p=number>=0&&number<e->screens?&e->plan[number]:0; int ord[NHIST]; const int n=recent(t,time,ord);
  Match m={.loose=9,.ref=ord[0]}, f={0}; Sight s={0}; const Track was=t->track; double P[9], M[9]; int marks=0;       /* marks: 1 if they say where it is, 2 if there's no doubt */
  if (t->have) expect(t,time,P);
  /* First the marks, where they should be by now. If they're not enough on their own, the picture may agree with them. */
  const int there=p?finder_follow(e->finder,e->plan,e->screens,number,&t->track,time,&s):0;
  if (there>0) marks=t->track.known?2:1; else if (there<0) t->have=t->sure=0;
  if (marks==2&&!was.known) { view_H(&s.v,M); unit(M); if (!settled(t,e,ord,n,M,&s)) { t->track.known=0; marks=1; } }
  if (marks) { view_H(&s.v,M); unit(M); }
  if (marks<2) { if (t->have) go_on(t,e,ord,n,P,&m); if (marks&&!(m.score>=OK&&t->sure)&&compare(t,e,ord,n,M).score>=OK) marks=2; }
  if (m.score>=OK) f=m; else m=(Match){.loose=9,.ref=ord[0]};
  /* Lost, or not sure yet. Look for marks now and then even if the picture seems to hold, in case it's another screen's. And when it
   * barely holds, it could be the wrong place, so look around soon after that began and then every so often. */
  const int held=f.score>0&&t->sure; t->weak=held&&f.score<WEAK?t->weak+1:0; const int doubt=held&&(t->weak==3||t->weak%40==39);
  if (p&&marks<2&&effort>=AIM_FIND&&(!held||!(++t->beat&15))) {
    find_marks(e); const Sight *k=&e->found[number];
    if (k->seen&&(!marks||k->sure>s.sure)) { s=*k; track_start(&t->track,&s,time); view_H(&s.v,M); unit(M); marks=settled(t,e,ord,n,M,&s)?2:1; t->track.known=marks==2; }
  }
  if (marks<2&&(!held||doubt)&&effort>=AIM_SEARCH) { look_around(t,e,ord,n,&m); if (doubt&&m.score<f.score+.1) m=f; else if (m.score<OK+.05) m.score=0; }
  if (marks<2&&m.score>0&&taken(t,e,number,m.H)) { m.score=0; t->have=t->sure=0; }
  /* With marks actually displayed, don't initialise a track from the
   * faint outline of a blank screen. A previous confirmed pose can
   * still bridge a few blurred frames. Leave picture-only mode intact. */
  if (p && marks<2 && m.score>0 && t->ref[m.ref].dark) {
    if (!t->sure || (t->have && t->agree>=2 && m.score<WEAK &&
                     hypot(m.H[2]-P[2],m.H[5]-P[5])>.04*hypot(P[0],P[3]))) m.score=0;
  }
  /* A small mark can merge with a nearby edge. On a discontinuity,
   * check the last track against the current picture. Use the fit only
   * if the picture independently pins it down near the expected pose.
   * Steady tracking never needs the extra fit or a new global search. */
  if (marks==2 && t->have && t->sure && t->agree>=1 &&
      hypot(M[2]-P[2],M[5]-P[5])>.008*hypot(M[0],M[3])) {
    Match check={.loose=9};
    consider(t,e,ord[0],P,2,&check);
    if (check.score>=WEAK && check.loose<LOOSE && same_place(P,check.H)) {
      polish(t,e,&check);
      memcpy(M,check.H,sizeof M);
    }
  }
  if (marks==2||(marks&&m.score<=0)) {                             /* go by the marks */
    if (marks==2) {
      t->track.known=1; if (s.sure<SURELY) s.sure=SURELY;
      if (!was.known||!(++t->beat&7)) { const Match q=compare(t,e,ord,n,M); t->plain=q.score>0?match_without(t,e,&t->ref[q.ref],M,p):0; m.ref=q.ref; }
    }
    m=(Match){.score=1-.5*exp(-(t->track.trust>0?t->track.trust:0)/SURELY),.ref=m.ref}; memcpy(m.H,M,72); e->held[number]=s; R.marks=s.seen; R.named=marks==2&&t->track.which>=SURELY; R.plain=t->plain;
  } else if (m.score>0) { polish(t,e,&m); marks=0; t->plain=R.plain=p?match_without(t,e,&t->ref[m.ref],m.H,p):m.score; }
  if (m.score<=0) { t->agree=t->sure=0; if (++t->lostrun>4) t->have=0; return R; }
  double u, v, x, y; app(m.H,0,0,&u,&v); if (t->have) app(P,0,0,&x,&y);
  R.state=marks<2&&f.score>0?same_place(f.H,m.H)?AIM_TRACKING:AIM_ACQUIRED:t->have&&hypot(u-x,v-y)<.12?AIM_TRACKING:AIM_ACQUIRED;
  /* trust the picture only once a second one agrees with it, and only while it pins the aim down */
  t->agree=R.state==AIM_TRACKING?t->agree+1:0; if (marks==2||(!marks&&t->agree>=(m.score>.75?1:4)&&m.loose<LOOSE)) t->sure=1;
  R.trusted=marks==2||(!marks&&R.state==AIM_TRACKING&&t->sure&&m.loose<LOOSE*2); R.score=m.score; R.points=m.used;
  t->lostrun=0; R.screen_time=t->ref[m.ref].time;
  if (n>1&&m.used) { double g=time-R.screen_time; if (g>=0&&g<0.2) t->lag+=0.15*(g-t->lag); }
  double Hi[9];
  if (R.state==AIM_TRACKING&&inv3(t->H,Hi)) { mul3(m.H,Hi,t->V); unit(t->V); t->tprev=t->tlast; }
  else { for (int i=0;i<9;i++) t->V[i]=i%4==0; t->tprev=time; }
  t->tlast=time; memcpy(t->H,m.H,72); t->have=1; if (t->sure) { t->home=roll_of(m.H); t->known=1; angle_of(m.H,t->last); }
  if (p&&!marks&&t->sure) {                                        /* the marks should be here, next time */
    View w; if (view_from_H(m.H,&w)) t->track=(Track){.v=w,.was=was.v,.t=time,.tw=was.t,.seen=time,.which=R.state==AIM_TRACKING?was.which:0,.run=was.run?2:1,.known=1};
  }
  if (!inv3(m.H,Hi)) return R;
  double bx=t->bore[0]*2, by=t->bore[1]*2*e->h/e->w, k=unbend(e->k1,bx*bx+by*by), as=(double)t->sh/t->sw;
  app(Hi,bx*k,by*k,&x,&y); R.x=(x+1)*.5; R.y=(y/as+1)*.5;
  for (int i=0;i<4;i++) { app(m.H,i==1||i==2?1:-1,i>1?as:-as,&u,&v); double g=bend(e->k1,u*u+v*v)*e->w*.5; R.corners[2*i]=u*g+e->w*.5; R.corners[2*i+1]=v*g+e->h*.5; }
  return R;
}
