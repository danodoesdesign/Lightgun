#include "cameracontrol.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>
#include <stdlib.h>

struct CCCamera { IOUSBDeviceInterface650 **dev; int vc_interface, terminal, processor; };  /* processor: -1 if it has no gain control */
enum { SET_CUR = 0x01, GET_CUR = 0x81, GET_MAX = 0x83, AE_MODE = 0x02, EXPOSURE_ABSOLUTE = 0x04, GAIN = 0x04, AE_MANUAL = 1, AE_AUTO = 8 };

static CCStatus ask(CCCamera *c, int what, int unit, int selector, uint8_t *data, int length) {
  IOUSBDevRequestTO r = { .bmRequestType = what == SET_CUR ? 0x21 : 0xA1, .bRequest = (UInt8)what,
    .wValue = (UInt16)(selector << 8), .wIndex = (UInt16)(unit << 8 | c->vc_interface),
    .wLength = (UInt16)length, .pData = data, .noDataTimeout = 500, .completionTimeout = 500 };
  return (*c->dev)->DeviceRequestTO(c->dev, &r) == kIOReturnSuccess && (int)r.wLenDone == length ? CC_OK : CC_REFUSED;
}
static CCStatus request(CCCamera *c, int read, int selector, uint8_t *data, int length) { return ask(c, read ? GET_CUR : SET_CUR, c->terminal, selector, data, length); }

static io_service_t find(uint32_t location) {
  io_iterator_t all = 0;
  if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &all)) return 0;
  io_service_t s, hit = 0;
  while ((s = IOIteratorNext(all))) {
    CFTypeRef v = IORegistryEntryCreateCFProperty(s, CFSTR("locationID"), kCFAllocatorDefault, 0); int64_t n = -1;
    if (v) { if (CFGetTypeID(v) == CFNumberGetTypeID()) CFNumberGetValue(v, kCFNumberSInt64Type, &n); CFRelease(v); }
    if (!hit && (uint32_t)n == location && n != -1) hit = s; else IOObjectRelease(s);
  }
  IOObjectRelease(all); return hit;
}

/* Walk the configuration for the video control interface, its camera terminal and its picture processor. */
static int parse(CCCamera *c) {
  IOUSBConfigurationDescriptorPtr cfg; c->vc_interface = c->terminal = c->processor = -1;
  if ((*c->dev)->GetConfigurationDescriptorPtr(c->dev, 0, &cfg) || !cfg) return 0;
  const uint8_t *p = (const uint8_t *)cfg, *end = p + USBToHostWord(cfg->wTotalLength); int video_control = 0;
  for (; p + 2 <= end && p[0] >= 2 && p + p[0] <= end; p += p[0]) {
    if (p[1] == 0x04 && p[0] >= 9) { video_control = p[5] == 14 && p[6] == 1; if (video_control) c->vc_interface = p[2]; }
    else if (p[1] == 0x24 && video_control && p[0] >= 8 && p[2] == 0x02 && (p[4] | p[5] << 8) == 0x0201) c->terminal = p[3];
    else if (p[1] == 0x24 && video_control && p[0] >= 10 && p[2] == 0x05 && p[7] >= 2 && p[9] & 0x02) c->processor = p[3];
  }
  return c->vc_interface >= 0 && c->terminal >= 0;
}

CCStatus cc_open(uint32_t location, CCCamera **out) {
  *out = NULL; io_service_t s = find(location); if (!s) return CC_NOT_FOUND;
  IOCFPlugInInterface **plug = NULL; SInt32 score = 0;
  IOReturn kr = IOCreatePlugInInterfaceForService(s, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &score);
  IOObjectRelease(s); if (kr || !plug) return CC_NO_ACCESS;
  CCCamera *c = calloc(1, sizeof *c);
  if (c) (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID650), (LPVOID *)&c->dev);
  IODestroyPlugInInterface(plug);
  if (!c || !c->dev) { free(c); return CC_NO_ACCESS; }
  if (!parse(c)) { cc_close(c); return CC_NOT_A_CAMERA; }
  *out = c; return CC_OK;
}
CCStatus cc_set_exposure(CCCamera *c, int v) {
  uint8_t mode = AE_MANUAL, b[4] = { (uint8_t)v, (uint8_t)(v >> 8), (uint8_t)(v >> 16), (uint8_t)(v >> 24) };
  CCStatus s = request(c, 0, AE_MODE, &mode, 1); return s ? s : request(c, 0, EXPOSURE_ABSOLUTE, b, 4);
}
CCStatus cc_auto_exposure(CCCamera *c) { uint8_t mode = AE_AUTO; return request(c, 0, AE_MODE, &mode, 1); }
CCStatus cc_get_exposure(CCCamera *c, int *v, int *manual) {
  uint8_t mode = 0, b[4] = {0}; CCStatus s = request(c, 1, AE_MODE, &mode, 1); if (s || (s = request(c, 1, EXPOSURE_ABSOLUTE, b, 4))) return s;
  *manual = mode == AE_MANUAL; *v = b[0] | b[1] << 8 | b[2] << 16 | b[3] << 24; return CC_OK;
}
CCStatus cc_get_gain(CCCamera *c, int *gain, int *most) {
  uint8_t now[2] = {0}, top[2] = {0}; if (c->processor < 0) return CC_REFUSED;
  CCStatus s = ask(c, GET_CUR, c->processor, GAIN, now, 2); if (s || (s = ask(c, GET_MAX, c->processor, GAIN, top, 2))) return s;
  *gain = now[0] | now[1] << 8; *most = top[0] | top[1] << 8; return CC_OK;
}
void cc_close(CCCamera *c) { if (!c) return; if (c->dev) (*c->dev)->Release(c->dev); free(c); }
