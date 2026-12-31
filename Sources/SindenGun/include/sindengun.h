/* SindenGun: talks to one Sinden Lightgun over its USB serial port. Plain C, POSIX only.
 * The wire format follows the MIT licensed project schlarpc/sindenrs; see NOTICE. */
#ifndef SINDENGUN_H
#define SINDENGUN_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

/* Order is the gun's own slot order. */
typedef enum { SG_TRIGGER, SG_FRONT_LEFT, SG_REAR_LEFT, SG_FRONT_RIGHT, SG_REAR_RIGHT,
               SG_UP, SG_DOWN, SG_LEFT, SG_RIGHT, SG_PUMP, SG_BUTTONS } SGButton;

/* What the gun itself sends for a button: 0 nothing, or one of these, or a printable ASCII
 * character, or an Arduino key code (return 176, escape 177, tab 179, arrows 215 to 218,
 * F1 to F12 194 to 205). 1 to 20 are joystick buttons. */
enum { SG_NOTHING = 0, SG_MOUSE_LEFT = 255, SG_MOUSE_MIDDLE = 254, SG_MOUSE_RIGHT = 253 };
/* One modifier per button. More than one needs the app to press the shortcut instead. */
enum { SG_MOD_NONE = 0, SG_MOD_CONTROL = 0x80, SG_MOD_SHIFT = 0x81, SG_MOD_OPTION = 0x82, SG_MOD_COMMAND = 0x83 };

typedef struct { uint8_t action, modifier; int kick; } SGMapping;
typedef struct {
  SGMapping button[SG_BUTTONS];
  int kick_enabled;       /* master switch */
  int kick_strength;      /* 0..100 */
  int kick_repeat;        /* keep kicking while the trigger is held */
  int joystick;           /* positions go to joystick axes, so the pointer is left alone (firmware 1.9 on) */
} SGConfig;

typedef enum { SG_OK = 0, SG_ERR_OPEN, SG_ERR_IO, SG_ERR_TIMEOUT, SG_ERR_NOT_READING, SG_ERR_NOT_A_GUN, SG_ERR_REFUSED, SG_ERR_NO_KEYS } SGStatus;
typedef struct SGGun SGGun;
typedef struct { int down[SG_BUTTONS]; int changed; } SGButtons;

/* The two fixed handshake phrases every Sinden driver uses. Not kept in this file: load them
 * from the MIT source named in NOTICE. */
void sg_set_phrases(const uint8_t *gun, size_t gun_len, const uint8_t *host, size_t host_len);
SGConfig sg_default_config(void);

SGStatus sg_open(const char *path, SGGun **out);          /* /dev/cu.usbmodem..., never tty */
SGStatus sg_open_fd(int fd, SGGun **out);
SGStatus sg_handshake(SGGun *);
SGStatus sg_firmware(SGGun *, int *major, int *minor);
SGStatus sg_unique_id(SGGun *, char out[65]);              /* tells two identical guns apart */
SGStatus sg_bore(SGGun *, double *x_percent, double *y_percent);
SGStatus sg_configure(SGGun *, const SGConfig *);
SGStatus sg_start(SGGun *);
SGStatus sg_position(SGGun *, double x, double y);         /* 0..1; send every frame */
SGStatus sg_kick(SGGun *, double now);                     /* one kick; ignored if too soon */
int sg_poll(SGGun *, SGButtons *out);                      /* 1 when buttons changed; never blocks */
void sg_set_slots(SGGun *, const uint8_t bits[SG_BUTTONS]);/* if a gun reports its buttons in another order */
/* Changes what the trigger does while the gun runs. Call with step 0 to SG_SWAP_STEPS-1, one step
 * per position sent, so the gun is never sent a burst. */
enum { SG_SWAP_STEPS = 5 };
SGStatus sg_swap_trigger(SGGun *, int step, const SGMapping *trigger, int pump_kick);
void sg_raw_buttons(const SGGun *, uint8_t *first, uint8_t *second); /* the gun's own bits, for sg_set_slots */
void sg_kick_off(SGGun *);                                 /* call before quitting: the gun remembers */
void sg_close(SGGun *);
#ifdef __cplusplus
}
#endif
#endif
