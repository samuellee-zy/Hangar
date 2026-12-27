// Objective-C is the narrow boundary between the Swift host and CEF's C++
// interfaces.
#import "Filters.h"
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN
#ifdef __cplusplus
extern "C" {
#endif
void HGPrepareApplication(void);
BOOL HGStartChromium(NSString *profileRoot);
void HGPollEndpoint(NSString *storeID, NSString *url, void (^reply)(int,NSData *));
void HGConfigureSpelling(NSArray<NSString *> *languages);
void HGConfigureProxy(NSString *mode, NSString *host, NSInteger port);
BOOL HGUsesSystemProxy(void);
NSString * _Nullable HGCaptureSite(NSString *url);
void HGResetCapturePermissions(NSString *storeID, NSString *site, void (^reply)(BOOL));
void HGClearAccountCache(NSString *storeID);
void HGStopChromium(void (^finished)(void));

#ifdef __cplusplus
}
#endif

@interface HGChromiumView : NSView
@property(nonatomic, copy, nullable) BOOL (^allowNavigation)
    (NSString *source, NSString *url, NSString *method, BOOL subframe, BOOL newTab,
     BOOL popup, BOOL gesture, BOOL redirect, BOOL activated);
@property(nonatomic, copy, nullable) NSString * _Nullable (^huddleKey)(NSString *url, BOOL conversation);
@property(nonatomic, copy, nullable) BOOL (^teamsOrigin)(NSString *url);
@property(nonatomic, copy, nullable) BOOL (^routeTeamsInvite)(NSString *url, NSWindow * _Nullable source);
@property(nonatomic, copy, nullable) NSString * _Nullable (^signInForLanding)(NSString *url);
@property(nonatomic, copy, nullable) BOOL (^allowMediaPrompt)(NSString *origin);
@property(nonatomic, copy, nullable) BOOL (^suppressAlert)(NSString *origin, NSString *message);
@property(nonatomic, copy, nullable) BOOL (^canOpenWebLink)(NSString *url);
@property(nonatomic, copy, nullable) void (^openWebLink)(NSString *url);
@property(nonatomic, copy, nullable) void (^addressChanged)(NSString *url);
@property(nonatomic, copy, nullable) void (^loadingChanged)(BOOL loading, BOOL canGoBack);
@property(nonatomic, copy, nullable) void (^documentStarted)(void);
// HTTP status (>0) or Chromium network error (<0), main document only.
@property(nonatomic, copy, nullable) void (^documentResult)(NSInteger code, NSString *url);
@property(nonatomic, copy, nullable) void (^rendererStopped)(void);
@property(nonatomic, readonly) BOOL canGoBack;
@property(nonatomic, readonly) BOOL mainBrowserReady;
@property(nonatomic, copy, nullable) void (^loadFailed)(NSString *explanation);
@property(nonatomic, copy, nullable) BOOL (^acceptsPaneFocus)(void);
@property(nonatomic, copy, nullable) void (^gotFocus)(void);
@property(nonatomic, copy, nullable) void (^findResult)(NSInteger ordinal, NSInteger count);
@property(nonatomic, copy, nullable) NSString * _Nullable (^downloadDestination)(NSUInteger identifier, NSString *name);
@property(nonatomic, copy, nullable) void (^receivedIcon)(NSData *png);
@property(nonatomic, copy, nullable) void (^downloadChanged)(NSUInteger identifier, NSString *path, int64_t received, int64_t total, NSString *state);
@property(nonatomic, readonly) BOOL downloading;
@property(nonatomic, readonly) BOOL hasCallWindow;
- (BOOL)raiseCallWindow;
- (BOOL)raiseBrowser:(int)identifier;
- (void)focusBrowser;
- (void)printPage;
- (void)showDeveloperTools;
- (void)stopFinding;
@property(nonatomic, copy, nullable) BOOL (^trustedOrigin)(NSString *url);
@property(nonatomic, copy, nullable) BOOL (^workspaceSignIn)(NSString *source, NSString *destination, NSString *method);
@property(nonatomic, copy, nullable) BOOL (^oktaOrigin)(NSString *site);
// Nil link is the browser's separate loopback permission prompt.
@property(nonatomic, copy, nullable) void (^verifyRequest)
    (NSString *site, NSString * _Nullable link, int browser, NSWindow * _Nullable window,
     BOOL (^current)(void), void (^reply)(BOOL));
@property(nonatomic, copy, nullable) void (^dismissVerification)(int browser);
@property(nonatomic, readonly, nullable) NSString *oktaSite;
@property(nonatomic, readonly) BOOL fastPassBlocked;
- (BOOL)resetFastPass;
@property(nonatomic, copy, nullable) BOOL (^serviceOrigin)(NSString *url);
@property(nonatomic, copy, nullable) NSString *pushScript;
@property(nonatomic) BOOL enablesPush;
@property(nonatomic, copy, nullable) void (^confirmSignIn)(NSString *host, NSWindow *window, void (^reply)(BOOL));
@property(nonatomic, copy, nullable) NSString *customCSS;
@property(nonatomic, copy, nullable) NSString *customJS;
@property(nonatomic, copy, nullable) NSString *inspectionLibrary;
@property(nonatomic, copy, nullable) NSString *inspectionScript;
@property(nonatomic, copy, nullable) void (^xVideoResponse)(NSData *data);
@property(nonatomic, copy, nullable) void (^playXVideo)(NSDictionary<NSString *, NSString *> *request);
- (void)pollDocuments;
// An unload ticket is valid for one main document only. Zero means unavailable.
- (NSUInteger)beginUnloadInspection;
// -1 means blocked or stale, 0 pending, 1 complete and safe.
- (NSInteger)unloadInspectionStatus:(NSUInteger)ticket interruptedMain:(BOOL)interrupted;
- (NSArray<NSDictionary *> *)documentStates;
- (BOOL)performDocumentAction:(NSString *)script browser:(int)identifier;
@property(nonatomic) BOOL playbackMuted;
@property(nonatomic) BOOL blocking;
@property(nonatomic, strong, nullable) HGFilterRules *filterRules;
@property(nonatomic) BOOL allowsBlankPopups;
@property(nonatomic) BOOL remembersCapturePermissions;
@property(nonatomic) double pageZoom;
@property(nonatomic, readonly) BOOL capturing;
@property(nonatomic, readonly) BOOL playing;
@property(nonatomic, readonly) BOOL hasPopup;
- (BOOL)openURL:(NSString *)url storeID:(NSString *)identifier;
- (BOOL)openMuseURL:(NSString *)url;
- (void)closePage;
- (BOOL)openCallWindow;
- (BOOL)openTeamsInvite:(NSString *)url;
- (BOOL)navigate:(NSString *)url;
- (NSDictionary<NSString *, NSNumber *> *)diagnostics;
- (void)stopLoading;
- (void)reload;
- (void)reloadIgnoringCache;
- (void)goBack;
- (void)goForward;
- (void)findText:(NSString *)query;
@end
NS_ASSUME_NONNULL_END
