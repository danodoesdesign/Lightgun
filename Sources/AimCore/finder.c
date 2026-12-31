/* Finds the marks drawn on a screen in a gun camera's picture. finder.h says how. */
#include "finder.h"
#include "geometry.h"
#include <stdlib.h>

#define SPOTS 48         /* spots kept */
#define SEEDS 24         /* the clearest of them, any two of which could start a view */
#define VOTES 24         /* views worth a closer look */
#define GUESSES 6        /* and those worth proving */

/* ---------- where the screen is ---------- */
typedef struct { double x, y, u, v, uu, uv, vv; } Tie;                 /* a place on the screen, where it's seen in the straightened picture, and how sure that is */
typedef struct { double L[8][8], d[8]; } Factors;                      /* of a symmetric 8 x 8. They stay, to say how sure the answer is */

static inline void see(const View *v, double x, double y, double *P) {  /* a place on the screen, from where the camera is */
  double w=1+v->k[0]*x+v->k[1]*y, X=x-w*v->C[0], Y=y-w*v->C[1], Z=-w*v->C[2]; const double *R=v->R;
  P[0]=R[0]*X+R[1]*Y+R[2]*Z; P[1]=R[3]*X+R[4]*Y+R[5]*Z; P[2]=R[6]*X+R[7]*Y+R[8]*Z;
}
static int factor(const double *a, Factors *f) {                       /* a holds the upper part */
  for (int j=0;j<8;j++) {
    double s=a[j*9], t[8]; for (int k=0;k<j;k++) { t[k]=f->L[j][k]*f->d[k]; s-=f->L[j][k]*t[k]; }
    if (!(s>1e-12)) return 0;
    f->d[j]=s; for (int i=j+1;i<8;i++) { double q=a[j*8+i]; for (int k=0;k<j;k++) q-=f->L[i][k]*t[k]; f->L[i][j]=q/s; }
  }
  return 1;
}
static void forward(const Factors *f, double *b) { for (int i=1;i<8;i++) for (int k=0;k<i;k++) b[i]-=f->L[i][k]*b[k]; }
static int solve(const double *a, double *b, Factors *f) {
  if (!factor(a,f)) return 0;
  forward(f,b); for (int i=0;i<8;i++) b[i]/=f->d[i];
  for (int i=6;i>=0;i--) for (int k=i+1;k<8;k++) b[i]-=f->L[k][i]*b[k];
  return 1;
}
static void turn(double *R, const double *w) {                         /* a small turn w, on top of R */
  double a=sqrt(dot3(w,w)), s=a>1e-9?sin(a)/a:1, c=a>1e-9?(1-cos(a))/(a*a):.5, x=w[0], y=w[1], z=w[2];
  double M[9]={1-c*(y*y+z*z),c*x*y-s*z,c*x*z+s*y,c*x*y+s*z,1-c*(x*x+z*z),c*y*z-s*x,c*x*z-s*y,c*y*z+s*x,1-c*(x*x+y*y)}; mul3(M,R,R);
}
/* How the point P that (x, y) is seen at moves with each of the eight numbers: turn, place, keystone. */
static inline void moves(const View *v, double x, double y, const double *P, double J[3][8]) {
  const double *R=v->R, *C=v->C; double w=1+v->k[0]*x+v->k[1]*y;
  J[0][0]=0; J[1][0]=-P[2]; J[2][0]=P[1]; J[0][1]=P[2]; J[1][1]=0; J[2][1]=-P[0]; J[0][2]=-P[1]; J[1][2]=P[0]; J[2][2]=0;
  for (int i=0;i<3;i++) { double rc=dot3(R+i*3,C); for (int j=0;j<3;j++) J[i][3+j]=-w*R[i*3+j]; J[i][6]=-x*rc; J[i][7]=-y*rc; }
}
/* People stand more or less in front of the screen, and the picture on the wall is nearly a rectangle. All but the keystone as a share of the distance. */
#define SIDE 0.30
#define TILT 0.20
#define KEY 0.015
#define STAY 0.01        /* how far someone moves between two pictures */
static double odd(const View *v) {                                     /* how far from that it is, in square surprises */
  double D2=dot3(v->C,v->C); return v->C[0]*v->C[0]/(D2*SIDE*SIDE)+v->C[1]*v->C[1]/(D2*TILT*TILT)+(v->k[0]*v->k[0]+v->k[1]*v->k[1])/(KEY*KEY);
}
static void lean(const View *v, const View *last, double *A, double *b) {
  double D2=dot3(v->C,v->C), s=1/(D2*SIDE*SIDE), t=1/(D2*TILT*TILT), k=1/(KEY*KEY);
  A[3*9]+=s; b[3]-=s*v->C[0]; A[4*9]+=t; b[4]-=t*v->C[1]; for (int i=0;i<2;i++) { A[(6+i)*9]+=k; b[6+i]-=k*v->k[i]; }
  if (!last) return;
  double c=1/(STAY*STAY*D2), q=1/(.002*.002);
  for (int i=0;i<3;i++) { A[(3+i)*9]+=c; b[3+i]+=c*(last->C[i]-v->C[i]); }
  for (int i=0;i<2;i++) { A[(6+i)*9]+=q; b[6+i]+=q*(last->k[i]-v->k[i]); }
}
/* How badly a view meets the ties, in square surprises. */
static double strain(const View *v, const View *last, const Tie *t, int n) {
  double e=odd(v); for (int i=0;i<n;i++) { double P[3]; see(v,t[i].x,t[i].y,P); if (!(P[2]>.05)) return 1e12; double a=FOCAL*P[0]/P[2]-t[i].u, b=FOCAL*P[1]/P[2]-t[i].v; e+=t[i].uu*a*a+2*t[i].uv*a*b+t[i].vv*b*b; }
  if (last) { double D2=dot3(v->C,v->C); for (int i=0;i<3;i++) e+=(last->C[i]-v->C[i])*(last->C[i]-v->C[i])/(STAY*STAY*D2); for (int i=0;i<2;i++) e+=(last->k[i]-v->k[i])*(last->k[i]-v->k[i])/(.002*.002); }
  return e;
}
/* Moves a view so that every tie is met as well as it can be. last: a view it shouldn't stray far from. */
static int settle(View *v, const View *last, const Tie *t, int n, int iters, Factors *f) {
  double now=strain(v,last,t,n);
  for (int it=0;it<iters;it++) {
    double A[64]={0}, b[8]={0};
    for (int i=0;i<n;i++) {
      double P[3], J[3][8], a[8], c[8]; see(v,t[i].x,t[i].y,P); if (!(P[2]>.05)) return 0;
      moves(v,t[i].x,t[i].y,P,J); double q=FOCAL/P[2], u=P[0]/P[2], w=P[1]/P[2], eu=t[i].u-q*P[0], ev=t[i].v-q*P[1], gu=t[i].uu*eu+t[i].uv*ev, gv=t[i].uv*eu+t[i].vv*ev;
      for (int k=0;k<8;k++) { a[k]=q*(J[0][k]-u*J[2][k]); c[k]=q*(J[1][k]-w*J[2][k]); }
      for (int k=0;k<8;k++) { b[k]+=a[k]*gu+c[k]*gv; double p=t[i].uu*a[k]+t[i].uv*c[k], r=t[i].uv*a[k]+t[i].vv*c[k]; for (int l=k;l<8;l++) A[k*8+l]+=p*a[l]+r*c[l]; }
    }
    lean(v,last,A,b); for (int k=0;k<8;k++) A[k*9]+=1e-9*A[k*9]+1e-6;
    if (!solve(A,b,f)) return 0;
    /* with only a few ties a whole step can land somewhere worse, back and forth. Then half of it, or a quarter */
    View w; double e=0; int ok=0;
    for (int half=0;half<3&&!ok;half++) {
      w=*v; turn(w.R,b); for (int i=0;i<3;i++) w.C[i]+=b[3+i];
      w.k[0]+=b[6]; w.k[1]+=b[7]; e=strain(&w,last,t,n); ok=e<=now; for (int i=0;i<8;i++) b[i]*=.5;
    }
    if (!ok) break;
    *v=w; if (!(v->C[2]<-.3&&v->C[2]>-20&&fabs(v->k[0])<.1&&fabs(v->k[1])<.1)) return 0;
    if (now-e<.01) break;
    now=e;
  }
  return 1;
}
static double misfit(const View *v, const Tie *t, int n) {             /* no tie counts for more than one that's sure to half a pixel */
  double e=odd(v); for (int i=0;i<n;i++) { double P[3]; see(v,t[i].x,t[i].y,P); double a=FOCAL*P[0]/P[2]-t[i].u, b=FOCAL*P[1]/P[2]-t[i].v, q=t[i].uu*a*a+2*t[i].uv*a*b+t[i].vv*b*b, r=(a*a+b*b)*4e5; e+=q*r/(q+r+1e-9); }
  return e;
}
/* Something flat and far looks much the same from two sides, and the keystone can hide being on the wrong one. So try the other, and keep the better. */
static void other_side(View *v, const Tie *t, int n) {
  double x=0, y=0, P[3]; for (int i=0;i<n;i++) { x+=t[i].x/n; y+=t[i].y/n; }
  see(v,x,y,P); double m=sqrt(dot3(P,P)), l[3]={P[0]/m,P[1]/m,P[2]/m}; View w=*v; w.k[0]=w.k[1]=0; Factors f;
  for (int j=0;j<3;j++) { double d=l[0]*v->R[j]+l[1]*v->R[3+j]+l[2]*v->R[6+j], g=j<2?-1:1; for (int i=0;i<3;i++) w.R[i*3+j]=g*(2*l[i]*d-v->R[i*3+j]); }
  for (int j=0;j<3;j++) w.C[j]=(j==0?x:j==1?y:0)-(w.R[j]*P[0]+w.R[3+j]*P[1]+w.R[6+j]*P[2]);
  if (w.C[2]<-.3&&settle(&w,0,t,n,5,&f)&&misfit(&w,t,n)<misfit(v,t,n)) *v=w;
}
/* The view that has two places exactly where they're seen, for someone standing this far to one side: x as a share of the distance. */
static int pair_view(View *v, const Tie *a, const Tie *b, double side) {
  double p[3]={a->u,a->v,FOCAL}, q[3]={b->u,b->v,FOCAL}, l=1/sqrt(1+side*side), n0=side*l, n2=-l, ip=1/sqrt(dot3(p,p)), iq=1/sqrt(dot3(q,q)); for (int i=0;i<3;i++) { p[i]*=ip; q[i]*=iq; }
  double c=dot3(p,q), nA=n0*a->x, nB=n0*b->x, AA=a->x*a->x+a->y*a->y, BB=b->x*b->x+b->y*b->y, AB=a->x*b->x+a->y*b->y, sn=sqrt(1-c*c), D=sqrt(AA+BB-2*AB)/(sn>1e-6?sn:1e-6); if (!(D<40)) return 0;
  for (int i=0;i<5;i++) {                                              /* how far away the two look just this far apart */
    double s=AB-D*(nA+nB)+D*D, d=AA-2*D*nA+D*D, e=BB-2*D*nB+D*D, r=1/sqrt(d*e), g=s*r-c, dg=(2*D-nA-nB)*r-s*r*((D-nA)/d+(D-nB)/e); D-=g/dg; if (!(D>.5&&D<12)) return 0;
  }
  if (D<1.05||D>8) return 0;
  double C[3]={D*n0,0,D*n2}, x[3]={a->x-C[0],a->y,-C[2]}, y[3]={b->x-C[0],b->y,-C[2]}, E[3][3], G[3][3], nx=1/sqrt(dot3(x,x)), ny=1/sqrt(dot3(y,y));
  for (int i=0;i<3;i++) { E[0][i]=x[i]*nx+y[i]*ny; E[1][i]=y[i]*ny-x[i]*nx; G[0][i]=p[i]+q[i]; G[1][i]=q[i]-p[i]; }
  for (int k=0;k<2;k++) { double m=1/sqrt(dot3(E[k],E[k])), o=1/sqrt(dot3(G[k],G[k])); for (int i=0;i<3;i++) { E[k][i]*=m; G[k][i]*=o; } }
  cross3(E[0],E[1],E[2]); cross3(G[0],G[1],G[2]); memset(v,0,sizeof *v); memcpy(v->C,C,sizeof C);
  for (int i=0;i<3;i++) for (int j=0;j<3;j++) v->R[i*3+j]=G[0][i]*E[0][j]+G[1][i]*E[1][j]+G[2][i]*E[2][j];
  return 1;
}
void view_H(const View *v, double *H) {
  for (int i=0;i<3;i++) { double t=dot3(v->R+i*3,v->C), f=i<2?FOCAL:1; H[i*3]=f*(v->R[i*3]-v->k[0]*t); H[i*3+1]=f*(v->R[i*3+1]-v->k[1]*t); H[i*3+2]=-f*t; }
}
int view_from_H(const double *H, View *v) {
  static const double at[5][2]={{0,0},{-.6,-.45},{.6,.45},{.6,-.45},{-.6,.45}}; double g[3][3], I[9], k[2]={0,0}, a[3], b[3], s=1; if (!inv3(H,I)) return 0;
  double w=(H[8]<0?-1:1); for (int c=0;c<3;c++) for (int r=0;r<3;r++) g[c][r]=w*H[r*3+c]/(r<2?FOCAL:1);
  /* across and down the screen must be square to each other and as long, and the least keystone that makes them so is the likeliest */
  for (int it=0;it<6;it++) {
    for (int r=0;r<3;r++) { a[r]=g[0][r]-k[0]*g[2][r]; b[r]=g[1][r]-k[1]*g[2][r]; }
    double aa=dot3(a,a), bb=dot3(b,b), ag=dot3(a,g[2]), bg=dot3(b,g[2]), q=2/(aa+bb), e0=.5*(aa-bb)*q, e1=dot3(a,b)*q, J[2][2]={{-ag*q,bg*q},{-bg*q,-ag*q}}, t=1/(.004*.004), n=1/(KEY*KEY); s=sqrt(.5*(aa+bb)); if (!(s>1e-6)) return 0;
    double A=t*(J[0][0]*J[0][0]+J[1][0]*J[1][0])+n, B=t*(J[0][0]*J[0][1]+J[1][0]*J[1][1]), C=t*(J[0][1]*J[0][1]+J[1][1]*J[1][1])+n, u=-t*(J[0][0]*e0+J[1][0]*e1)-n*k[0], y=-t*(J[0][1]*e0+J[1][1]*e1)-n*k[1], d=A*C-B*B;
    k[0]+=(C*u-B*y)/d; k[1]+=(A*y-B*u)/d; if (!(fabs(k[0])<.1&&fabs(k[1])<.1)) return 0;
  }
  double m=1/sqrt(dot3(a,a)), c[3]; for (int r=0;r<3;r++) a[r]*=m; m=dot3(a,b); for (int r=0;r<3;r++) b[r]-=m*a[r]; m=1/sqrt(dot3(b,b)); for (int r=0;r<3;r++) b[r]*=m; cross3(a,b,c);
  memset(v,0,sizeof *v); for (int r=0;r<3;r++) { v->R[r*3]=a[r]; v->R[r*3+1]=b[r]; v->R[r*3+2]=c[r]; } for (int j=0;j<3;j++) v->C[j]=-(v->R[j]*g[2][0]+v->R[3+j]*g[2][1]+v->R[6+j]*g[2][2])/s;
  v->k[0]=k[0]; v->k[1]=k[1];
  Tie t[5]; Factors f; int n=0; for (int i=0;i<5;i++) { double x, y, z=I[6]*at[i][0]+I[7]*at[i][1]+I[8]; if (!(z/I[8]>.05)) continue; app(I,at[i][0],at[i][1],&x,&y); t[n++]=(Tie){x,y,at[i][0],at[i][1],1e6,0,1e6}; }
  if (n<3||!settle(v,0,t,n,3,&f)) return 0;
  return misfit(v,t,n)<400;                                            /* a few pixels out */
}

