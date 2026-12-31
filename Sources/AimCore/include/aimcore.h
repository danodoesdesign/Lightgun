/* AimCore: works out which point of the screen a gun camera is looking at. It goes by small marks
 * drawn on the screen, if there are any, and by matching the camera picture to the picture the Mac
 * is showing. The lit edge of the screen counts as part of the pattern, so plain pages work too.
 * No border needed. Plain C99, no dependencies, so Swift can import it as a package target. */
#ifndef AIMCORE_H
#define AIMCORE_H
#include "marks.h"
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct AimEye AimEye;          /* one gun's camera picture, made ready once for every screen */
typedef struct AimTracker AimTracker;  /* follows one screen */

typedef enum {
  AIM_LOST = 0,      /* no trustworthy match */
  AIM_ACQUIRED = 1,  /* found from scratch this frame */
  AIM_TRACKING = 2   /* followed from the last frame */
} AimState;

/* How hard to look for a screen that isn't where it was in the last picture. */
typedef enum {
  AIM_FOLLOW = 0,    /* not at all */
  AIM_FIND = 1,      /* for its marks, in the whole picture. All screens share one look, a few milliseconds */
  AIM_SEARCH = 2     /* and for what it shows, which can take as long as a camera picture lasts */
} AimEffort;

typedef struct {
  AimState state;
  int trusted;          /* move the pointer only when this is 1 */
  double x, y;          /* aim, 0..1 across the screen; outside 0..1 = off screen */
  double score;         /* match quality, 0..1 */
  double plain;         /* how well the picture matches without the marks, so how good it would be if they weren't there */
  int marks;            /* how many of the screen's marks were seen */
  int named;            /* 1 if they were clear enough to say that it's this screen, and not another that shows the same */
  double corners[8];    /* screen corners in camera pixels: TL, TR, BR, BL */
  int points;           /* picture points behind the final fit, 0 if it went by the marks */
  double screen_time;   /* time stamp of the screen picture that matched best */
} AimResult;

/* lens_k1: one-parameter division model, radius in half frame widths. */
AimEye *eye_create(int cam_w, int cam_h, double lens_k1);
void eye_destroy(AimEye *);
void eye_set_lens(AimEye *, double lens_k1);
/* How long the camera takes in light for each picture, in seconds: a moving gun smears it that much. 0 if not known. */
void eye_set_shutter(AimEye *, double seconds);
/* The marks on the screens, and the shape of each, height over width. A screen's place in the list is its number. */
void eye_set_marks_scaled(AimEye *, MarkStyle, const double *aspects, int screens, double scale);
void eye_set_marks(AimEye *, MarkStyle, const double *aspects, int screens);
/* One camera frame (8-bit brightness). */
void eye_see(AimEye *, const uint8_t *luma, int stride, int upside_down, double time);
/* How many of a screen's marks were found, if this picture has been looked through for them. */
int eye_marks(const AimEye *, int number);

/* screen_w/h: size of the screen picture you push, any aspect (640 wide works well). */
AimTracker *aim_create(int screen_w, int screen_h);
void aim_destroy(AimTracker *);
/* Where the barrel points, as an offset from the picture centre, in fractions of the frame. */
void aim_set_bore(AimTracker *, double dx, double dy);
/* Where a point of the screen (0..1) sat in the last matched picture, in the same terms as aim_set_bore:
 * give the answer to aim_set_bore and that point is where the gun aims. Returns 0 if nothing is matched. */
int aim_locate(const AimTracker *, const AimEye *, double x, double y, double *dx, double *dy);
void aim_reset(AimTracker *);
/* Newest screen picture (8-bit brightness). Unchanged pictures cost almost nothing. */
void aim_push_screen(AimTracker *, const uint8_t *luma, int stride, double time);
/* Where the screen is in what the eye saw last. Once for each picture. `number` says which screen it is in eye_set_marks. */
AimResult aim_process(AimTracker *, AimEye *, int number, AimEffort);
#ifdef __cplusplus
}
#endif
#endif
