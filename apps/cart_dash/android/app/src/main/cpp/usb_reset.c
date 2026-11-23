// USBDEVFS_RESET on a device the app already has open (UsbChannel.kt).
//
// Android has no public API for a USB port reset. The ioctl runs on the
// usbfs file descriptor of the app's own UsbDeviceConnection: the device
// is reset on its hub port and re-enumerates in place (same address); its
// firmware keeps running. Used to bring back the relay box's USB console
// after a bus suspend leaves it unmounted (BM2 on TinyUSB; K706,
// 2026-11-22), without a power cycle.
#include <errno.h>
#include <jni.h>
#include <linux/usbdevice_fs.h>
#include <sys/ioctl.h>

JNIEXPORT jint JNICALL
Java_com_ril3y_cartdash_cart_1dash_UsbReset_reset(JNIEnv *env, jclass cls,
                                                  jint fd) {
  (void)env;
  (void)cls;
  return ioctl(fd, USBDEVFS_RESET, 0) < 0 ? -errno : 0;
}