/* ---------- the camera's picture ---------- */
typedef struct { const uint8_t *p; int w, h; float z; } Pic;           /* z: full size pixels for each of its own */
typedef struct { short x, y; uint8_t g, dark, small, ring; } Peak;
typedef struct { float x, y, h, th, q, gain, like, u, v, hs; int dark; } Spot;   /* place and half size in pixels, turn; then straightened, in half picture widths */
#define CELLS_W 240      /* a map of which spot is nearest, over the straightened picture */
#define CELLS_H 184
#define CELL_STEP 0.0125 /* half picture widths for each cell: 4 pixels */
#define PEAKS 40000
#define CODES_ALL (MARK_SCREENS*8)
#define CODE_RING_AND_CELLS .8 /* the dark square, as a share of the whole code */
struct Finder {
  int w, h, focus; double k1, shutter; float light[256];                      /* light: from the picture's values to light, which is what blur mixes */
  uint8_t *half, *dk, *lt; Pic pic[2]; Peak *peak; int *next;
  Spot spot[SPOTS]; int spots; int8_t *near[2], *open; double open_for;
  uint8_t *soft; float *level; uint16_t code[CODES_ALL]; float base[6][36], look[6][CODES_ALL][36], corner[SPOTS][4][2], read[SPOTS][CODES_ALL][4];     /* codes */
  uint8_t *quarter[2], *eighth[2]; int now, before; double time, gap, moved[2]; int glided;      /* small copies of this picture and the last, to see how far it all moved */
};
static inline float lit(const float *l, const Pic *im, float x, float y) {
  int xi=(int)x, yi=(int)y; float fx=x-xi, fy=y-yi; const uint8_t *p=im->p+yi*im->w+xi;
  return (l[p[0]]*(1-fx)+l[p[1]]*fx)*(1-fy)+(l[p[im->w]]*(1-fx)+l[p[im->w+1]]*fx)*fy;
}
static void halve(const uint8_t *s, uint8_t *d, int w, int h) {
  for (int y=0;y<h/2;y++) { const uint8_t *restrict a=s+(size_t)2*y*w, *restrict b=a+w; uint8_t *restrict o=d+(size_t)y*(w/2); for (int x=0;x<w/2;x++) o[x]=(uint8_t)((a[2*x]+a[2*x+1]+b[2*x]+b[2*x+1]+2)>>2); }
}
/* Where a straightened place is in the picture, in full size pixels. */
static inline void pixel(const Finder *f, double u, double v, double *x, double *y) { double g=bend(f->k1,u*u+v*v)*f->w*.5; *x=u*g+f->w*.5; *y=v*g+f->h*.5; }

/* How much of a blurred point at s lies between a and b, and how fast that changes. */
static inline float part(float s, float a, float b, float k, float *d) {
  float p=.5f+(s-a)*k, q=.5f+(s-b)*k, m=0; if (p<=0) p=0; else if (p>=1) p=1; else m=k;
  if (q<=0) q=0; else if (q>=1) q=1; else m-=k;
  *d=m; return p-q;
}

/* ---------- 1. spots ---------- */
#define LESS(a,b) ((a)<(b)?(a):(b))
#define MORE(a,b) ((a)>(b)?(a):(b))
#define FAINT 8          /* the least a middle must stand out */
#define LEAST 2.0f       /* smallest half size worth looking for, in pixels: below it anything dark fits */
/* How wide edges look, in pixels: in focus, and with a camera or a projector that's a little out. */
#define FOCUSES 3
static const float RAMP[FOCUSES]={2.5f,3.3f,4.4f};
static inline float ramp_of(const Pic *im, int focus) { float r=RAMP[focus]; return im->z==1?r:sqrtf(r*r*.25f+1.2f); }
/* How much darker (dk) or lighter (lt) each pixel is than all eight places round it: `a` away straight on, `d` on the diagonals.
 * k: four more places, this far out, that belong to the middle too. */
