/* Finds the marks drawn on a screen in a gun camera's picture. Not part of the interface.
 *
 * How it works
 *   1. Spots. Boxes and targets are a small square in a bigger one, so their middle is darker or lighter than everything
 *      round it, however dark or pale the page is. Codes are found by the outline of their dark square, and then read.
 *   2. Which is which. A code says so itself. For the others, any two spots could be any two marks: with the camera's focal
 *      length known, two give a view of the whole screen, and that says where the rest should be.
 *   3. Proof. Every mark is looked at where the view puts it: how much of the light there does a mark explain, with the lens,
 *      the blur and the gun's own movement counted in? That also gives its middle to a tenth of a pixel, and so a better view.
 *   4. Following. The view carries on turning as it did, and only step 3 is needed. */
#ifndef FINDER_H
#define FINDER_H
#include "marks.h"

/* What's drawn on one screen. Sizes and places are in half screen widths from its middle. */
typedef struct {
  int n; double aspect, s, core[2];                                    /* s: half a mark's size. core: how much of that its middle takes up, for light middles and dark ones */
  double x[MARK_MAX_PLACES], y[MARK_MAX_PLACES]; uint8_t dark[MARK_MAX_PLACES];
  uint16_t cells[MARK_MAX_PLACES];                                     /* codes: a bit for each of the 4 x 4 cells that is white */
} Plan;
void plan_make_scaled(MarkStyle, int screen, double aspect, double scale, Plan *);
void plan_make(MarkStyle, int screen, double aspect, Plan *);

/* How the camera sees a screen: how it's turned, where it is (half screen widths from the middle, -z in front), what's left
 * of the projector's keystone, how far white spreads, in pixels, and how soft edges look: 0 is sharp, 2 is out of focus. */
typedef struct { double R[9], C[3], k[2], bloom; int focus; } View;
void view_H(const View *, double *H);                                  /* as a 3 x 3 from the screen to the straightened picture */
int view_from_H(const double *H, View *);

/* A screen that was seen. in: how many marks should be in the picture, seen: how many are. sure: how much likelier the picture
 * is with the screen there than without, as a logarithm. which: how much likelier that these are its own marks than others like them. */
typedef struct { View v; int in, seen; double sure, which; } Sight;
#define SURELY 9.0       /* evidence that settles it from one picture: four marks where they belong and none missing */
#define MAYBE 4.0        /* enough to go on following */

/* Where a screen's marks were in the last pictures. Zeroed: nowhere. Start one from a Sight with track_start. known: it's certain
 * to be this screen, so its aim can be used. Until then it's followed quietly, in case the next pictures settle it. */
typedef struct { View v, was; double t, tw, seen, trust, which; int run, known, pictures; } Track;
static inline void track_start(Track *t, const Sight *s, double time) { *t=(Track){.v=s->v,.t=time,.seen=time,.trust=s->sure,.which=s->which,.run=1,.known=s->sure>=SURELY}; }

typedef struct Finder Finder;
Finder *finder_create(int w, int h);
void finder_destroy(Finder *);
/* A new camera picture, taken at `time`. shutter: for how long it was open, both in seconds. 0 is not known. */
void finder_see(Finder *, const uint8_t *luma, double lens_k1, double shutter, double time);
/* Looks for every screen in the whole picture, in one go. A Sight with nothing seen means it isn't there. */
void finder_find(Finder *, MarkStyle, const Plan *, int screens, Sight *);
/* Looks for screen `number` where it should be by now: 1 if its marks are there, 0 if not, and -1 if they're another screen's. */
int finder_follow(Finder *, const Plan *, int screens, int number, Track *, double time, Sight *);
#endif
