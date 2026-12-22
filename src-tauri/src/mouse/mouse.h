#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>

// All input processing is serialized on the main run loop. Ignore our own synthetic events.
#define DKMouseTag 0x444B4D53
void DKMouseReport(NSString *message, BOOL error);
void DKMousePerform(NSDictionary *rule, CGPoint origin);
void DKMouseSimulate(NSDictionary *rule, CGPoint origin, CGPoint delta, BOOL ended);
BOOL DKMouseScroll(CGEventRef event, NSDictionary *wheel, NSString *app);
void DKMouseStopScroll(void);
void DKMouseTrack(CGEventRef event, NSDictionary *tracking);
void DKMouseResetTracking(void);
NSArray *DKMouseDevices(void);
void DKMouseStartDevices(void);
void DKMouseStopDevices(void);
NSString *DKMouseDevice(CGEventRef event);
void DKMouseInput(NSString *device, NSInteger raw, BOOL pressed);
CGFloat DKMouseDistance(NSArray *a, NSArray *b);
void DKMouseTrail(NSArray *path, NSDictionary *drawing);
void DKMouseHint(NSString *title, CGPoint origin, NSDictionary *drawing);
void DKMouseClearTrail(void);
void DKMouseClearOverlay(void);

// A matching down owns the corresponding up, including for a secondary chord.
BOOL DKMouseButton(CGEventTapProxy proxy, CGEventRef event, NSInteger raw, NSInteger button, BOOL down, NSString *app, NSDictionary *config);
BOOL DKMouseMove(CGEventTapProxy proxy, CGEventRef event);
BOOL DKMouseWheelGesture(CGEventRef event, NSInteger direction, NSString *app, NSDictionary *config);
NSDictionary *DKMouseExport(NSArray *rules, BOOL drag);
void DKMouseCancel(void);
void DKMouseStopActions(void);