static void ring(const Pic *im, int a, int d, int k, uint8_t *dk, uint8_t *lt) {
  enum { WIDEST=1920 }; const uint8_t *p=im->p; const int w=im->w, h=im->h, e=MORE(a,d), n=w-2*e; const uint8_t T=FAINT-1; uint8_t lo[WIDEST], hi[WIDEST], cl[WIDEST], ch[WIDEST];
  memset(dk,0,(size_t)w*h); memset(lt,0,(size_t)w*h); if (w>WIDEST) return;
  #define FOUR(A,B,C,D) const uint8_t *restrict q=A, *restrict r=B, *restrict s=C, *restrict t=D; for (int x=0;x<n;x++)
  for (int y=e;y<h-e;y++) {
    const uint8_t *restrict c=p+y*w+e;
    { FOUR(c-a*w,c+a*w,c-a,c+a) { uint8_t m=LESS(q[x],r[x]), g=LESS(s[x],t[x]); lo[x]=LESS(m,g); m=MORE(q[x],r[x]); g=MORE(s[x],t[x]); hi[x]=MORE(m,g); } }
    { FOUR(c-d*w-d,c-d*w+d,c+d*w-d,c+d*w+d) { uint8_t m=LESS(q[x],r[x]), g=LESS(s[x],t[x]); m=LESS(m,g); lo[x]=LESS(lo[x],m); m=MORE(q[x],r[x]); g=MORE(s[x],t[x]); m=MORE(m,g); hi[x]=MORE(hi[x],m); } }
    if (k) { FOUR(c-k*w,c+k*w,c-k,c+k) { uint8_t m=LESS(q[x],r[x]), g=LESS(s[x],t[x]); m=LESS(m,g); cl[x]=LESS(c[x],m); m=MORE(q[x],r[x]); g=MORE(s[x],t[x]); m=MORE(m,g); ch[x]=MORE(c[x],m); } }
    else { memcpy(cl,c,(size_t)n); memcpy(ch,c,(size_t)n); }
    uint8_t *restrict o=dk+y*w+e, *restrict l=lt+y*w+e;
    for (int x=0;x<n;x++) { uint8_t u=MORE(lo[x],ch[x])-ch[x], v=MORE(cl[x],hi[x])-hi[x]; o[x]=u>T?u:0; l[x]=v>T?v:0; }
  }
  #undef FOUR
}
static int peaks(const uint8_t *m, const Pic *im, int dark, int r, Peak *out, int n) {
  const int w=im->w; for (int y=1;y<im->h-1;y++) {
    const uint8_t *q=m+y*w;
    for (int x=0;x+8<=w;x+=8) {
      uint64_t any; memcpy(&any,q+x,8); if (!any) continue;
      for (int i=x;i<x+8;i++) {
        int g=q[i]; if (!g||i<1||i>w-2) continue;
        const uint8_t *a=q+i-w, *b=q+i, *c=q+i+w; if (a[-1]>=g||a[0]>=g||a[1]>=g||b[-1]>=g||b[1]>g||c[-1]>g||c[0]>g||c[1]>g) continue;
        if (n<PEAKS) out[n++]=(Peak){(short)i,(short)y,(uint8_t)g,(uint8_t)dark,im->z>1,(uint8_t)r};
      }
    }
  }
  return n;
}
static int solve4(float A[4][4], float *b) {
  for (int c=0;c<4;c++) { float d=A[c][c]; if (!(d>1e-9f)) return 0; d=1/d; for (int r=c+1;r<4;r++) { float f=A[r][c]*d; for (int k=c;k<4;k++) A[r][k]-=f*A[c][k]; b[r]-=f*b[c]; } }
  for (int r=3;r>=0;r--) { float s=b[r]; for (int k=r+1;k<4;k++) s-=A[r][k]*b[k]; b[r]=s/A[r][r]; }
  return 1;
}
/* How the lens squashes a small thing at a place in the picture: Q is xx, xy, yy. Returns its size there, 1 = as in the middle. */
static float squash(const Finder *f, float x, float y, float *Q) {
  double hw=f->w*.5, u=(x+.5-hw)/hw, v=(y+.5-f->h*.5)/hw, r2=u*u+v*v, c=1+f->k1*r2, a=c*c/(2-c), m=sqrt(a*c), e=r2>1e-9?(a-c)/r2:0;
  Q[0]=(float)((c+e*u*u)/m); Q[1]=(float)(e*u*v/m); Q[2]=(float)((c+e*v*v)/m); return (float)m;
}
/* Fits the shape of a mark to a spot: P is its place, then half its size and its turn as a vector. Returns the likeness, -1 to 1. */
static float shape(const Finder *f, const Pic *im, const float *Q, float *P, int dark, float core, int iters, float *gain) {
  static const float AT[3][4]={{.85f,.55f,.3f,.12f},{.85f,.6f,.4f,.15f},{.88f,.733f,.5f,.2f}};      /* where to look, from the edge in: enough either side of the middle's own edge */
  const float *at=AT[core<.33f?0:core<.6f?1:2], ramp=ramp_of(im,f->focus); float G[8], like=0; for (int i=0;i<4;i++) { G[i]=-at[i]; G[7-i]=at[i]; }
  for (int it=0;it<=iters;it++) {
    float m=sqrtf(P[2]*P[2]+P[3]*P[3]), iw=m/ramp, ex[8], dx[8], I[64], T[64], tx[64], ty[64], gg=0, sI=0, sT=0, sTT=0, ps=0, pt=0, vt=0; int n=0; if (!(m>1&&m<60)) return 0;
    for (int i=0;i<8;i++) { float v=.5f+(core-fabsf(G[i]))*iw; ex[i]=v<0?0:v>1?1:v; dx[i]=v>0&&v<1?(G[i]>0?-iw:iw):0; gg+=8*G[i]*G[i]; sT+=ex[i]; vt+=dx[i]*G[i]; }
    vt*=sT; sT=sT*sT/64;
    for (int j=0;j<8;j++) for (int i=0;i<8;i++,n++) {
      float a=P[2]*G[i]-P[3]*G[j], b=P[3]*G[i]+P[2]*G[j], X=P[0]+Q[0]*a+Q[1]*b, Y=P[1]+Q[1]*a+Q[2]*b; if (!(X>=0&&Y>=0&&X<im->w-1&&Y<im->h-1)) return 0;
      float v=lit(f->light,im,X,Y); I[n]=v; T[n]=ex[i]*ex[j]-sT; tx[n]=dx[i]*ex[j]; ty[n]=ex[i]*dx[j]; sI+=v; ps+=v*G[i]; pt+=v*G[j]; sTT+=T[n]*T[n];
    }
    /* level and slope go first: a mark at the edge of the screen has a bright page on one side and a dark wall on the other */
    sI/=64; ps/=gg; pt/=gg; vt/=gg; float sII=0, sIT=0; n=0;
    for (int j=0;j<8;j++) for (int i=0;i<8;i++,n++) { I[n]-=sI+ps*G[i]+pt*G[j]; tx[n]-=vt*G[i]; ty[n]-=vt*G[j]; sII+=I[n]*I[n]; sIT+=I[n]*T[n]; }
    float g=sIT/(sTT+1e-6f); like=sIT/sqrtf(sTT*sII+1e-3f); if (dark) like=-like;
    *gain=fabsf(g); if (it==iters||like<.2f) return like;
    float A[4][4]={{0}}, b[4]={0}, J[4][64], i2=1/(m*m), sm=0, sz=0;
    for (n=0;n<64;n++) { float gx=g*(P[2]*tx[n]-P[3]*ty[n])*i2, gy=g*(P[3]*tx[n]+P[2]*ty[n])*i2, s=G[n&7], t=G[n>>3]; J[0][n]=Q[2]*gx-Q[1]*gy; J[1][n]=Q[0]*gy-Q[1]*gx; J[2][n]=gx*s+gy*t; J[3][n]=-gx*t+gy*s; sm+=J[2][n]; sz+=J[2][n]*T[n]; }
    sm/=64; sz/=sTT+1e-6f;
    for (n=0;n<64;n++) { J[2][n]-=sm+sz*T[n]; float e=I[n]-g*T[n]; for (int r=0;r<4;r++) { b[r]+=J[r][n]*e; for (int c=r;c<4;c++) A[r][c]+=J[r][n]*J[c][n]; } }
    float tr=A[0][0]+A[1][1]; for (int r=0;r<4;r++) { A[r][r]+=(r<2?1e-3f:1e-2f)*tr; for (int c=0;c<r;c++) A[r][c]=A[c][r]; }
    if (!solve4(A,b)) return 0;
    float far=sqrtf(b[0]*b[0]+b[1]*b[1]), grow=fabsf(b[2]*P[2]+b[3]*P[3])*i2; if (far>.3f*m) { b[0]*=.3f*m/far; b[1]*=.3f*m/far; } if (grow>.25f) { b[2]*=.25f/grow; b[3]*=.25f/grow; }
    for (int r=0;r<4;r++) P[r]-=b[r];
    m=sqrtf(P[2]*P[2]+P[3]*P[3]); if (m<LEAST) { P[2]*=LEAST/m; P[3]*=LEAST/m; }
  }
  return like;
}
/* How far a middle reaches, along rows and columns: to half way up its rim. */
static float reach(const Pic *im, const Peak *k) {
  enum { WALK=12 }; const uint8_t *o=im->p+k->y*im->w+k->x; const int c=*o, g=k->g; int ok=0; float half=0;
  for (int d=0;d<4;d++) {
    int by=d==0?1:d==1?-1:d==2?im->w:-im->w, room=d==0?im->w-1-k->x:d==1?k->x:d==2?im->h-1-k->y:k->y, top=0, v[WALK+1]={0}; if (room>WALK) room=WALK;
    for (int e=1;e<=room;e++) { v[e]=k->dark?o[e*by]-c:c-o[e*by]; if (v[e]>top) top=v[e]; else if (top>g/2&&v[e]<top*.6f) { room=e; break; } }
    if (top<g/2) continue;
    for (int e=1;e<=room;e++) if (2*v[e]>=top) { half+=e-1+(top*.5f-v[e-1])/(v[e]-v[e-1]); ok++; break; }
  }
  return ok<3?0:half/ok;
}
static void find_spots(Finder *f, const Plan *p) {
  static const struct { uint8_t small, a, d, k; } R[7]={{0,2,1,0},{0,3,2,0},{0,4,3,1},{0,5,4,1},{1,3,2,0},{1,4,3,1},{1,5,4,1}};
  int n=0, m=0, looked=0, head[256]; struct { float x, y, r; int dark; } seen[144]; const int most=(int)(sizeof seen/sizeof *seen);
  for (int i=0;i<7;i++) {
    const Pic *im=&f->pic[R[i].small]; ring(im,R[i].a,R[i].d,R[i].k,f->dk,f->lt);
    if (p->core[1]>0) n=peaks(f->dk,im,1,R[i].a,f->peak,n);
    if (p->core[0]>0) n=peaks(f->lt,im,0,R[i].a,f->peak,n);
  }
  /* the strongest first, one for each place, and only a few of a kind in one neighbourhood: a page of text is full of them */
  for (int i=0;i<256;i++) head[i]=-1;
  for (int i=0;i<n;i++) { int g=f->peak[i].g; f->next[i]=head[g]; head[g]=i; }
  for (int g=255;g>0;g--) for (int i=head[g];i>=0&&looked<most&&m<SPOTS;i=f->next[i]) {
    const Peak *k=&f->peak[i]; const Pic *im=&f->pic[k->small]; float z=im->z, x=(k->x+.5f)*z-.5f, y=(k->y+.5f)*z-.5f, r=k->ring*z; int dup=0, near=0;
    for (int j=0;j<looked;j++) if (seen[j].dark==k->dark) { float a=fabsf(seen[j].x-x), b=fabsf(seen[j].y-y); dup|=a<r&&b<r; near+=a<8*r&&b<8*r; }
    if (dup||near>=2) continue;
    seen[looked].x=x; seen[looked].y=y; seen[looked].r=r; seen[looked++].dark=k->dark;
    float half=reach(im,k), core=(float)p->core[k->dark], h=(half+(k->dark?.35f:-.35f)/z)/core, P[4]={k->x,k->y,h<LEAST?LEAST:h,0}, Q[3], gain; if (!half) continue;
    float area=squash(f,x,y,Q), like=shape(f,im,Q,P,k->dark,core,4,&gain); if (like<.5f) continue;
    float hs=hypotf(P[2],P[3])*z; Spot s={.x=(P[0]+.5f)*z-.5f,.y=(P[1]+.5f)*z-.5f,.h=hs,.th=atan2f(P[3],P[2]),.gain=gain,.like=like,.dark=k->dark,.hs=hs/area/(f->w*.5f)}; s.q=powf(like,6)*gain/(gain+20);
    for (int j=0;j<m&&!dup;j++) if (f->spot[j].dark==s.dark&&hypotf(f->spot[j].x-s.x,f->spot[j].y-s.y)<.8f*s.h) { dup=1; if (s.q>f->spot[j].q) f->spot[j]=s; }
    if (!dup) f->spot[m++]=s;
  }
  for (int i=1;i<m;i++) { Spot s=f->spot[i]; int j=i-1; while (j>=0&&f->spot[j].q<s.q) { f->spot[j+1]=f->spot[j]; j--; } f->spot[j+1]=s; }
  for (int i=0;i<m;i++) { Spot *s=&f->spot[i]; double hw=f->w*.5, u=(s->x+.5-hw)/hw, v=(s->y+.5-f->h*.5)/hw, a=unbend(f->k1,u*u+v*v); s->u=(float)(u*a); s->v=(float)(v*a); }
  f->spots=m;
}

