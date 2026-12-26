// Calls the public macOS SDK does not declare. Everything here is resolved
// against the system frameworks at link time.
#ifndef SPOTLIGHT_PRIVATE_H
#define SPOTLIGHT_PRIVATE_H

#include <ApplicationServices/ApplicationServices.h>
#include <IOKit/hidsystem/IOHIDEventSystemClient.h>
#include <IOKit/hidsystem/IOHIDServiceClient.h>

CF_ASSUME_NONNULL_BEGIN

// MARK: Window server

typedef int CGSConnectionID;

CGSConnectionID CGSMainConnectionID(void);

/// One dictionary per display: "Display Identifier", "Current Space" and
/// "Spaces", each Space carrying "id64" and "type" (4 is a full-screen Space).
CFArrayRef _Nullable CGSCopyManagedDisplaySpaces(CGSConnectionID cid) CF_RETURNS_RETAINED;

/// The Space ids the given windows sit on. Mask 0x7 asks for every kind.
CFArrayRef _Nullable CGSCopySpacesForWindows(CGSConnectionID cid, int mask, CFArrayRef windowIDs) CF_RETURNS_RETAINED;

/// Images of windows wherever they are: another Space, minimized, covered.
CFArrayRef _Nullable CGSHWCaptureWindowList(CGSConnectionID cid, uint32_t *windowList, uint32_t count, uint32_t options) CF_RETURNS_RETAINED;

/// A window's picture, the way `screencapture -l` takes it. The SDK marks it
/// unavailable in favour of ScreenCaptureKit, which cannot be called
/// synchronously; the function itself is still there.
CGImageRef _Nullable SPWindowListCreateImage(CGRect bounds, CGWindowListOption list, CGWindowID window, CGWindowImageOption image) CF_RETURNS_RETAINED __asm("_CGWindowListCreateImage");

/// Lets a background app set the cursor.
CGError CGSSetConnectionProperty(CGSConnectionID cid, CGSConnectionID target, CFStringRef key, CFTypeRef _Nullable value);

// MARK: System keyboard shortcuts ("symbolic hot keys")

CGError CGSSetSymbolicHotKeyEnabled(int hotKey, bool enabled);
bool CGSIsSymbolicHotKeyEnabled(int hotKey);
CGError CGSGetSymbolicHotKeyValue(int hotKey, uint32_t *keyEquivalent, uint32_t *keyCode, uint32_t *modifiers);

// MARK: Bringing a window to the front

CGError _SLPSSetFrontProcessWithOptions(ProcessSerialNumber *psn, uint32_t windowID, uint32_t mode);
CGError SLPSPostEventRecordTo(ProcessSerialNumber *psn, uint8_t *bytes);
OSStatus SPGetProcessForPID(pid_t pid, ProcessSerialNumber *psn) __asm("_GetProcessForPID");

// MARK: Accessibility

AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *windowID);
AXUIElementRef _Nullable _AXUIElementCreateWithRemoteToken(CFDataRef token) CF_RETURNS_RETAINED;

// MARK: Input events

/// The hardware event a real input event carries. Apps read some of their
/// scrolling from it, so a changed scroll has to be changed here as well.
CFTypeRef _Nullable SPEventCopyHIDEvent(CGEventRef event) CF_RETURNS_RETAINED __asm("_CGEventCopyIOHIDEvent");
uint32_t SPHIDEventGetType(CFTypeRef event) __asm("_IOHIDEventGetType");
double SPHIDEventGetFloatValue(CFTypeRef event, uint32_t field) __asm("_IOHIDEventGetFloatValue");
void SPHIDEventSetFloatValue(CFTypeRef event, uint32_t field, double value) __asm("_IOHIDEventSetFloatValue");
/// The registry id of the device service the event came from.
uint64_t SPHIDEventGetSenderID(CFTypeRef event) __asm("_IOHIDEventGetSenderID");

// MARK: Dock

bool CoreDockGetAutoHideEnabled(void);
void CoreDockSetAutoHideEnabled(bool enabled);

// MARK: Dictionaries, with the structure of their entries

/// The dictionaries switched on in Dictionary's settings, in their order there.
CFArrayRef _Nullable DCSGetActiveDictionaries(void);
CFStringRef _Nullable DCSDictionaryGetName(CFTypeRef dictionary);
CFStringRef _Nullable DCSDictionaryGetIdentifier(CFTypeRef dictionary);
/// For each language its words are in, the one they are explained in: `DCSDictionaryIndexLanguage`, `DCSDictionaryDescriptionLanguage`.
CFArrayRef _Nullable DCSDictionaryGetLanguages(CFTypeRef dictionary);
CFArrayRef _Nullable DCSCopyRecordsForSearchString(CFTypeRef dictionary, CFStringRef text, const void *_Nullable method, const void *_Nullable limit) CF_RETURNS_RETAINED;
/// Style 0 is the entry as XML.
CFStringRef _Nullable DCSRecordCopyData(CFTypeRef record, long style) CF_RETURNS_RETAINED;

CF_ASSUME_NONNULL_END

#endif
