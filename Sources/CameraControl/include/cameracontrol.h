/* CameraControl: sets the exposure of one USB camera, found by where it is plugged in.
 * Plain control requests on the default pipe. Nothing is opened or taken over, so it works
 * while macOS is streaming from the camera. Follows sindenrs-macos (MIT). See NOTICE. */
#ifndef CAMERACONTROL_H
#define CAMERACONTROL_H
#include <stdint.h>
typedef struct CCCamera CCCamera;
typedef enum { CC_OK = 0, CC_NOT_FOUND, CC_NO_ACCESS, CC_NOT_A_CAMERA, CC_REFUSED } CCStatus;
CCStatus cc_open(uint32_t location, CCCamera **out);
CCStatus cc_set_exposure(CCCamera *, int tenths_of_ms);   /* manual exposure, in 0.1 ms */
CCStatus cc_get_exposure(CCCamera *, int *tenths_of_ms, int *is_manual);
CCStatus cc_auto_exposure(CCCamera *);
CCStatus cc_get_gain(CCCamera *, int *gain, int *most);  /* how much it boosts its pictures. Not every camera says */
void cc_close(CCCamera *);
#endif