/* ---------- 1. codes: outlines, then reading ---------- */
#define TILE 8           /* each patch this size has its own idea of dark and pale */
#define LONGEST 260      /* steps round an outline */
#define WIDEST 52        /* nothing wider than this, in pixels, is a code */
#define SQUARES 160
typedef struct { double q[4][2], u, v, side, th; float edge; int pale; } Square;   /* corners clockwise, straightened. pale: it's the outside of the white frame */
/* Follows the outline that starts left of the dark pixel (x0, y0), with dark on the right. Returns its length, or 0 if it's no code. */
static int trace(Finder *f, int x0, int y0, float (*pt)[2], float *area, float *edge) {
  static const int8_t DX[4]={0,1,0,-1}, DY[4]={-1,0,1,0}, RX[4]={0,0,-1,-1}, RY[4]={-1,0,0,-1};   /* up, right, down, left. RX, RY: the pixel on the right, leaving a corner that way */
  uint8_t *b=f->dk; const uint8_t *s=f->soft; const int w=f->w; int x=x0, y=y0+1, d=0, n=0, xa=x, xb=x, ya=y, yb=y; float A=0, E=0;
  do {
    xa=LESS(xa,x); xb=MORE(xb,x); ya=LESS(ya,y); yb=MORE(yb,y); if (n>=LONGEST||xb-xa>WIDEST||yb-ya>WIDEST) return 0;
    int l=(d+3)&3, rx=x+RX[d], ry=y+RY[d], lx=x+RX[l], ly=y+RY[l]; if (lx<1||ly<1||lx>=w-1||ly>=f->h-1) return 0;     /* the dark pixel, and the pale one beside it */
    int i=ry*w+rx, j=ly*w+lx; if (!d) b[i]=2;
    float a=s[i], c=s[j], t=f->level[(ry/TILE)*(w/TILE)+rx/TILE], k=c>a?(t-a)/(c-a):.5f; k=k<0?0:k>1?1:k; E+=c-a; pt[n][0]=rx+k*(lx-rx); pt[n++][1]=ry+k*(ly-ry);
    A+=x*(float)DY[d]-y*(float)DX[d]; x+=DX[d]; y+=DY[d]; l=(d+3)&3;
    if (!b[(y+RY[d])*w+x+RX[d]]) d=(d+1)&3; else if (b[(y+RY[l])*w+x+RX[l]]) d=l;
  } while (!(x==x0&&y==y0+1&&!d));
  *area=A*.5f; *edge=E/n; return n;
}
/* Four straight sides through an outline. */
static int square_of(const Finder *f, float (*pt)[2], int n, Square *o) {
  const double hw=f->w*.5, hh=f->h*.5; double P[LONGEST][2], cx=0, cy=0, A=0, c4=0, s4=0, L[4][2];
  for (int i=0;i<n;i++) { double u=(pt[i][0]+.5-hw)/hw, v=(pt[i][1]+.5-hh)/hw, g=unbend(f->k1,u*u+v*v); P[i][0]=u*g; P[i][1]=v*g; }
  for (int i=0;i<n;i++) { int j=i+1<n?i+1:0; double c=P[i][0]*P[j][1]-P[j][0]*P[i][1]; A+=c; cx+=(P[i][0]+P[j][0])*c; cy+=(P[i][1]+P[j][1])*c; }
  if (fabs(A)<1e-9) return 0;
  cx/=3*A; cy/=3*A; A=fabs(A)/2; const double half=.5*sqrt(A); const int st=MORE(n/14,2);
  for (int i=0;i<n;i++) { int j=(i+st)%n; double dx=P[j][0]-P[i][0], dy=P[j][1]-P[i][1], a=dx*dx-dy*dy, b=2*dx*dy, m=dx*dx+dy*dy; if (m<1e-12) continue; m*=sqrt(m); c4+=(a*a-b*b)/m; s4+=2*a*b/m; }     /* which way its sides run */
  const double th=atan2(s4,c4)/4, co=cos(th), si=sin(th);
  for (int k=0;k<4;k++) {                                             /* top, right, bottom, left, turned upright */
    double N=0, X=0, Y=0, XX=0, XY=0; int m=0;
    for (int i=0;i<n;i++) { double dx=P[i][0]-cx, dy=P[i][1]-cy, a=co*dx+si*dy, b=co*dy-si*dx, out=k==0?-b:k==1?a:k==2?b:-a, on=k&1?b:a; if (out<=0||fabs(on)>.8*LESS(out,half)) continue; N++; X+=on; Y+=out; XX+=on*on; XY+=on*out; m++; }
    if (m<3) return 0;
    double D=N*XX-X*X, sl=D>1e-12?(N*XY-X*Y)/D:0; if (fabs(sl)>.7) sl=0; else if (m<5) sl*=.5;
    L[k][0]=(Y-sl*X)/N; L[k][1]=sl;
  }
  for (int k=0;k<4;k++) {                                             /* where they meet */
    const double *a=k<2?L[0]:L[2], *b=k==1||k==2?L[1]:L[3], s1=k<2?-1:1, s2=k==1||k==2?1:-1, i=s1*a[0], sl=s1*a[1], j=s2*b[0], t=s2*b[1], x=(j+t*i)/(1-t*sl), y=i+sl*x; o->q[k][0]=cx+co*x-si*y; o->q[k][1]=cy+si*x+co*y;
  }
  double w=.5*(L[1][0]+L[3][0]), h=.5*(L[0][0]+L[2][0]), r=w/h, full=A/(4*w*h); o->u=cx; o->v=cy; o->side=2*sqrt(w*h); o->th=th; return r<1.9&&r>1/1.9&&full>.6&&full<1.25;
}
/* at: how far from dark to pale the line between them is. */
static int squares(Finder *f, float at, Square *out) {
  const int w=f->w, h=f->h, tw=w/TILE, th=h/TILE; uint8_t *lo=f->lt, *hi=f->lt+tw*th, *b=f->dk; int n=0; float pt[LONGEST][2];
  for (int ty=0;ty<th;ty++) for (int tx=0;tx<tw;tx++) { uint8_t m=255, M=0; for (int y=0;y<TILE;y++) { const uint8_t *restrict s=f->soft+(ty*TILE+y)*w+tx*TILE; for (int x=0;x<TILE;x++) { m=LESS(m,s[x]); M=MORE(M,s[x]); } } lo[ty*tw+tx]=m; hi[ty*tw+tx]=M; }
  for (int y=0;y<th;y++) for (int x=0;x<tw;x++) {
    int m=255, M=0; for (int j=MORE(y-1,0);j<=y+1&&j<th;j++) for (int i=MORE(x-1,0);i<=x+1&&i<tw;i++) { m=LESS(m,lo[j*tw+i]); M=MORE(M,hi[j*tw+i]); }
    float t=f->level[y*tw+x]=M-m>14?m+at*(M-m):-1; int cut=(int)ceilf(t);
    for (int j=0;j<TILE;j++) { const uint8_t *restrict s=f->soft+(y*TILE+j)*w+x*TILE; uint8_t *restrict o=b+(y*TILE+j)*w+x*TILE; for (int i=0;i<TILE;i++) o[i]=s[i]<cut; }
  }
  for (int y=1;y<th*TILE-1;y++) for (int x=1;x<tw*TILE-1;x++) {
    if (b[y*w+x]!=1||b[y*w+x-1]) continue;
    float A, E; int len=trace(f,x,y,pt,&A,&E); if (!len) continue;
    float side=sqrtf(fabsf(A)); if (side<3.2f||side>44||len>6.6f*side||E<2.5f) continue;
    Square q; if (!square_of(f,pt,len,&q)) continue;
    q.pale=A<0; q.edge=E; if (n<SQUARES) out[n++]=q;
  }
  return n;
}
/* A code as the camera sees it: each cell's light, and what its neighbours spill on it. Six by six, with the ring round the cells, less what all codes share. */
#define WIDE 6
#define ALL (WIDE*WIDE)
#define BLURS 6
static float blur_step(int i) { return .6f*powf(1.45f,(float)i); }    /* how wide the camera's blur is, in cells */
static void take_out(const float *b, float *v) { float d=0; for (int i=0;i<ALL;i++) d+=b[i]*v[i]; for (int i=0;i<ALL;i++) v[i]-=d*b[i]; }
static void unit(float *v) { float d=1e-9f; for (int i=0;i<ALL;i++) d+=v[i]*v[i]; d=1/sqrtf(d); for (int i=0;i<ALL;i++) v[i]*=d; }
static void codes_make(Finder *f) {
  for (int s=0;s<MARK_SCREENS;s++) { Plan p; plan_make(MARKS_CODES,s,.5625,&p); for (int i=0;i<p.n;i++) f->code[s*8+i]=p.cells[i]; }
  for (int b=0;b<BLURS;b++) {
    float k[WIDE][4], any, *B=f->base[b]; for (int i=0;i<WIDE;i++) for (int c=0;c<4;c++) k[i][c]=part((float)(i-1-c),-.5f,.5f,1/blur_step(b),&any);
    memset(B,0,sizeof f->base[b]);
    for (int c=0;c<CODES_ALL;c++) { float *t=f->look[b][c]; for (int y=0;y<WIDE;y++) for (int x=0;x<WIDE;x++) { float v=0; for (int m=0;m<16;m++) if (f->code[c]>>m&1) v+=k[x][m&3]*k[y][m>>2]; t[y*WIDE+x]=v; B[y*WIDE+x]+=v; } }
    float m=0; for (int i=0;i<ALL;i++) m+=B[i]/ALL;
    for (int i=0;i<ALL;i++) B[i]-=m;
    unit(B);
    for (int c=0;c<CODES_ALL;c++) { float *t=f->look[b][c]; m=0; for (int i=0;i<ALL;i++) m+=t[i]/ALL; for (int i=0;i<ALL;i++) t[i]-=m; take_out(B,t); unit(t); }
  }
}
/* How like each code a square is, -1 to 1, for each way it may be turned: turn e is when its corner e is the code's top left. */
static float read_square(const Finder *f, const Square *q, float (*out)[4]) {
  const double hw=f->w*.5, own=q->pale?(CODE_RING_AND_CELLS):1; float top=-1; const Pic *im=&f->pic[0];
  for (int g=-1;g<=1;g++) {                                           /* the edge is where it is give or take half a pixel */
    double grow=(q->pale?-.8:.3)+g*.4, side=(q->side*hw+2*grow)*own, z=side/(q->side*hw)*.25, U[2], V[2], g0=bend(f->k1,q->u*q->u+q->v*q->v), e=.01, gx, gy; float v[4][ALL], c[CODES_ALL][4], best=-1; int in=1;
    for (int i=0;i<2;i++) { U[i]=(q->q[1][i]+q->q[2][i]-q->q[0][i]-q->q[3][i])*z; V[i]=(q->q[2][i]+q->q[3][i]-q->q[0][i]-q->q[1][i])*z; }
    gx=(bend(f->k1,(q->u+e)*(q->u+e)+q->v*q->v)-g0)/e; gy=(bend(f->k1,q->u*q->u+(q->v+e)*(q->v+e))-g0)/e;
    for (int j=0;j<WIDE;j++) for (int i=0;i<WIDE;i++) { double a=(i-2.5)*.25, b=(j-2.5)*.25, dx=a*U[0]+b*V[0], dy=a*U[1]+b*V[1], b_=(g0+gx*dx+gy*dy)*hw; float X=(float)((q->u+dx)*b_+hw-.5), Y=(float)((q->v+dy)*b_+f->h*.5-.5); if (!(X>=0&&Y>=0&&X<im->w-1&&Y<im->h-1)) { in=0; break; } v[0][j*WIDE+i]=lit(f->light,im,X,Y); }
    if (!in) continue;
    int b=(int)lrint(log(ramp_of(im,f->focus)*8/side/blur_step(0))/log(1.45)); b=b<0?0:b>=BLURS?BLURS-1:b;
    float m=0, r=0; for (int i=0;i<ALL;i++) m+=v[0][i]/ALL;
    for (int k=1;k<4;k++) for (int j=0;j<WIDE;j++) for (int i=0;i<WIDE;i++) v[k][j*WIDE+i]=v[k-1][i*WIDE+WIDE-1-j];
    for (int k=0;k<4;k++) {
      for (int i=0;i<ALL;i++) v[k][i]-=m;
      take_out(f->base[b],v[k]); r=0; for (int i=0;i<ALL;i++) r+=v[k][i]*v[k][i];
      r=1/sqrtf(r+ALL*30.f);                                          /* a little noise keeps a plain square from looking like a code */
      for (int n=0;n<CODES_ALL;n++) { const float *t=f->look[b][n]; float l=0; for (int i=0;i<ALL;i++) l+=t[i]*v[k][i]; c[n][k]=l*r; best=MORE(best,c[n][k]); }
    }
    if (best>top) { top=best; memcpy(out,c,sizeof c); }
  }
  return top;
}
/* The squares that read best, as spots. */
static void find_codes(Finder *f, float at, int more) {
  Square q[SQUARES]; const int w=f->w, h=f->h; int n; if (!more) { f->spots=0; if (!f->code[0]) codes_make(f); }
  if (!more) for (int y=1;y<h-1;y++) {                                /* softened a little */
    const uint8_t *restrict a=f->pic[0].p+(y-1)*w, *restrict b=a+w, *restrict c=b+w; uint8_t *restrict o=f->soft+y*w;
    for (int x=1;x<w-1;x++) o[x]=(uint8_t)((a[x-1]+2*a[x]+a[x+1]+2*b[x-1]+4*b[x]+2*b[x+1]+c[x-1]+2*c[x]+c[x+1]+8)>>4);
  }
  n=squares(f,at,q);
  for (int k=0;k<n;k++) {
    float c[CODES_ALL][4], top=read_square(f,&q[k],c); if (top<.3f) continue;
    int at_=f->spots; for (int j=0;j<f->spots;j++) if (hypot(f->spot[j].u-q[k].u,f->spot[j].v-q[k].v)<.3*q[k].side) { at_=f->spot[j].q>=top?-1:j; break; }
    if (at_==SPOTS) { at_=0; for (int j=1;j<SPOTS;j++) if (f->spot[j].q<f->spot[at_].q) at_=j; if (f->spot[at_].q>=top) at_=-1; }
    if (at_<0) continue;
    /* its corners, out to the edge of the code */
    Spot s={.u=(float)q[k].u,.v=(float)q[k].v,.th=(float)q[k].th,.gain=q[k].edge,.like=1,.dark=1,.q=top}; double grow=(1+2*(q[k].pale?-.8:.3)/(q[k].side*w*.5))/(q[k].pale?1:CODE_RING_AND_CELLS); s.hs=(float)(q[k].side*grow*.5);
    for (int i=0;i<4;i++) { f->corner[at_][i][0]=(float)(q[k].u+(q[k].q[i][0]-q[k].u)*grow); f->corner[at_][i][1]=(float)(q[k].v+(q[k].q[i][1]-q[k].v)*grow); }
    f->spot[at_]=s; memcpy(f->read[at_],c,sizeof c); if (at_==f->spots) f->spots++;
  }
}

