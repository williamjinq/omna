#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Events from the Karabiner virtual HID device service.
typedef enum {
    BVHIDEventConnected = 0,
    BVHIDEventConnectFailed = 1,
    BVHIDEventClosed = 2,
    BVHIDEventError = 3,
    BVHIDEventDriverActivated = 4,      // value: 0/1
    BVHIDEventDriverConnected = 5,      // value: 0/1
    BVHIDEventDriverVersionMismatched = 6, // value: 0/1
    BVHIDEventKeyboardReady = 7,        // value: 0/1
    BVHIDEventWarning = 8,
} BVHIDEvent;

typedef void (*BVHIDCallback)(BVHIDEvent event, int value, const char *_Nullable message, void *_Nullable context);

/// Connects to the daemon's socket (root only) and creates the virtual keyboard
/// once connected. Callbacks arrive on the client's own dispatcher thread.
void bvhid_start(BVHIDCallback _Nonnull callback, void *_Nullable context);
void bvhid_stop(void);

/// Full report state: every key currently down on that page.
void bvhid_post_keyboard(uint8_t modifiers, const uint16_t *_Nullable keys, int count);
void bvhid_post_consumer(const uint16_t *_Nullable keys, int count);
void bvhid_post_apple_vendor_keyboard(const uint16_t *_Nullable keys, int count);
void bvhid_post_apple_vendor_top_case(const uint16_t *_Nullable keys, int count);
void bvhid_post_generic_desktop(const uint16_t *_Nullable keys, int count);
/// Releases everything on the virtual keyboard.
void bvhid_reset(void);

/// The protocol version these headers speak.
int bvhid_client_protocol_version(void);

#ifdef __cplusplus
}
#endif
