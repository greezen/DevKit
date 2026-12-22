#import <Foundation/Foundation.h>

@class NSWindow;
NSWindow *DKClipPanelWindow(void);
void DKClipDismissPanel(BOOL restoreFocus);
void DKClipPanelClosed(void);
BOOL DKClipSharing(void);

NSInteger DKClipCount(void);
void DKClipWatchSource(BOOL active);
NSDictionary *DKClipRead(NSArray<NSString *> *excluded, BOOL allowRemote);
NSInteger DKClipWrite(NSDictionary *record, NSString *format, BOOL newline);
NSArray<NSDictionary *> *DKClipLoad(NSString *directory, NSString **error);
BOOL DKClipSave(NSString *directory, NSDictionary *record, NSString **error);
BOOL DKClipDelete(NSString *directory, NSString *identifier, NSString **error);
NSString *DKClipRecognize(NSString *png, NSString *mode, NSString **error);
BOOL DKClipShare(NSDictionary *record, NSString **error);
void DKClipObserveApps(void);
void DKClipStopObserving(void);
NSString *DKClipTargetName(void);
int DKClipTargetPID(void);
BOOL DKClipPasteAccess(BOOL prompt);
BOOL DKClipPaste(int expectedPID, NSInteger expectedChange, NSString **error);
BOOL DKClipSetHotkeys(NSDictionary *hotkeys, NSString **error);
void DKClipShortcut(NSString *action);
void DKClipNotify(void);
dispatch_queue_t DKClipQueue(void);

@interface DKClipEngine : NSObject
@property(nonatomic, readonly) BOOL enabled;
- (instancetype)initWithDirectory:(NSString *)directory;
- (void)start;
- (void)poll;
- (NSDictionary *)handle:(NSDictionary *)request error:(NSString **)error;
@end