/* ---------- 2. which is which ---------- */
typedef struct { View v; const Plan *p; int spot[MARK_MAX_PLACES], turned[MARK_MAX_PLACES], screen; double score; } Guess;
/* What a spot's place is worth: this much slack in half picture widths, and as a share of its half size. */
#define SPOT0 .0012
#define SPOT1 .06
#define NEWS (-4.6)      /* against the chance that some spot is there anyway */
#define ABSENT 2.0       /* a mark that should have been spotted, and wasn't */
#define BLIND 3.0        /* one colour of mark may be burnt out, or lost in the dark, all over */
#define SMALL0 2.0       /* half size in pixels: marks this small are often not spotted, so not finding one says little... */
#define SMALL1 4.0       /* ...and marks this big nearly always are */
/* Adds marks to a guess one at a time, always the mark and spot that's the best news: near where the view so far says it is, for how sure that view is. */
static int ties(const Finder *f, const Guess *g, int i, Tie *t) {     /* a code's corners say more than its middle: how big it is, and which way it's turned */
  const Plan *p=g->p; const int k=g->spot[i]; const Spot *s=&f->spot[k];
  if (!p->cells[i]) { double e=.6*(SPOT0+SPOT1*s->hs), w=1/(e*e); *t=(Tie){p->x[i],p->y[i],s->u,s->v,w,0,w}; return 1; }
  double e=SPOT0+.03*s->hs, w=1/(e*e); for (int c=0;c<4;c++) { const float *q=f->corner[k][(c+g->turned[i])&3]; t[c]=(Tie){p->x[i]+(c==1||c==2?p->s:-p->s),p->y[i]+(c>1?p->s:-p->s),q[0],q[1],w,0,w}; }
  return 4;
}
/* Which corner of spot k is the top left of mark i, if that's what it is. */
static int turned(const Guess *g, int i, const Spot *s) {
  double P[3], Q[3]; see(&g->v,g->p->x[i],g->p->y[i],P); see(&g->v,g->p->x[i]+g->p->s,g->p->y[i],Q); return (int)lrint((atan2(Q[1]/Q[2]-P[1]/P[2],Q[0]/Q[2]-P[0]/P[2])-s->th)/(M_PI/2))&3;
}
/* One code alone says little about where the camera is, and a bad start is hard to leave. So start again from the two places farthest apart, and keep the better. */
static void afresh(View *v, const Tie *t, int n, Factors *f) {
  int a=0, b=0; double far=0; for (int i=0;i<n;i+=4) for (int j=0;j<i;j++) { double x=t[i].u-t[j].u, y=t[i].v-t[j].v, d=x*x+y*y; if (d>far) { far=d; a=j; b=i; } }
  View w; Factors g; if (far>0&&pair_view(&w,&t[a],&t[b],0)&&settle(&w,0,t,n,6,&g)&&misfit(&w,t,n)<misfit(v,t,n)) { *v=w; *f=g; }
}
static double reads(const Finder *f, const Guess *g, int i, int k, int turn) { double l=f->read[k][g->screen*8+i][turn]; return l>0?8*l-2.2:-2.2; }
static double grow(const Finder *f, Guess *g) {
  const Plan *p=g->p; Tie t[MARK_MAX_PLACES*4]; Factors fa; uint8_t used[SPOTS]={0}; int n=0, nc[2]={0,0}; double sum=0, lost[2]={0,0}, br[2]={0,0}, sz[2]={0,0}, H=(double)f->h/f->w;
  const int least=p->cells[0]?2:3; int got=0; for (int i=0;i<p->n;i++) if (g->spot[i]>=0) { const Spot *s=&f->spot[g->spot[i]]; used[g->spot[i]]=1; sum+=p->cells[i]?reads(f,g,i,g->spot[i],g->turned[i]):4*log(s->like); n+=ties(f,g,i,t+n); got++; }
  if (!settle(&g->v,0,t,n,4,&fa)) return 0;
  /* how bright and how big marks look, against what they should be: white spreads when it's burnt out, so it's learnt for each colour */
  for (int i=0;i<p->n;i++) if (g->spot[i]>=0) { const Spot *s=&f->spot[g->spot[i]]; double P[3]; see(&g->v,p->x[i],p->y[i],P); if (!(P[2]>.1)) return 0; int c=s->dark; nc[c]++; br[c]+=log(s->gain); sz[c]+=log(s->hs*P[2]/(FOCAL*p->s)); }
  for (int c=0;c<2;c++) if (nc[c]) { double e=sz[c]/nc[c]+(c?.15:-.15); sum-=.5*e*e/(.35*.35); }
  for (;;) {
    double best=0, bh=0; int bi=-1, bs=-1; lost[0]=lost[1]=0;
    for (int i=0;i<p->n;i++) if (g->spot[i]<0) {
      double P[3], J[3][8], a[8], c[8]; see(&g->v,p->x[i],p->y[i],P); if (!(P[2]>.1)) continue;
      double q=FOCAL/P[2], u=q*P[0], v=q*P[1], h=p->s*q, b=bend(f->k1,u*u+v*v), X=fabs(u*b), Y=fabs(v*b); if (X>1+h||Y>H+h) continue;
      /* how surely the view says where this one is */
      moves(&g->v,p->x[i],p->y[i],P,J); for (int k=0;k<8;k++) { a[k]=q*(J[0][k]-P[0]/P[2]*J[2][k]); c[k]=q*(J[1][k]-P[1]/P[2]*J[2][k]); }
      forward(&fa,a); forward(&fa,c); double A=0, B=0, C=0; for (int k=0;k<8;k++) { double w=a[k]/fa.d[k]; A+=w*a[k]; B+=w*c[k]; C+=c[k]*c[k]/fa.d[k]; }
      double e2=SPOT0+SPOT1*h; e2*=e2; A+=e2; C+=e2; double det=A*C-B*B, base=NEWS-.5*log(det); if (base<0) continue;
      int dk=p->dark[i], o=nc[dk]?dk:!dk, hit=0; double br0=br[o]/nc[o], sz0=sz[o]/nc[o]*(o==dk?1:-.7), wb=o==dk?.35:.5, ws=o==dk?.25:.4;
      for (int k=0;k<f->spots;k++) if (f->spot[k].dark==dk) {
        const Spot *s=&f->spot[k]; double x=s->u-u, y=s->v-v, d2=(C*x*x-2*B*x*y+A*y*y)/det; if (d2>14) continue;
        double r=log(s->hs/h)-sz0, l=log(s->gain)-br0, m=base-.5*d2-.5*r*r/(ws*ws)-.5*l*l/(wb*wb)+(p->cells[i]?reads(f,g,i,k,turned(g,i,s)):4*log(s->like)); if (m<=0) continue;
        hit=1; if (!used[k]&&m>best) { best=m; bi=i; bs=k; bh=h; }
      }
      if (!hit&&X+1.3*h<1&&Y+1.3*h<H) { double r=(h*f->w*.5-SMALL0)/(SMALL1-SMALL0); lost[dk]+=r<.15?.15:r>1?1:r; }
    }
    if (bi<0) break;
    const Spot *s=&f->spot[bs]; nc[s->dark]++; br[s->dark]+=log(s->gain); sz[s->dark]+=log(s->hs/bh); g->spot[bi]=bs; used[bs]=1; sum+=best; if (p->cells[bi]) g->turned[bi]=turned(g,bi,s); n+=ties(f,g,bi,t+n); got++; if (!settle(&g->v,0,t,n,2,&fa)) return 0;
    if (p->cells[bi]) afresh(&g->v,t,n,&fa);
  }
  if (got<least) return 0;
  for (int c=0;c<2;c++) sum-=!nc[c]&&ABSENT*lost[c]>BLIND?BLIND:ABSENT*lost[c];
  return g->score=sum-.5*odd(&g->v);
}
/* Maps of the nearest spot to every place, up to `far` away, for light ones and dark ones: -1 is none, -2 is out of the picture. */
static inline int cell_at(double u, double v) { int x=(int)floor(u/CELL_STEP)+CELLS_W/2, y=(int)floor(v/CELL_STEP)+CELLS_H/2; return x<0||y<0||x>=CELLS_W||y>=CELLS_H?-1:y*CELLS_W+x; }
static void map_spots(Finder *f, double far) {
  if (f->open_for!=f->k1) { double x, y; for (int j=0;j<CELLS_H;j++) for (int i=0;i<CELLS_W;i++) { pixel(f,(i+.5-CELLS_W/2)*CELL_STEP,(j+.5-CELLS_H/2)*CELL_STEP,&x,&y); f->open[j*CELLS_W+i]=x>6&&y>6&&x<f->w-6&&y<f->h-6?-1:-2; } f->open_for=f->k1; }
  for (int c=0;c<2;c++) memcpy(f->near[c],f->open,CELLS_W*CELLS_H);
  int r=(int)ceil(far/CELL_STEP);
  for (int i=0;i<f->spots;i++) {
    const Spot *s=&f->spot[i]; int8_t *m=f->near[s->dark]; int cx=(int)floor(s->u/CELL_STEP)+CELLS_W/2, cy=(int)floor(s->v/CELL_STEP)+CELLS_H/2;
    for (int y=MORE(cy-r,0);y<=cy+r&&y<CELLS_H;y++) for (int x=MORE(cx-r,0);x<=cx+r&&x<CELLS_W;x++) {
      double u=(x+.5-CELLS_W/2)*CELL_STEP, v=(y+.5-CELLS_H/2)*CELL_STEP, d=(u-s->u)*(u-s->u)+(v-s->v)*(v-s->v); if (d>far*far) continue;
      int8_t *o=&m[y*CELLS_W+x]; if (*o>=0) { const Spot *t=&f->spot[*o]; if ((u-t->u)*(u-t->u)+(v-t->v)*(v-t->v)<=d) continue; }
      *o=(int8_t)i;
    }
  }
}
/* How much likelier the spots are if this is the view than if they are where they are by luck. A strong spot is rarer, so it says more. */
static double support(const Finder *f, const Plan *p, const View *v, const float *rare, double c, int *n) {
  double H[9], s=0; int m=0; view_H(v,H);
  for (int k=0;k<p->n;k++) {
    double x=p->x[k], y=p->y[k], w=H[6]*x+H[7]*y+H[8]; if (w<.05) continue;
    double u=(H[0]*x+H[1]*y+H[2])/w, t=(H[3]*x+H[4]*y+H[5])/w; int at=cell_at(u,t), i=at<0?-2:f->near[p->dark[k]][at]; if (i==-2) continue;
    double g=-3; if (i>=0) { const Spot *q=&f->spot[i]; g=rare[i]+c*((u-q->u)*(u-q->u)+(t-q->v)*(t-q->v)); }
    if (g>-2) { s+=g; m++; } else s-=2;
  }
  *n=m; return s;
}
static int keep(Guess *g, int n, int most, const Guess *t) {           /* best first, one of each */
  int same=-1; for (int k=0;k<n&&same<0;k++) if (g[k].screen==t->screen) { int m=0, a=0; for (int i=0;i<t->p->n;i++) { m+=t->spot[i]>=0&&t->spot[i]==g[k].spot[i]; a+=t->spot[i]>=0; } if (m>=2||m==a) same=k; }
  if (same>=0) { if (t->score<=g[same].score) return n; memmove(g+same,g+same+1,(size_t)(n-same-1)*sizeof *g); n--; }
  if (n==most&&t->score<=g[n-1].score) return n;
  int k=n<most?n++:n-1; while (k>0&&g[k-1].score<t->score) { g[k]=g[k-1]; k--; } g[k]=*t; return n;
}
/* Any two spots could be any two marks. Every such view is tried against all the other spots, the best are grown, and the best of those come back.
 * Nearly everyone holds a gun upright, so that's tried first, and it takes a fifth of the time. */
