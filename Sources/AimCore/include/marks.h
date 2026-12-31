/* Small marks drawn on the screens for a gun's camera to find. The app draws exactly what marks_layout says. */
#ifndef MARKS_H
#define MARKS_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef enum { MARKS_NONE, MARKS_BOXES, MARKS_TARGETS, MARKS_CODES, MARKS_CORNERS, MARKS_EDGES } MarkStyle;
enum { MARK_SCREENS = 3, MARK_MAX_RECTS = 256, MARK_MAX_PLACES = 12 };

/* The rectangles to draw, in order, on a screen w x h pixels. `screen` says which display it is: 0, 1 or 2.
 * `out` has room for MARK_MAX_RECTS. Returns how many. */
typedef struct { int x, y, w, h, white; } MarkRect;
int marks_layout(MarkStyle, int screen, int w, int h, MarkRect *out);

/* Drawing and tracking share a scale, from 0.55 to 1.0 of normal width. */
int marks_layout_scaled(MarkStyle, int screen, int w, int h, double scale, MarkRect *out);

/* Where they are: middle and half size, in half screen widths from the screen's middle. */
typedef struct { double x, y, s; } MarkPlace;
int marks_places(MarkStyle, int screen, double aspect, MarkPlace *out);

#ifdef __cplusplus
}
#endif
#endif
