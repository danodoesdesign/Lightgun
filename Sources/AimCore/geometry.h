/* Small helpers shared by the matcher and the mark finder. Not part of the interface. */
#ifndef GEOMETRY_H
#define GEOMETRY_H
#include <math.h>
#include <string.h>

#define FOCAL 1.6        /* the camera's focal length in half picture widths, measured on a real gun */

static inline void mul3(const double *a, const double *b, double *o) {
  double r[9];
  for (int i=0;i<3;i++) for (int j=0;j<3;j++) r[i*3+j]=a[i*3]*b[j]+a[i*3+1]*b[3+j]+a[i*3+2]*b[6+j];
  memcpy(o,r,sizeof r);
}
static inline int inv3(const double *m, double *o) {
  double a=m[0],b=m[1],c=m[2],d=m[3],e=m[4],f=m[5],g=m[6],h=m[7],i=m[8];
  double A=e*i-f*h, B=f*g-d*i, C=d*h-e*g, det=a*A+b*B+c*C;
  if (!(fabs(det)>1e-14)) return 0;
  double r[9]={A,c*h-b*i,b*f-c*e,B,a*i-c*g,c*d-a*f,C,b*g-a*h,a*e-b*d};
  for (int k=0;k<9;k++) o[k]=r[k]/det;
  return 1;
}
static inline double dot3(const double *a, const double *b) { return a[0]*b[0]+a[1]*b[1]+a[2]*b[2]; }
static inline void cross3(const double *a, const double *b, double *o) {
  double r[3]={a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]}; memcpy(o,r,sizeof r);
}
static inline void app(const double *H, double x, double y, double *u, double *v) {
  double w=H[6]*x+H[7]*y+H[8]; *u=(H[0]*x+H[1]*y+H[2])/w; *v=(H[3]*x+H[4]*y+H[5])/w;
}
/* lens: straightened <-> as seen, both in half frame widths about the picture centre */
static inline double bend(double k, double r2) { double q=1-4*k*r2; return 2/(1+sqrt(q>0?q:0)); }
static inline double unbend(double k, double r2) { return 1/(1+k*r2); }
#endif