static int arrange(Finder *f, const Plan *plans, int screens, int upright, Guess *out) {
  typedef struct { float x, y, len; int8_t a, b; } Pair; static const double SIDES[3]={0,.3,-.3};
  Guess g[VOTES]; int n=0, m=0, top=LESS(f->spots,SEEDS); const double hw=f->w*.5, sig=8/hw, c=-.5/(sig*sig); float rare[SPOTS];
  int rank[2]={0,0}; for (int i=0;i<f->spots;i++) rare[i]=(float)log(.9*f->w*f->h/(2*M_PI*64*++rank[f->spot[i].dark]));
  map_spots(f,20/hw);
  for (int s=0;s<screens;s++) {
    const Plan *p=&plans[s]; Pair pr[4][MARK_MAX_PLACES*MARK_MAX_PLACES]; int np[4]={0};
    for (int i=0;i<p->n;i++) for (int j=0;j<p->n;j++) { double x=p->x[j]-p->x[i], y=p->y[j]-p->y[i], l=hypot(x,y); int k=p->dark[i]*2+p->dark[j]; if (l>.35) pr[k][np[k]++]=(Pair){(float)(x/l),(float)(y/l),(float)l,(int8_t)i,(int8_t)j}; }
    for (int b=1;b<top;b++) for (int a=0;a<b;a++) {
      const Spot *A=&f->spot[a], *B=&f->spot[b]; float x=B->u-A->u, y=B->v-A->v, d=sqrtf(x*x+y*y), hr=A->hs/B->hs, gr=A->gain/B->gain; if (d<.1f||gr>2.6f||gr<1/2.6f) continue;
      if (A->dark==B->dark?hr>2.2f||hr<1/2.2f:A->dark?hr>2||hr<.2f:hr<.5f||hr>5) continue;
      x/=d; y/=d; float per=d/(.5f*(A->hs+B->hs))*(float)p->s, lo=A->dark!=B->dark?.5f:A->dark?.6f:.38f, hi=A->dark!=B->dark?2.1f:A->dark?2.7f:1.9f; const int k=A->dark*2+B->dark;
      for (int i=0;i<np[k];i++) {
        const Pair *q=&pr[k][i]; float z=d/q->len, r=per/q->len, co=x*q->x+y*q->y, si=y*q->x-x*q->y; if (z<.18f||z>1.7f||r<lo||r>hi||(upright?co<.8f:co>=.8f)) continue;
        double an=atan2(si,co); if ((A->h>2.8f&&fabs(remainder(an-A->th,M_PI/2))>.5)||(B->h>2.8f&&fabs(remainder(an-B->th,M_PI/2))>.5)) continue;
        Tie t[2]={{p->x[q->a],p->y[q->a],A->u,A->v,1,0,1},{p->x[q->b],p->y[q->b],B->u,B->v,1,0,1}}; Guess e; e.screen=s; e.p=p; e.score=-99; int any=0;
        for (int h=0;h<3;h++) { View w; int hits; if (!pair_view(&w,&t[0],&t[1],SIDES[h])) continue; double x=support(f,p,&w,rare,c,&hits); if (hits<3) continue; if (x>e.score) { e.score=x; e.v=w; any=1; } }
        if (!any) continue;
        for (int m=0;m<MARK_MAX_PLACES;m++) e.spot[m]=-1;
        e.spot[q->a]=a; e.spot[q->b]=b; n=keep(g,n,VOTES,&e);
      }
    }
  }
  for (int k=0;k<n;k++) if (grow(f,&g[k])>0) m=keep(out,m,GUESSES,&g[k]);
  return m;
}

/* One code that reads well is a view already. The best readings are tried first. */
static int arrange_codes(const Finder *f, const Plan *plans, int screens, Guess *out) {
  int m=0; uint8_t done[SPOTS][CODES_ALL]={{0}};
  for (int t=0;t<VOTES;t++) {
    float best=.3f; int k=-1, c=0, e=0; for (int i=0;i<f->spots;i++) for (int j=0;j<screens*8;j++) if (!done[i][j]) for (int r=0;r<4;r++) if (f->read[i][j][r]>best) { best=f->read[i][j][r]; k=i; c=j; e=r; }
    if (k<0) break;
    done[k][c]=1; const Plan *p=&plans[c/8]; const int i=c%8; const float *a=f->corner[k][e], *b=f->corner[k][(e+2)&3]; Guess g; g.p=p; g.screen=c/8; for (int j=0;j<MARK_MAX_PLACES;j++) g.spot[j]=-1;
    Tie q[2]={{p->x[i]-p->s,p->y[i]-p->s,a[0],a[1],1,0,1},{p->x[i]+p->s,p->y[i]+p->s,b[0],b[1],1,0,1}}; if (!pair_view(&g.v,&q[0],&q[1],0)) continue;
    g.spot[i]=k; g.turned[i]=e; if (grow(f,&g)>0) m=keep(out,m,GUESSES,&g);
  }
  return m;
}

/* ---------- 3. proof ---------- */
#define BURNT 250.0f     /* light past which the picture is burnt out */
#define RIDGE .001
#define HAND .05         /* a hand speeds up and slows down, so a smeared mark's place is only known to this share of the smear */
#define GREY .344f       /* how much of a code's cells is white, on average */
/* One mark, looked at closely. con: how much its middle stands out, and sd: how sure that is. Codes have a second one, for the pattern
 * of their cells. off: how far it was from where it was expected, in pixels. The rest is as in a Tie. gb, bb: whether white has spread. */
typedef struct { int in; float con[2], sd[2], page, psd, off, smear, gb, bb; double u, v, uu, uv, vv; } Look;
/* What the picture is made of here: the frame everywhere, then the page, the wall and the middle, each as light as it needs to be.
 * (bx, by): how far it moved while the shutter was open. stay: judge the mark where it's expected, not where it fits best. */
static void look_at(const Finder *f, const Pic *im, const View *v, const Plan *p, int i, double bx, double by, int iters, int stay, Look *o) {
  enum { LEVELS=5, ACROSS=13, MOST=ACROSS*ACROSS*2 }; const double hw=f->w*.5, hh=f->h*.5; double P[3]; memset(o,0,sizeof *o);
  see(v,p->x[i],p->y[i],P); if (!(P[2]>.1)) return;
  double q=FOCAL/P[2], u=q*P[0], w=q*P[1], r2=u*u+w*w; if (r2>3) return;
  /* the lens near here, then how many pixels half a mark is, across and down, and back */
  double bo=bend(f->k1,r2), e=1e-3, b1=bend(f->k1,(u+e)*(u+e)+w*w), b2=bend(f->k1,u*u+(w+e)*(w+e)), cx=u*bo*hw+hw, cy=w*bo*hw+hh;
  double L[4]={((u+e)*b1-u*bo)/e*hw,(u*b2-u*bo)/e*hw,(w*b1-w*bo)/e*hw,((w+e)*b2-w*bo)/e*hw}; const double *R=v->R, z=1/im->z, s=p->s*z;
  double a0=q*(R[0]-P[0]/P[2]*R[6]), a1=q*(R[1]-P[0]/P[2]*R[7]), a2=q*(R[3]-P[1]/P[2]*R[6]), a3=q*(R[4]-P[1]/P[2]*R[7]);
  double M[4]={(L[0]*a0+L[1]*a2)*s,(L[0]*a1+L[1]*a3)*s,(L[2]*a0+L[3]*a2)*s,(L[2]*a1+L[3]*a3)*s}, det=M[0]*M[3]-M[1]*M[2]; if (!(fabs(det)>.5)) return;
  double mi[4]={M[3]/det,-M[1]/det,-M[2]/det,M[0]/det};
  const int dark=p->dark[i], cells=p->cells[i], lv=cells?5:4, G=cells?13:9;
  const float hx=(float)sqrt(M[0]*M[0]+M[2]*M[2]), hy=(float)sqrt(M[1]*M[1]+M[3]*M[3]), x0=(float)(cx*z-.5), y0=(float)(cy*z-.5), ramp=ramp_of(im,v->focus), ix=hx/ramp, iy=hy/ramp, bloom=(float)(v->bloom*z);
  const float grow=dark?-bloom:bloom, kx=(float)p->core[dark]+grow/hx, ky=(float)p->core[dark]+grow/hy, wx=bloom/hx, wy=bloom/hy;
  bx*=z; by*=z; const float len=(float)sqrt(bx*bx+by*by), ds=(float)(mi[0]*bx+mi[1]*by), dt=(float)(mi[2]*bx+mi[3]*by); const int nb=len<.7f?1:LESS((int)(len/1.3f)+2,14);
  /* a grid over the mark, longer the way it moved */
  float gx[MOST], gy[MOST], B[LEVELS][MOST], Dx[LEVELS][MOST], Dy[LEVELS][MOST], tb[MOST]; int n=0; const float hm=.5f*(hx+hy);
  { float ex=1, ey=0, ha=1.05f; int na=G; if (nb>1) { ha=1+.4f*len/hm; na=LESS((int)(G*ha),2*G); ex=(float)bx/len; ey=(float)by/len; }
    for (int j=0;j<G;j++) for (int k=0;k<na;k++,n++) { float a=ha*(2.f*k/(na-1)-1), b=1.05f*(2.f*j/(G-1)-1); gx[n]=nb>1?(ex*a-ey*b)*hm:(float)(M[0]*a+M[1]*b); gy[n]=nb>1?(ey*a+ex*b)*hm:(float)(M[2]*a+M[3]*b); } }
  /* which of its sides are the edge of the screen, with the wall beyond */
  const float far=9, left=p->x[i]<-1+1.01*p->s?-1:-far, right=p->x[i]>1-1.01*p->s?1:far, top=p->y[i]<-p->aspect+1.01*p->s?-1:-far, foot=p->y[i]>p->aspect-1.01*p->s?1:far;
  for (int k=0;k<n;k++) {
    float s0=(float)(mi[0]*gx[k]+mi[1]*gy[k]), t0=(float)(mi[2]*gx[k]+mi[3]*gy[k]), V[LEVELS]={0}, S[LEVELS]={0}, T[LEVELS]={0}, bl=0, in=1.f/nb;
    for (int j=0;j<nb;j++) {
      float g=nb>1?(float)j/(nb-1)-.5f:0, x=s0+g*ds, y=t0+g*dt, da, db, dc, dd, de, dh, a=part(x,-kx,kx,ix,&da), b=part(y,-ky,ky,iy,&db), c=part(x,-1,1,ix,&dc), d=part(y,-1,1,iy,&dd), ee=part(x,left,right,ix,&de), h=part(y,top,foot,iy,&dh);
      V[1]+=ee*h-c*d; S[1]+=de*h-dc*d; T[1]+=ee*dh-c*dd; V[2]+=1-ee*h; S[2]-=de*h; T[2]-=ee*dh; V[3]+=a*b; S[3]+=da*b; T[3]+=a*db; bl+=(da!=0)*b+a*(db!=0);
      if (!cells||fabsf(x)>.4f+wx+.5f/ix||fabsf(y)>.4f+wy+.5f/iy) continue;
      /* a code: the dark square with grey in the middle, and then what its own cells make of that grey */
      float X[4], Y[4], dX[4], dY[4], C=0, Cx=0, Cy=0, gq, dgx, dgy, gx_=part(x,-.4f,.4f,ix,&dgx), gy_=part(y,-.4f,.4f,iy,&dgy); gq=GREY*gx_*gy_; dgx*=GREY*gy_; dgy*=GREY*gx_;
      for (int m=0;m<4;m++) { X[m]=part(x,-.4f+.2f*m-wx,-.2f+.2f*m+wx,ix,&dX[m]); Y[m]=part(y,-.4f+.2f*m-wy,-.2f+.2f*m+wy,iy,&dY[m]); }
      for (int m=0;m<16;m++) if (cells>>m&1) { C+=X[m&3]*Y[m>>2]; Cx+=dX[m&3]*Y[m>>2]; Cy+=X[m&3]*dY[m>>2]; }
      if (C>1) { C=1; Cx=Cy=0; }
      V[3]-=gq; S[3]-=dgx; T[3]-=dgy; V[4]+=gq-C; S[4]+=dgx-Cx; T[4]+=dgy-Cy;
    }
    B[0][k]=1; Dx[0][k]=Dy[0][k]=0; tb[k]=bl*in/ramp*(dark?-1:1);
    for (int j=1;j<lv;j++) { B[j][k]=V[j]*in; Dx[j][k]=(float)(mi[0]*S[j]+mi[2]*T[j])*in; Dy[j][k]=(float)(mi[1]*S[j]+mi[3]*T[j])*in; }
  }
  double X=x0, Y=y0, W[3]={0}, s2=0;
  for (int it=0;it<=iters;it++) {
    float I[MOST]; uint8_t in[MOST], ok[MOST]; int m=0, all=0, burnt=0; double N[LEVELS][LEVELS+1], l[LEVELS], left_over;
    for (int k=0;k<n;k++) { float px=(float)X+gx[k], py=(float)Y+gy[k]; in[k]=ok[k]=px>=0&&py>=0&&px<im->w-1&&py<im->h-1; if (in[k]) { I[k]=lit(f->light,im,px,py); all++; burnt+=I[k]>BURNT; } }
    if (all<n*2/3) return;
    o->in=1;
    /* least squares for the levels, the middle last, so what's left of it is its own. Where the picture is burnt out, brighter still is no miss. */
    for (int pass=0;;pass++) {
      memset(N,0,sizeof N); left_over=0; m=0;
      for (int k=0;k<n;k++) if (ok[k]) { float c=I[k]; m++; left_over+=c*c; for (int r=0;r<lv;r++) { for (int j=r;j<lv;j++) N[r][j]+=B[r][k]*B[j][k]; N[r][lv]+=B[r][k]*c; } }
      N[1][1]+=RIDGE*m; N[2][2]+=RIDGE*m;
      for (int c=0;c<lv;c++) { double d=N[c][c]+1e-6*m; left_over-=N[c][lv]*N[c][lv]/d; for (int r=c+1;r<lv;r++) { double y=N[c][r]/d; for (int j=r;j<=lv;j++) N[r][j]-=y*N[c][j]; } }
      for (int r=lv-1;r>=0;r--) { double y=N[r][lv]; for (int j=r+1;j<lv;j++) y-=N[r][j]*l[j]; l[r]=y/(N[r][r]+1e-6*m); }
      if (!burnt||pass) break;
      int some=0; for (int k=0;k<n;k++) if (in[k]) { float c=0; for (int j=0;j<lv;j++) c+=(float)l[j]*B[j][k]; ok[k]=!(I[k]>BURNT&&c>I[k]); some+=ok[k]; }
      if (some<n/6) return;
    }
    double rss=left_over<0?0:left_over; s2=rss/(m-6)+2;
    if (!it||!stay) for (int j=3;j<lv;j++) { o->con[j-3]=(float)(dark?-l[j]:l[j]); o->sd[j-3]=(float)sqrt(s2/(N[j][j]+1e-6*m)); }
    if (!it||!stay) { o->page=(float)(dark?-l[1]:l[1]); o->psd=(float)sqrt(s2/(N[1][1]+1e-6*m)); }
    /* the step that suits the rest best, once the levels have had their say: the parts of the slopes that levels could explain don't count */
    double A=0, D=0, C=0, U=0, Q=0, bb=0, gb=0, K[2][LEVELS]={{0}};
    for (int k=0;k<n;k++) if (ok[k]) { double r=I[k]-l[0], mx=0, my=0, t=l[3]*tb[k]; for (int j=1;j<lv;j++) { r-=l[j]*B[j][k]; mx+=l[j]*Dx[j][k]; my+=l[j]*Dy[j][k]; } A+=mx*mx; D+=mx*my; C+=my*my; U-=mx*r; Q-=my*r; bb+=t*t; gb+=t*r; for (int j=0;j<lv;j++) { K[0][j]+=mx*B[j][k]; K[1][j]+=my*B[j][k]; } }
    for (int c=0;c<lv;c++) { double d=N[c][c]+1e-6*m, y0_=K[0][c]/d, y1_=K[1][c]/d; A-=y0_*K[0][c]; D-=y0_*K[1][c]; C-=y1_*K[1][c]; for (int j=c+1;j<lv;j++) { K[0][j]-=y0_*N[c][j]; K[1][j]-=y1_*N[c][j]; } }
    if (A<0) A=0;
    if (C<0) C=0;
    W[0]=A; W[1]=D; W[2]=C; o->gb=(float)gb; o->bb=(float)bb; if (it==iters) break;
    double d=(A+s2)*(C+s2)-D*D, dx=((C+s2)*U-D*Q)/d, dy=((A+s2)*Q-D*U)/d, st=sqrt(dx*dx+dy*dy), lim=.45*hm; if (st>lim) { dx*=lim/st; dy*=lim/st; } X+=dx; Y+=dy;
  }
  double dx=(X-x0)*im->z, dy=(Y-y0)*im->z; o->off=(float)sqrt(dx*dx+dy*dy); bx*=im->z; by*=im->z; o->smear=(float)sqrt(bx*bx+by*by);
  /* how sure its place is, in full pixels: never better than a twelfth of one, nor than a share of the smear. Then straightened. */
  double A=W[0]*z*z/s2, D=W[1]*z*z/s2, C=W[2]*z*z/s2, d=A*C-D*D+1e-12, ca=C/d+.007+HAND*HAND*bx*bx, cb=-D/d+HAND*HAND*bx*by, cc=A/d+.007+HAND*HAND*by*by; d=ca*cc-cb*cb; A=cc/d; D=-cb/d; C=ca/d;
  o->uu=L[0]*L[0]*A+2*L[0]*L[2]*D+L[2]*L[2]*C; o->uv=L[0]*L[1]*A+(L[0]*L[3]+L[1]*L[2])*D+L[2]*L[3]*C; o->vv=L[1]*L[1]*A+2*L[1]*L[3]*D+L[3]*L[3]*C;
  double px=(cx+dx-hw)/hw, py=(cy+dy-hh)/hw, k=unbend(f->k1,px*px+py*py); o->u=px*k; o->v=py*k;
}

typedef struct { int in, good; double sum, which; Look k[MARK_MAX_PLACES]; } Proof;   /* which: the part of the sum that says it's these marks, and not others that look like them */
#define CERTAIN 99
static double middling(double *c, int n) { for (int i=1;i<n;i++) for (int j=i;j>0&&c[j-1]>c[j];j--) { double t=c[j]; c[j]=c[j-1]; c[j-1]=t; } return n?c[n/2]:0; }
/* What seeing this much of a mark is worth, when it should be l and the most any mark has is big. */
static double worth(double con, double sd, double l, double big) {
  double s=sqrt(sd*sd+.04*l*l), e=(con-l)/s, w=sd>.05*big?sd:.05*big, r=fabs(con)/big, yes=exp(-.5*e*e)/s, no=.5*exp(-.5*(con/w)*(con/w))/w+.42/big*(r<1.5?1:exp(1.5-r));
  return log(.97*yes/no+.03);
}
/* A code's pattern. If it's some other code, chance makes some of it fit. */
static double pattern(double con, double sd, double l, double big) {
  double s=sqrt(sd*sd+.04*big*big), e=(con-l)/s, w=sqrt(sd*sd+.09*big*big), r=con/w; return log(.97*exp(-.5*e*e)/s/(exp(-.5*r*r)/w+.05/big)+.03);
}
/* And its outline, against the page: any page is at least as light as black, and no lighter than white. Many are black or white, and leave no outline. */
static double outline(double page, double sd, double big) {
  double w=sd>.06*big?sd:.06*big, n=.4*exp(-.5*(page/w)*(page/w))/w, r=page/big, yes=.45*n+(r>0&&r<1.2?.5/big:.02/big), no=.75*n+.08/big*(fabs(r)<1.5?1:exp(1.5-fabs(r)));
  return log(.97*yes/no+.03);
}
/* How much likelier the picture is with the screen there than without: a sum of logs. Black and white are the same on every mark, so marks of a kind must stand out alike. */
static void weigh(const View *v, const Plan *p, Proof *o) {
  double lev[3], c[MARK_MAX_PLACES];
  for (int d=0;d<3;d++) { int m=0; for (int i=0;i<p->n;i++) { const Look *k=&o->k[i]; int j=d>1; if (!k->in||(j?!p->cells[i]:p->dark[i]!=d)||k->sd[j]>.5f*fabsf(k->con[j])) continue; c[m++]=k->con[j]; } lev[d]=middling(c,m); }
  double big=MORE(lev[0],lev[1]); for (int d=0;d<2;d++) if (!(lev[d]>.15*big)) lev[d]=big;
  lev[2]=lev[2]<.5*big?.5*big:lev[2]>1.2*big?1.2*big:lev[2];           /* cells are small, so blur leaves less of them */
  o->in=o->good=0; o->sum=0; o->which=p->cells[0]?0:CERTAIN; for (int i=0;i<p->n;i++) o->in+=o->k[i].in;
  if (!(big>0)) { o->sum=-9; return; }
  for (int i=0;i<p->n;i++) if (o->k[i].in) {
    const Look *k=&o->k[i]; double x=worth(k->con[0],k->sd[0],lev[p->dark[i]],big); if (p->cells[i]) { double y=pattern(k->con[1],k->sd[1],lev[2],big); x+=y; o->which+=y; }
    if (x>0) { x+=outline(k->page,k->psd,big); double so=.15+.5*k->sd[0]/big, z=.5*k->off*k->off/(so*so+HAND*HAND*k->smear*k->smear); x-=LESS(z,3); }
    o->sum+=x; o->good+=x>1;
  }
  double e=odd(v); if (e>3) o->sum-=.5*(e-3);
}
/* Looks at every mark in view, then settles on the view that suits them all. last: a view to lean on. For the smear, was: the view a picture ago,
 * or back: the turn that takes this view back to it. open: for how much of the time between them the shutter was open. */
static int prove(const Finder *f, const Plan *p, View *v, const View *was, const double *back, double open, const View *last, int rounds, int iters, Proof *o) {
  const double hw=f->w*.5, H=(double)f->h/f->w; View w0;
  for (int r=0;r<=rounds;r++) {
    Tie t[MARK_MAX_PLACES]; int n=0; double gb=0, bb=0; memset(o,0,sizeof *o); if (back) { w0=*v; turn(w0.R,back); was=&w0; }
    for (int i=0;i<p->n;i++) {
      double P[3], bx=0, by=0; see(v,p->x[i],p->y[i],P); if (!(P[2]>.1)) continue;
      double u=FOCAL*P[0]/P[2], w=FOCAL*P[1]/P[2], b=bend(f->k1,u*u+w*w), s=p->s*FOCAL/P[2], h=s*hw; if (!(fabs(u*b)+.5*s<1&&fabs(w*b)+.5*s<H)) continue;
      if (was) { see(was,p->x[i],p->y[i],P); if (P[2]>.1) { double a=FOCAL*P[0]/P[2], c=FOCAL*P[1]/P[2], d=bend(f->k1,a*a+c*c); bx=(u*b-a*d)*hw*open; by=(w*b-c*d)*hw*open; } }
      Look *k=&o->k[i]; look_at(f,&f->pic[h>(p->cells[i]?14:7)],v,p,i,bx,by,r<rounds?iters:1,r==rounds,k); if (!k->in) continue;
      if (k->con[0]>2.5f*k->sd[0]&&k->off<.8*h+1) { t[n++]=(Tie){p->x[i],p->y[i],k->u,k->v,k->uu,k->uv,k->vv}; gb+=k->gb; bb+=k->bb; }
    }
    if (r==rounds) weigh(v,p,o);
    Factors fa; if (n<2||!settle(v,last,t,n,2,&fa)) return 0;
    if (!last&&!r&&n>2) other_side(v,t,n);
    if (bb>1) { v->bloom+=.7*gb/(bb+1e-6); v->bloom=v->bloom<-1?-1:v->bloom>3?3:v->bloom; }
  }
  return o->good;
}
/* Thousands of views were tried, so a few marks that fit are no surprise. And codes all look alike but for their pattern, so that must do its part. */
#define LUCK 3
#define ALIKE 2
static double cautious(const Proof *o, double which) { double a=o->sum-LUCK, b=which+ALIKE; return LESS(a,b); }
static void report(const View *v, const Proof *o, Sight *s) { s->v=*v; s->in=o->in; s->seen=o->good; s->sure=o->sum; s->which=o->which; }

/* ---------- 4. following ---------- */
/* How far the whole picture moved since the last one, in pixels. Swinging a gun moves everything together, so small copies will do. */
static double apart(const uint8_t *a, const uint8_t *b, int w, int h, int dx, int dy) {      /* mean difference of a, and b moved by (dx, dy) */
  int x0=dx<0?-dx:0, x1=dx>0?w-dx:w, y0=dy<0?-dy:0, y1=dy>0?h-dy:h; unsigned s=0;
  for (int y=y0;y<y1;y++) { const uint8_t *restrict p=a+y*w, *restrict q=b+(y+dy)*w+dx; unsigned r=0; for (int x=x0;x<x1;x++) r+=(unsigned)abs(p[x]-q[x]); s+=r; }
  return (double)s/((x1-x0)*(y1-y0));
}
#define WHOLE 1.05       /* the middle of the picture moves this much more than all of it does on average, because of the lens */
static int glide(Finder *f) {
  if (f->glided) return f->glided>0;
  f->glided=-1; f->moved[0]=f->moved[1]=0; if (!f->before) return 0;
  enum { REACH=7 }; const uint8_t *q=f->quarter[f->now], *q0=f->quarter[!f->now], *t=f->eighth[f->now], *t0=f->eighth[!f->now]; int bx=0, by=0, ix=2, iy=2, w=f->w/4, h=f->h/4; double best=1e9, g[5][5];
  for (int y=-REACH;y<=REACH;y++) for (int x=-REACH;x<=REACH;x++) { double d=apart(t0,t,w/2,h/2,x,y)+.004*(x*x+y*y); if (d<best) { best=d; bx=x; by=y; } }
  best=1e9; for (int y=0;y<5;y++) for (int x=0;x<5;x++) { g[y][x]=apart(q0,q,w,h,2*bx+x-2,2*by+y-2); if (g[y][x]<best) { best=g[y][x]; ix=x; iy=y; } }
  double x=2*bx+ix-2, y=2*by+iy-2;
  if (ix>0&&ix<4) { double l=g[iy][ix-1]-best, r=g[iy][ix+1]-best, m=MORE(l,r); if (m>1e-6) x+=.5*(l-r)/m; }
  if (iy>0&&iy<4) { double l=g[iy-1][ix]-best, r=g[iy+1][ix]-best, m=MORE(l,r); if (m>1e-6) y+=.5*(l-r)/m; }
  f->moved[0]=4*WHOLE*x; f->moved[1]=4*WHOLE*y; f->glided=1; return 1;
}
/* The turn that moves what's in the middle of the picture this many pixels. */
static void swing(const Finder *f, double x, double y, double *w) { double k=FOCAL*f->w*.5; w[0]=-y/k; w[1]=x/k; w[2]=0; }
/* Carries on turning as it did: r times the last change. */
static void advance(View *v, const View *was, double r) {
  double D[9], w[3]; for (int i=0;i<3;i++) for (int j=0;j<3;j++) D[i*3+j]=dot3(v->R+i*3,was->R+j*3);
  double c=(D[0]+D[4]+D[8]-1)/2, a=acos(c>1?1:c<-1?-1:c), k=r*(a>1e-6?a/(2*sin(a)):.5); w[0]=k*(D[7]-D[5]); w[1]=k*(D[2]-D[6]); w[2]=k*(D[3]-D[1]); turn(v->R,w);
}
#define TRUST 20         /* the most that earlier pictures count for */
#define FAST 4           /* pixels between two pictures */
int finder_follow(Finder *f, const Plan *plans, int screens, int number, Track *t, double time, Sight *s) {
  memset(s,0,sizeof *s); if (!t->run) return 0;
  const Plan *p=&plans[number]; const double since=time-t->t, open=since>0&&f->shutter>0?LESS(1,f->shutter/since):1, trust=.7*LESS(t->trust,TRUST); View g=t->v, v, bv=g; Proof o, best; double w[3], back[3], fast=0; best=(Proof){.sum=-99};
  #define TRY(from,to) do { if (prove(f,p,&v,from,to,open,&t->v,2,2,&o)&&o.sum>best.sum) { bv=v; best=o; } } while (0)
  const int steady=t->run>1&&t->t>t->tw;
  if (steady) { double r=since/(t->t-t->tw); if (r>0&&r<5) advance(&g,&t->was,r); fast=hypot(dot3(g.R+3,t->v.R+6),dot3(g.R,t->v.R+6))*FOCAL*f->w*.5; v=g; TRY(&t->v,0); }
  /* The whole picture says how far it moved, whichever way it turned. In a fast swing that's the better guess. */
  if (best.sum<MAYBE||fast>FAST) { if (since<1.5*f->gap&&glide(f)) { g=t->v; swing(f,f->moved[0],f->moved[1],w); turn(g.R,w); for (int i=0;i<3;i++) back[i]=-w[i]; v=g; TRY(0,back); } else if (!steady) { v=g; TRY(&t->v,0); } }
  /* Two screens can show the same thing, and then the picture alone may have put this one where the other is. */
  if (best.sum<MAYBE||best.which<0) for (int j=0;j<screens;j++) if (j!=number) { Proof q; View u=bv; if (prove(f,&plans[j],&u,&t->v,0,open,&t->v,1,2,&q)&&LESS(q.sum,q.which)>SURELY&&q.sum>best.sum+SURELY) { t->run=0; return -1; } }
  if (best.sum<MAYBE&&(best.good<2||best.sum+trust<MAYBE)) {           /* one poor picture among good ones is no reason to let go. Else keep guessing where it went, for a while */
    if (time-t->seen>.5) { t->run=0; return 0; }
    if (best.good>1&&best.sum>-8) t->v=bv; else t->v=g;
    t->t=time; t->run=1; t->trust=0; return 0;
  }
  #undef TRY
  if (!(t->pictures++&7)&&fast<FAST) { Proof q; View u=bv; u.focus+=t->pictures&8?1:-1; if (u.focus>=0&&u.focus<FOCUSES&&prove(f,p,&u,&t->v,0,open,&t->v,0,1,&q)&&q.sum>best.sum+.5) { bv.focus=f->focus=u.focus; } }
  t->seen=time; t->trust=trust+best.sum; t->was=t->v; t->tw=t->t; t->v=bv; t->t=time; if (t->run<9) t->run++;
  report(&bv,&best,s);
  t->which=LESS(t->which+.5*best.which,CERTAIN); if (!t->known) { s->sure=cautious(&best,t->which); t->known=s->sure>=SURELY; }
  return 1;
}

/* ---------- the whole ---------- */
Finder *finder_create(int w, int h) {
  Finder *f=calloc(1,sizeof *f); if (!f) return 0; const size_t n=(size_t)w*h; f->w=w; f->h=h;
  f->half=calloc(n/4,1); f->dk=calloc(n,1); f->lt=calloc(n,1); f->peak=calloc(PEAKS,sizeof *f->peak); f->next=calloc(PEAKS,sizeof *f->next); f->open=calloc(CELLS_W*CELLS_H,1); f->open_for=1e9; f->soft=calloc(n,1); f->level=calloc(n/(TILE*TILE),sizeof *f->level);
  int ok=f->half&&f->dk&&f->lt&&f->peak&&f->next&&f->open&&f->soft&&f->level;
  for (int i=0;i<2;i++) { f->near[i]=calloc(CELLS_W*CELLS_H,1); f->quarter[i]=calloc(n/16,1); f->eighth[i]=calloc(n/64,1); ok=ok&&f->near[i]&&f->quarter[i]&&f->eighth[i]; }
  if (!ok) { finder_destroy(f); return 0; }
  for (int i=0;i<256;i++) { float v=(i-16)/219.f; f->light[i]=v>0?255*v*v:0; }
  return f;
}
void finder_destroy(Finder *f) {
  if (!f) return;
  free(f->half); free(f->dk); free(f->lt); free(f->peak); free(f->next); free(f->open); free(f->soft); free(f->level);
  for (int i=0;i<2;i++) { free(f->near[i]); free(f->quarter[i]); free(f->eighth[i]); }
  free(f);
}
void finder_see(Finder *f, const uint8_t *luma, double k1, double shutter, double time) {
  const int w=f->w, h=f->h; f->k1=k1; f->shutter=shutter; f->gap=time-f->time; f->before=f->time>0&&f->gap>0&&f->gap<.1; f->time=time; f->glided=0; f->now=!f->now;
  halve(luma,f->half,w,h); halve(f->half,f->quarter[f->now],w/2,h/2); halve(f->quarter[f->now],f->eighth[f->now],w/4,h/4);
  f->pic[0]=(Pic){luma,w,h,1}; f->pic[1]=(Pic){f->half,w/2,h/2,2};
}
/* How far apart two views have the screen, in pixels, in the middle of the picture. */
static double beside(const Finder *f, const View *a, const View *b) {
  double H[9], I[9], x, y, P[3]; view_H(a,H); if (!inv3(H,I)) return 999;
  app(I,0,0,&x,&y); see(b,x,y,P); return P[2]>.05?hypot(P[0]/P[2],P[1]/P[2])*FOCAL*f->w*.5:999;
}
static double awkward(const View *v) { return v->R[4]<0?6:0; }              /* hardly anyone holds a gun upside down */
/* The same place, turned upside down. */
static View upside_down(View v) { for (int i=0;i<3;i++) { v.R[i*3]=-v.R[i*3]; v.R[i*3+1]=-v.R[i*3+1]; } for (int i=0;i<2;i++) { v.C[i]=-v.C[i]; v.k[i]=-v.k[i]; } return v; }
/* Two screens in one place: the clearly surer one is there. If neither is, neither is trusted. */
static int covers(const View *v, double aspect, const View *w) {       /* whether the middle of screen w is seen on screen v */
  double P[3], o[2]={0,0}, H[9], I[9]; see(w,o[0],o[1],P); if (!(P[2]>.05)) return 0;
  view_H(v,H); if (!inv3(H,I)) return 0;
  app(I,FOCAL*P[0]/P[2],FOCAL*P[1]/P[2],&o[0],&o[1]); return fabs(o[0])<1&&fabs(o[1])<aspect;
}
void finder_find(Finder *f, MarkStyle style, const Plan *plans, int screens, Sight *out) {
  memset(out,0,(size_t)screens*sizeof *out); if (style==MARKS_NONE||screens<1) return;
  double back[3]; int moved=glide(f); if (moved) swing(f,-f->moved[0],-f->moved[1],back);
  const double open=f->gap>0&&f->shutter>0?LESS(1,f->shutter/f->gap):1; int any=0;
  const int codes=style==MARKS_CODES; if (!codes) find_spots(f,plans);
  for (int first=1;first>=0&&!any;first--) {                          /* a second go: at spots that are fainter, or a gun that isn't upright */
    Guess g[GUESSES]; int n; if (codes) { find_codes(f,first?.65f:.45f,!first); n=arrange_codes(f,plans,screens,g); } else n=arrange(f,plans,screens,first,g);
    for (int k=0;k<n;k++) {
      Sight *s=&out[g[k].screen]; Proof o; View v=g[k].v; if (s->sure>20) continue;
      v.bloom=0; v.focus=f->focus; if (!prove(f,g[k].p,&v,0,moved?back:0,open,0,2,2,&o)||(o.sum-=awkward(&v))<MAYBE) continue;
      /* The marks of another screen would be in the same places, and so would its own upside down. In a fast swing they can look alike,
       * a bit less than half a mark to the side. So try them all: only a view that beats every other is worth having. */
      const double len=hypot(f->moved[0],f->moved[1]), wide=.42*2*g[k].p->s*FOCAL/sqrt(dot3(v.C,v.C))*f->w*.5/(len+1e-9); const int own=g[k].screen, shifts=moved&&len>4?3:1; Proof best=o; View bv=v; double next=-99; int at=2*own;
      for (int j=0;j<2*screens;j++) for (int h=0;h<shifts;h++) if (j!=2*own||h) {
        Proof q; double w[3]; View u=j&1?upside_down(v):v; if (h) { swing(f,(2*h-3)*wide*f->moved[1],(3-2*h)*wide*f->moved[0],w); turn(u.R,w); }
        if (!prove(f,&plans[j>>1],&u,0,moved?back:0,open,0,1,2,&q)||(j==at&&beside(f,&u,&bv)<2)) continue;
        q.sum-=awkward(&u);
        if (q.sum>best.sum) { next=best.sum; best=q; bv=u; s=&out[j>>1]; at=j; } else next=MORE(next,q.sum);
      }
      double sure=cautious(&best,best.which); if (best.sum-next>3&&sure>=MAYBE&&sure>s->sure) {
        for (int b=0;b<FOCUSES;b++) if (b!=f->focus) { Proof q; View u=bv; u.focus=b; if (prove(f,&plans[s-out],&u,0,moved?back:0,open,0,1,2,&q)&&(q.sum-=awkward(&u))>best.sum) { best=q; bv=u; sure=cautious(&best,best.which); } }
        report(&bv,&best,s); s->sure=sure; any=1; f->focus=bv.focus;
      }
    }
  }
  if (!any) f->focus=(f->focus+1)%FOCUSES;                             /* another one next time */
  for (int a=0;a<screens;a++) for (int b=0;b<a;b++) if (out[a].seen&&out[b].seen&&(covers(&out[a].v,plans[a].aspect,&out[b].v)||covers(&out[b].v,plans[b].aspect,&out[a].v))) {
    double d=out[a].sure-out[b].sure; if (d<3) out[a].seen=0;
    if (d>-3) out[b].seen=0;
  }
}
