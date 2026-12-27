#import "Chromium.h"
#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_client.h"
#include "include/cef_response_filter.h"
#include "include/cef_urlrequest.h"
#include "include/cef_devtools_message_observer.h"
#include "include/wrapper/cef_library_loader.h"
#include <atomic>
#include <cmath>
#include <crt_externs.h>
#include <list>
#include <map>
#include <optional>
#import <AVFoundation/AVFoundation.h>
#include <set>

@interface HGApplication : NSApplication <CefAppProtocol>
@property(nonatomic, assign, getter=isHandlingSendEvent) BOOL handlingSendEvent;
@end
@implementation HGApplication
- (void)sendEvent:(NSEvent *)event {
  CefScopedSendingEvent scope;
  bool focus = event.type == NSEventTypeLeftMouseDown;
  bool keyboardAction = event.type == NSEventTypeKeyUp &&
      (event.keyCode == 36 || event.keyCode == 49 || event.keyCode == 76);
  if ((focus || event.type == NSEventTypeLeftMouseUp || keyboardAction) &&
      event.window && !event.window.attachedSheet) {
    NSView *root = event.window.contentView;
    // hitTest: takes a point in the receiver's superview. The SwiftUI content
    // view can be flipped, so using its own coordinates can hit a page below a header.
    NSPoint location = keyboardAction ? NSZeroPoint : [root.superview convertPoint:event.locationInWindow fromView:nil];
    NSResponder *responder = event.window.firstResponder;
    NSView *initial = keyboardAction ? ([responder isKindOfClass:NSView.class] ? (NSView *)responder : nil)
                                     : [root hitTest:location];
    for (NSView *hit = initial; hit; hit = hit.superview) {
      if ([hit isKindOfClass:HGChromiumView.class]) {
        auto pane = (HGChromiumView *)hit;
        if (focus && pane.gotFocus) pane.gotFocus();
        if (!focus && pane.playXVideo) {
          // Read the isolated world's click result promptly instead of
          // waiting up to two seconds for the next workspace poll.
          __weak HGChromiumView *weakPane = pane;
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            HGChromiumView *view = weakPane;
            if (view.window.isKeyWindow && !view.window.attachedSheet) [view pollDocuments];
          });
        }
        break;
      }
    }
  }
  [super sendEvent:event];
}
@end
void HGPrepareApplication() { [HGApplication sharedApplication]; }

@interface HGChromiumView ()
- (void)attachBrowserView:(NSView *)browserView;
- (BOOL)openURL:(NSString *)url inStore:(NSString *)identifier;
@end

@interface HGFilterSlot : NSObject
@property(atomic, strong, nullable) HGFilterRules *rules;
@end
@implementation HGFilterSlot
@end

NSString *HGCaptureSite(NSString *url) {
  NSURLComponents *parts = [NSURLComponents componentsWithString:url];
  if (![parts.scheme.lowercaseString isEqual:@"https"] || !parts.host.length ||
      parts.user || parts.password) return nil;
  parts.scheme = @"https";
  parts.host = parts.host.lowercaseString;
  if (parts.port.integerValue == 443) parts.port = nil;
  parts.path = @"";
  parts.query = nil;
  parts.fragment = nil;
  return parts.URL.absoluteString;
}

namespace {
std::unique_ptr<CefScopedLibraryLoader> loader;
bool ready = false;
bool stopping = false;
bool pumping = false;
int pendingCreations = 0;
NSString *cacheRoot;
NSTimer *timer;
NSMutableArray<void (^)(void)> *waiting;
void (^onStop)(void);
std::map<int, CefRefPtr<CefBrowser>> browsers;
std::map<std::string, CefRefPtr<CefRequestContext>> contexts;

NSString *stringOf(const CefString &value) {
  return [NSString stringWithUTF8String:value.ToString().c_str()] ?: @"";
}

NSString *filterType(cef_resource_type_t type) {
  switch (type) {
  case RT_MAIN_FRAME:
  case RT_NAVIGATION_PRELOAD_MAIN_FRAME:
    return @"main_frame";
  case RT_SUB_FRAME:
  case RT_NAVIGATION_PRELOAD_SUB_FRAME:
    return @"sub_frame";
  case RT_STYLESHEET:
    return @"stylesheet";
  case RT_SCRIPT:
  case RT_WORKER:
  case RT_SHARED_WORKER:
  case RT_SERVICE_WORKER:
    return @"script";
  case RT_FAVICON:
  case RT_IMAGE:
    return @"image";
  case RT_FONT_RESOURCE:
    return @"font";
  case RT_OBJECT:
  case RT_PLUGIN_RESOURCE:
    return @"object";
  case RT_MEDIA:
    return @"media";
  case RT_XHR:
    return @"xmlhttprequest";
  case RT_PING:
    return @"ping";
  case RT_CSP_REPORT:
    return @"csp_report";
  default:
    return @"other";
  }
}

std::map<int,CefRefPtr<CefURLRequest>> endpoints;
int nextEndpoint = 0;
CefRefPtr<CefValue> spellLanguages;
CefRefPtr<CefValue> proxyPreference;
void setProxy(CefRefPtr<CefRequestContext> context) {
  if (spellLanguages) {CefString error; context->SetPreference("spellcheck.dictionaries",spellLanguages,error);}
  if (proxyPreference) {CefString error; context->SetPreference("proxy",proxyPreference,error);}
}
class ContextHandler final : public CefRequestContextHandler {
public:
  using ReadyAction = void (^)(CefRefPtr<CefRequestContext>);
  void whenReady(CefRefPtr<CefRequestContext> context, ReadyAction action) {
    if (initialized) action(context);
    else [actions addObject:[action copy]];
  }
  void OnRequestContextInitialized(CefRefPtr<CefRequestContext> context) override {
    setProxy(context);
    initialized = true;
    for (ReadyAction action in actions) action(context);
    [actions removeAllObjects];
  }
private:
  bool initialized = false;
  NSMutableArray *actions = [NSMutableArray array];
  IMPLEMENT_REFCOUNTING(ContextHandler);
};
CefRefPtr<CefRequestContext> accountContext(NSString *identifier) {
  auto &context=contexts[identifier.UTF8String];
  if (!context) {
    CefRequestContextSettings settings;
    CefString(&settings.cache_path)=[cacheRoot stringByAppendingPathComponent:identifier].UTF8String;
    settings.persist_session_cookies=true;
    context=CefRequestContext::CreateContext(settings,new ContextHandler());
  }
  return context;
}
void completeShutdown() {
  if (!stopping || !onStop || pendingCreations || !endpoints.empty() || !browsers.empty())
    return;
  CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
    if (!onStop || pendingCreations || !endpoints.empty() || !browsers.empty())
      return;
    [timer invalidate];
    timer = nil;
    contexts.clear();
    CefShutdown();
    loader.reset();
    auto complete = onStop;
    onStop = nil;
    complete();
  });
  CFRunLoopWakeUp(CFRunLoopGetMain());
}
// CEF's external pump needs a bounded fallback when native UI work does not
// schedule another task.
void scheduleWork(int64_t delay) {
  if (!loader || (stopping && browsers.empty() && endpoints.empty() && !pendingCreations))
    return;
  NSDate *due = [NSDate
      dateWithTimeIntervalSinceNow:std::clamp<int64_t>(delay, 0, NSApp.isActive || stopping ? 33 : 100) / 1000.0];
  if (timer && [timer.fireDate compare:due] != NSOrderedDescending)
    return;
  [timer invalidate];
  timer = [[NSTimer alloc] initWithFireDate:due
                                   interval:0
                                    repeats:NO
                                      block:^(NSTimer *) {
                                        timer = nil;
                                        if (!pumping && loader) {
                                          pumping = true;
                                          CefDoMessageLoopWork();
                                          pumping = false;
                                        }
                                        // CEF may still request an earlier tick for input or media.
                                        scheduleWork(NSApp.isActive || stopping ? 33 : 100);
                                      }];
  [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

#ifdef HANGAR_FIXTURE
// Only the local synthetic tenant is mapped directly to the test TLS server.
// Mark that one socket public to exercise Chromium's real loopback prompt.
std::string testIssuerAddress() {
  const char *port = getenv("HANGAR_WORKSPACE_TLS");
  if (!port || !getenv("HANGAR_WORKSPACE_FIXTURE") || !getenv("HANGAR_PUBLIC_CHECK")) return {};
  char *end = nullptr;
  long n = strtol(port, &end, 10);
  if (*end || n < 1024 || n > 65535) return {};
  return "127.0.0.1:" + std::to_string(n);
}
#endif

class Application final : public CefApp, public CefBrowserProcessHandler {
public:
#ifdef HANGAR_FIXTURE
  // Only disposable profiles can start this test target. Without a test
  // Keychain, macOS may deny the ad hoc app any persistent cookie storage.
  void OnBeforeCommandLineProcessing(const CefString &, CefRefPtr<CefCommandLine> command) override {
    command->AppendSwitch("use-mock-keychain");
    const auto endpoint = testIssuerAddress();
    if (!endpoint.empty()) {
      command->AppendSwitchWithValue("host-resolver-rules", "MAP fictional-organization.okta.com " + endpoint);
      command->AppendSwitchWithValue("ip-address-space-overrides", endpoint + "=public");
    }
  }
#endif
  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override {
    return this;
  }
  void OnContextInitialized() override {
    ready = true;
    NSArray *tasks = [waiting copy];
    [waiting removeAllObjects];
    for (void (^work)(void) in tasks)
      work();
  }
  void OnScheduleMessagePumpWork(int64_t delay) override {
    dispatch_async(dispatch_get_main_queue(), ^{
      scheduleWork(delay);
    });
  }

private:
  IMPLEMENT_REFCOUNTING(Application);
};

class FaviconCallback final : public CefDownloadImageCallback {
public:
  explicit FaviconCallback(HGChromiumView *owner) : owner_(owner) {}
  void OnDownloadImageFinished(const CefString &url, int status, CefRefPtr<CefImage> image) override {
    HGChromiumView *owner = owner_;
    if (!owner.receivedIcon || !owner.serviceOrigin || !owner.serviceOrigin(stringOf(url)) ||
        !image || status < 200 || status >= 300) return;
    int width = 0, height = 0;
    auto bytes = image->GetAsPNG(1.0f, true, width, height);
    if (!bytes || width <= 0 || height <= 0 || width > 256 || height > 256 || bytes->GetSize() > 131072) return;
    NSMutableData *png = [NSMutableData dataWithLength:bytes->GetSize()];
    if (bytes->GetData(png.mutableBytes, png.length, 0) == png.length) owner.receivedIcon(png);
  }
private:
  __weak HGChromiumView *owner_;
  IMPLEMENT_REFCOUNTING(FaviconCallback);
};

#include "MediaPermissions.inc"
#include "XVideo.inc"

// A provider can open a blank tab during a click, then assign the resolved file
// URL later. Tag that individual tab at creation; concurrent tabs and call
// popups still use the original pane's lifecycle, routing and permissions.
class ActivatedPopup final : public CefClient {
public:
  ActivatedPopup(CefRefPtr<CefClient> pane, NSString *source, bool tab, int issuer = 0, uint64_t document = 0)
      : source(source), tab(tab), issuer(issuer), document(document), pane_(pane) {}
  NSString *source;
  bool tab;
  int issuer;
  uint64_t document;
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return pane_->GetLifeSpanHandler(); }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return pane_->GetRequestHandler(); }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return pane_->GetDisplayHandler(); }
  CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return pane_->GetJSDialogHandler(); }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return pane_->GetLoadHandler(); }
  CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return pane_->GetContextMenuHandler(); }
  CefRefPtr<CefFocusHandler> GetFocusHandler() override { return pane_->GetFocusHandler(); }
  CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return pane_->GetDownloadHandler(); }
  CefRefPtr<CefFindHandler> GetFindHandler() override { return pane_->GetFindHandler(); }
  CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return pane_->GetPermissionHandler(); }
private:
  CefRefPtr<CefClient> pane_;
  IMPLEMENT_REFCOUNTING(ActivatedPopup);
};

class PaneClient final : public CefClient,
                         public CefLifeSpanHandler,
                         public CefRequestHandler,
                         public CefDisplayHandler,
                         public CefJSDialogHandler,
                         public CefLoadHandler,
                         public CefDownloadHandler,
                         public CefFindHandler,
                         public CefFocusHandler,
                         public CefPermissionHandler,
                         public CefContextMenuHandler,
                         public CefResourceRequestHandler,
                         public CefDevToolsMessageObserver {
public:
  explicit PaneClient(HGChromiumView *owner) : indexesVideos(owner.xVideoResponse != nil), owner_(owner) {
    filters.rules = owner.filterRules;
  }
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override {
    return this;
  }
  CefRefPtr<CefFocusHandler> GetFocusHandler() override { return this; }
  CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
  CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
  bool OnJSDialog(CefRefPtr<CefBrowser>, const CefString &origin, JSDialogType type,
                  const CefString &message, const CefString &, CefRefPtr<CefJSDialogCallback>,
                  bool &suppress_message) override {
    auto suppress = owner_.suppressAlert;
    suppress_message = type == JSDIALOGTYPE_ALERT && suppress &&
                       suppress(stringOf(origin), stringOf(message));
    return false;
  }
  bool OnSetFocus(CefRefPtr<CefBrowser> browser, FocusSource source) override {
    if (!main || !main->IsSame(browser)) return false;
    NSEvent *event=NSApp.currentEvent;
    if (source == FOCUS_SOURCE_SYSTEM && event.type == NSEventTypeKeyDown && event.keyCode == 48 && owner_.gotFocus)
      owner_.gotFocus();
    return owner_.acceptsPaneFocus && !owner_.acceptsPaneFocus();
  }
  void OnFindResult(CefRefPtr<CefBrowser> browser, int, int count,
                    const CefRect&, int ordinal, bool final) override {
    if (main && main->IsSame(browser) && final && owner_.findResult)
      owner_.findResult(ordinal, count);
  }
  void OnFaviconURLChange(CefRefPtr<CefBrowser> browser, const std::vector<CefString>& urls) override {
    if (!main || !main->IsSame(browser) || !owner_.receivedIcon || !owner_.serviceOrigin ||
        !owner_.serviceOrigin(stringOf(browser->GetMainFrame()->GetURL()))) return;
    for (const auto& url : urls) {
      if (!owner_.serviceOrigin(stringOf(url))) continue;
      browser->GetHost()->DownloadImage(url, true, 64, false, new FaviconCallback(owner_));
      break;
    }
  }
  bool OnBeforeDownload(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item,
                        const CefString &name, CefRefPtr<CefBeforeDownloadCallback> callback) override {
    if (!owner_ || closing || stopping) return true;
    downloads.insert(item->GetId());
    NSString *path = owner_.downloadDestination ? owner_.downloadDestination(item->GetId(), stringOf(name)) : nil;
    callback->Continue(path.length ? path.UTF8String : "", !path.length);
    return true;
  }
  void OnDownloadUpdated(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item,
                         CefRefPtr<CefDownloadItemCallback>) override {
    if (!item->IsValid()) return;
    if (!item->IsInProgress()) downloads.erase(item->GetId());
    if (owner_.downloadChanged)
      owner_.downloadChanged(item->GetId(), stringOf(item->GetFullPath()),
         item->GetReceivedBytes(), item->GetTotalBytes(),
         item->IsComplete() ? @"Completed" : item->IsInProgress() ? @"Downloading" :
         item->IsCanceled() ? @"Cancelled" : @"Interrupted");
  }
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser, TerminationStatus, int, const CefString&) override {
    inspections.erase(browser->GetIdentifier());
    endVerification(browser->GetIdentifier());
    verificationSites.erase(browser->GetIdentifier());
    workspaceRedirects.erase(browser->GetIdentifier());
    cancelBrowserCapture(browser->GetIdentifier());
    if (main && main->IsSame(browser) && !closing && !stopping) {
      if (owner_.rendererStopped) owner_.rendererStopped();
      else if (owner_.loadFailed) owner_.loadFailed(@"The page stopped responding. Reload to reconnect.");
    }
  }
#include "PageInspection.inc"
#include "OktaVerify.inc"
  std::set<std::string> grantedHosts;
  std::set<uint32_t> downloads;
  std::set<int> callPopups;
  std::set<int> teamsPopups;
  struct Activation { NSString *source; bool tab; int issuer = 0; uint64_t document = 0; };
  std::map<int, Activation> pendingLinks;
  std::map<int, Activation> redirectLinks;
  std::set<int> handedOff;
  static bool newTab(WindowOpenDisposition disposition) {
    return disposition == CEF_WOD_NEW_FOREGROUND_TAB || disposition == CEF_WOD_NEW_BACKGROUND_TAB ||
           disposition == CEF_WOD_NEW_WINDOW;
  }
  std::map<int, std::string> callKeys;
  std::set<std::string> pendingCallLinks;
  bool creatingCallLink = false;

  bool routeTeamsInvite(CefRefPtr<CefBrowser> source, NSString *raw) {
    if (!main || !main->IsSame(source) || !owner_.routeTeamsInvite) return false;
    NSView *view = (__bridge NSView *)source->GetHost()->GetWindowHandle();
    return owner_.routeTeamsInvite(raw, view.window);
  }

  bool focusCallLink(const std::string &key) {
    if (pendingCallLinks.contains(key)) return true;
    for (const auto &[id, existing] : callKeys) {
      if (existing != key) continue;
      NSView *view = (__bridge NSView *)browsers.at(id)->GetHost()->GetWindowHandle();
      if (view.window) {
        [view.window makeKeyAndOrderFront:nil];
        browsers.at(id)->GetHost()->SetFocus(true);
        return true;
      }
    }
    return false;
  }

  bool openHuddleLink(CefRefPtr<CefBrowser> source, NSString *raw) {
    if (!main || !main->IsSame(source) || !owner_.huddleKey) return false;
    NSString *identity = owner_.huddleKey(raw, NO);
    if (!identity) return false;
    return openCallLink(source, raw, identity);
  }

  bool openCallLink(CefRefPtr<CefBrowser> source, NSString *raw, NSString *identity) {
    std::string key(identity.UTF8String);
    if (focusCallLink(key)) return true;
    pendingCallLinks.insert(key);
    auto self = CefRefPtr<PaneClient>(this);
    ++pendingCreations;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!stopping && !self->closing && self->main) {
        CefWindowInfo info;
        info.runtime_style = CEF_RUNTIME_STYLE_CHROME;
        self->creatingCallLink = true;
        auto call = CefBrowserHost::CreateBrowserSync(info, self, raw.UTF8String, CefBrowserSettings(),
                                                      nullptr, source->GetHost()->GetRequestContext());
        self->creatingCallLink = false;
        if (call) {
          self->callKeys[call->GetIdentifier()] = key;
          self->callPopups.insert(call->GetIdentifier());
        } else if (self->owner_.loadFailed) {
          self->owner_.loadFailed(@"The call window could not open. Please try again.");
        }
      }
      self->pendingCallLinks.erase(key);
      --pendingCreations;
      completeShutdown();
    });
    return true;
  }
  void OnBeforeContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                           CefRefPtr<CefContextMenuParams> params,
                           CefRefPtr<CefMenuModel> menu) override {
    auto canOpen = owner_.canOpenWebLink;
    if (canOpen && canOpen(stringOf(params->GetLinkUrl()))) {
      if (menu->GetCount())
        menu->AddSeparator();
      menu->AddItem(MENU_ID_USER_FIRST, "Open Link in Default Browser");
    }
  }
  bool OnContextMenuCommand(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                            CefRefPtr<CefContextMenuParams> params, int command,
                            EventFlags) override {
    if (command != MENU_ID_USER_FIRST)
      return false;
    if (owner_.openWebLink)
      owner_.openWebLink(stringOf(params->GetLinkUrl()));
    return true;
  }
  CefRefPtr<CefPermissionHandler> GetPermissionHandler() override {
    return this;
  }
  bool recoveredGoogleLanding = false;
  unsigned mainNavigation = 0;
  bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                      CefRefPtr<CefRequest> request, bool gesture, bool redirect) override {
    auto route = owner_.allowNavigation;
    NSString *raw = stringOf(request->GetURL());
    NSURLComponents *dest = [NSURLComponents componentsWithString:raw];
    const int id = browser->GetIdentifier();
    if (handedOff.contains(id)) return true;
    const bool top = frame->IsMain();
    const bool delayed = top && ![raw isEqual:@"about:blank"] && pendingLinks.contains(id);
    const bool inherited = top && redirect && redirectLinks.contains(id);
    NSString *workspaceRedirect = top && redirect && workspaceRedirects.contains(id)
        ? workspaceRedirects.at(id) : nil;
    const bool get = request->GetMethod() == "GET";
    Activation click = delayed ? pendingLinks.at(id) : inherited ? redirectLinks.at(id)
        : Activation{stringOf(frame->GetURL()), false};
    const bool activated = get && (delayed || inherited || (gesture && !redirect));
    if (top) {
      if (delayed) pendingLinks.erase(id);
      redirectLinks.erase(id);
      workspaceRedirects.erase(id);
    }
    auto cancel = [&]() {
      if (delayed) {
        handedOff.insert(id);
        // The block outlives the routing callback and its stack captures.
        CefRefPtr<CefBrowser> child = browser;
        dispatch_async(dispatch_get_main_queue(), ^{
          if (child->IsValid()) child->GetHost()->CloseBrowser(true);
        });
      }
      return true;
    };
    if (verifyScheme(raw)) {
      // Keep the provider page intact while the installed app responds.
      // Never route a challenge through the general external-link path.
      if (!get || redirect) return cancel();
      if (delayed) {
        cancel();
        auto self = CefRefPtr<PaneClient>(this);
        const int issuer = click.issuer;
        const auto document = click.document;
        dispatch_async(dispatch_get_main_queue(), ^{
          if (!issuer || !browsers.contains(issuer) || !self->verificationDocuments.contains(issuer) ||
              self->verificationDocuments.at(issuer) != document) return;
          auto parent = browsers.at(issuer);
          self->verifyLink(parent, parent->GetMainFrame(), raw);
        });
        return true;
      }
      NSString *referrer = stringOf(request->GetReferrerURL());
      if (!referrer.length || [HGCaptureSite(referrer) isEqual:activeIssuer(browser)])
        verifyLink(browser, frame, raw);
      return true;
    }
    if (activated && top && !redirect) {
      auto origin = delayed ? main : browser;
      if (origin && (openHuddleLink(origin, raw) || routeTeamsInvite(origin, raw))) return cancel();
    }
    if (frame->IsMain() && main && main->IsSame(browser)) {
      auto navigation = ++mainNavigation;
      if (gesture && !redirect) recoveredGoogleLanding = false;
      if (!recoveredGoogleLanding && (!gesture || redirect) && request->GetMethod() == "GET" &&
          [dest.host.lowercaseString isEqualToString:@"workspace.google.com"] && owner_.signInForLanding) {
        NSString *login = owner_.signInForLanding(raw);
        if (login) {
          recoveredGoogleLanding = true;
          auto self = CefRefPtr<PaneClient>(this);
          dispatch_async(dispatch_get_main_queue(), ^{
            if (!stopping && !self->closing && self->mainNavigation == navigation && frame->IsValid())
              frame->LoadURL(login.UTF8String);
          });
          return true;
        }
      }
    }
    if (frame->IsMain() && [dest.scheme isEqualToString:@"https"] && dest.host &&
        !dest.user && !dest.password && grantedHosts.contains(dest.host.UTF8String)) {
      cancelBrowserCapture(browser->GetIdentifier(), frame);
      return false;
    }
    // Server-side redirects belong to the last accepted request even if
    // Google has not committed a document. Do not replay SAML requests.
    NSString *origin = workspaceRedirect ?: (delayed ? click.source : stringOf(frame->GetURL()));
    NSString *method = stringOf(request->GetMethod());
    bool workspaceLogin = top && owner_.workspaceSignIn && owner_.workspaceSignIn(origin, raw, method);
    // Other identity providers still require consent for the exact HTTPS host.
    if (route && !workspaceLogin && top && !gesture && get &&
        [dest.scheme isEqualToString:@"https"] && dest.host.length && !dest.user && !dest.password &&
        owner_.trustedOrigin && !owner_.trustedOrigin(raw) && owner_.trustedOrigin(stringOf(frame->GetURL()))) {
      NSSet *keys = [NSSet setWithArray:[dest.queryItems valueForKey:@"name"] ?: @[]];
      BOOL signIn = [keys containsObject:@"SAMLRequest"] || ([keys containsObject:@"client_id"] &&
          ([keys containsObject:@"redirect_uri"] || [keys containsObject:@"response_type"]));
      NSView *view = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
      if (signIn && view.window && owner_.confirmSignIn) {
        auto self = CefRefPtr<PaneClient>(this);
        int id = browser->GetIdentifier();
        CefString source = frame->GetURL();
        owner_.confirmSignIn(dest.host,view.window,^(BOOL allowed) {
          if (!allowed || self->closing || !self->ids.contains(id) || !frame->IsValid() ||
              source != frame->GetURL()) return;
          self->grantedHosts.insert(dest.host.UTF8String);
          frame->LoadURL(raw.UTF8String);
        });
        return true;
      }
    }
    if (!route || !route(workspaceLogin || workspaceRedirect ? origin : click.source, raw, method, !top, click.tab,
                         delayed && !click.tab, gesture, redirect, delayed || (inherited && !workspaceRedirect))) return cancel();
    if (workspaceLogin) enteredWorkspaceLogin(id, origin, raw);
    if (top && owner_.oktaOrigin) {
      NSString *site = HGCaptureSite(raw);
      if ([site isEqual:@"https://accounts.google.com"] || (workspaceLogin && site))
        workspaceRedirects[id] = site;
    }
    if (activated && top) redirectLinks[id] = click;
    cancelBrowserCapture(browser->GetIdentifier(), frame);
    return false;
  }
  bool OnOpenURLFromTab(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                        const CefString &url, WindowOpenDisposition disposition,
                        bool gesture) override {
    auto route = owner_.allowNavigation;
    if (verifyScheme(stringOf(url))) {
      verifyLink(browser, frame, stringOf(url));
      return true;
    }
    if (gesture && (openHuddleLink(browser, stringOf(url)) || routeTeamsInvite(browser, stringOf(url))))
      return true;
    return !route || !route(stringOf(frame->GetURL()), stringOf(url), @"GET", NO, newTab(disposition),
                            disposition == CEF_WOD_NEW_POPUP, gesture, NO, NO);
  }
  bool OnBeforePopup(CefRefPtr<CefBrowser> source, CefRefPtr<CefFrame> opener,
                     int, const CefString &url, const CefString &name,
                     WindowOpenDisposition disposition, bool gesture,
                     const CefPopupFeatures &, CefWindowInfo &info,
                     CefRefPtr<CefClient> &client, CefBrowserSettings &,
                     CefRefPtr<CefDictionaryValue> &, bool *) override {
    auto route = owner_.allowNavigation;
    NSString *origin = stringOf(opener->GetURL());
    bool inherited = (owner_.allowsBlankPopups || teamsPopups.contains(source->GetIdentifier())) && source->IsPopup() &&
                     opener->IsMain() &&
                     [origin isEqualToString:@"about:blank"];
    NSString *target = url.empty() ? @"about:blank" : stringOf(url);
    if (verifyScheme(target)) {
      verifyLink(source, opener, target);
      return true;
    }
    if (gesture && opener->IsMain() && [target isEqual:@"about:blank"] && activeIssuer(source)) {
      const int id = source->GetIdentifier();
      client = new ActivatedPopup(this, HGCaptureSite(origin), newTab(disposition), id, verificationDocuments.at(id));
      info.runtime_style = source->GetHost()->GetRuntimeStyle();
      return false;
    }
    bool workspaceLogin = opener->IsMain() && owner_.workspaceSignIn &&
                          owner_.workspaceSignIn(origin, target, @"GET");
    if (!route || (!inherited && !workspaceLogin && (!owner_.trustedOrigin || !owner_.trustedOrigin(origin))))
      return true;
    client = this; // Each new window needs its own activation.
    bool teamsOpener = owner_.teamsOrigin && opener->IsMain() && (owner_.teamsOrigin(origin) || inherited);
    // A script-created Teams call window needs its opener. A clicked invite uses our screen-picker window.
    if (gesture && !(teamsOpener && disposition == CEF_WOD_NEW_POPUP) && routeTeamsInvite(source, target))
      return true;
    NSString *key = owner_.huddleKey ? owner_.huddleKey(target, NO) : nil;
    if (key) {
      if (focusCallLink(key.UTF8String)) return true;
      info.runtime_style = source->GetHost()->GetRuntimeStyle();
      return false; // Chromium creates the provider's popup and preserves window.opener.
    }
    if ([[NSURL URLWithString:target].scheme isEqualToString:@"about"]) {
      const bool temporary = gesture && [target isEqualToString:@"about:blank"] &&
          (newTab(disposition) || teamsOpener || owner_.allowsBlankPopups);
      if (!(temporary || owner_.allowsBlankPopups || teamsOpener) ||
          !route(origin, target, @"GET", NO, NO, YES, gesture, NO, NO)) return true;
      if (owner_.huddleKey && [stringOf(name).lowercaseString containsString:@"huddle"]) {
        NSString *conversation = owner_.huddleKey(origin, YES);
        if (conversation && focusCallLink(conversation.UTF8String)) return true;
      }
      if (temporary) client = new ActivatedPopup(this, origin, newTab(disposition));
      // Preserve the opener's runtime and JavaScript window relationship.
      info.runtime_style = source->GetHost()->GetRuntimeStyle();
      return false;
    }
    // The child's first navigation can report an empty URL as its source.
    if (workspaceLogin) {
      client = new ActivatedPopup(this, origin, newTab(disposition));
      info.runtime_style = source->GetHost()->GetRuntimeStyle();
    }
    return !route(origin, target, @"GET", NO, newTab(disposition),
                  disposition == CEF_WOD_NEW_POPUP, gesture, NO, NO);
  }
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    int id = browser->GetIdentifier();
    browsers[id] = browser;
    ids.insert(id);
    if (browser->IsPopup() && browser->GetHost()->GetClient().get() != static_cast<CefClient *>(this)) {
      auto tagged = static_cast<ActivatedPopup *>(browser->GetHost()->GetClient().get());
      pendingLinks[id] = {tagged->source, tagged->tab, tagged->issuer, tagged->document};
    }
    if (openingCall && !creatingCallLink && !browser->IsPopup() &&
        browser->GetHost()->GetRuntimeStyle() == CEF_RUNTIME_STYLE_CHROME) {
      openingCall = false;
      --pendingCreations;
      callWindow = browser;
    } else if (!creatingCallLink && !browser->IsPopup() && !main && openingPane) {
      openingPane = false;
      --pendingCreations;
      main = browser;
      NSView *child = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
      [owner_ attachBrowserView:child];
      if (owner_.acceptsPaneFocus && owner_.acceptsPaneFocus() && owner_.window.isKeyWindow && !owner_.window.attachedSheet)
        browser->GetHost()->SetFocus(true);
    }
    if (browser->IsPopup() && owner_.allowsBlankPopups && browser->GetMainFrame() &&
        (browser->GetMainFrame()->GetURL().empty() || browser->GetMainFrame()->GetURL() == "about:blank"))
      callPopups.insert(id);
    if (browser->IsPopup() && owner_.teamsOrigin) {
      auto opener = browsers.find(browser->GetHost()->GetOpenerIdentifier());
      if (opener != browsers.end() && opener->second->GetMainFrame()) {
        NSString *url = stringOf(opener->second->GetMainFrame()->GetURL());
        if (owner_.teamsOrigin(url) || (teamsPopups.contains(opener->first) && [url isEqualToString:@"about:blank"]))
          teamsPopups.insert(id);
      }
    }
    if (callPopups.contains(id) && owner_.huddleKey) {
      auto opener = browsers.find(browser->GetHost()->GetOpenerIdentifier());
      if (opener != browsers.end() && opener->second->GetMainFrame()) {
        NSString *key = owner_.huddleKey(stringOf(opener->second->GetMainFrame()->GetURL()), YES);
        if (key) callKeys[id] = key.UTF8String;
      }
    }
    registrations[id] = browser->GetHost()->AddDevToolsMessageObserver(this);
    if (owner_.enablesPush && owner_.pushScript.length) {
      auto params = CefDictionaryValue::Create();
      params->SetString("source",owner_.pushScript.UTF8String);
      browser->GetHost()->ExecuteDevToolsMethod(0,"Page.addScriptToEvaluateOnNewDocument",params);
    }
    browser->GetHost()->ExecuteDevToolsMethod(0, "Media.enable", nullptr);
    browser->GetHost()->SetAudioMuted(owner_.playbackMuted);
    if (!owner_ || closing || stopping)
      browser->GetHost()->CloseBrowser(true);
  }
  bool DoClose(CefRefPtr<CefBrowser> browser) override {
    cancelBrowserCapture(browser->GetIdentifier());
    if (!main || !main->IsSame(browser))
      return false;
    // Embedded and background panes have no window of their own to
    // performClose:.
    NSView *child = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
      [child removeFromSuperview];
    });
    CFRunLoopWakeUp(CFRunLoopGetMain());
    return true;
  }
  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    int id = browser->GetIdentifier();
    cancelBrowserCapture(id);
    endVerification(id);
    verificationSites.erase(id);
    workspaceRedirects.erase(id);
    if (main && main->IsSame(browser))
      main = nullptr;
    if (callWindow && callWindow->IsSame(browser))
      callWindow = nullptr;
    registrations.erase(id);
    inspections.erase(id);
    players.erase(id);
    capturing.erase(id);
    callPopups.erase(id);
    teamsPopups.erase(id);
    pendingLinks.erase(id);
    redirectLinks.erase(id);
    handedOff.erase(id);
    callKeys.erase(id);
    ids.erase(id);
    browsers.erase(id);
    completeShutdown();
  }
  void OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                       const CefString &url) override {
    cancelBrowserCapture(browser->GetIdentifier(), frame);
    if (frame->IsMain()) {
      int id = browser->GetIdentifier();
      inspections.erase(id);
      if (owner_.teamsOrigin && !url.empty() && url != "about:blank" && !owner_.teamsOrigin(stringOf(url)))
        teamsPopups.erase(id);
      if (browser->IsPopup() && owner_.huddleKey) {
        NSString *key = owner_.huddleKey(stringOf(url), NO);
        if (key) {
          callKeys[id] = key.UTF8String;
          callPopups.insert(id);
        }
      }
    }
    if (main && main->IsSame(browser) && frame->IsMain() &&
        owner_.addressChanged) {
      owner_.addressChanged(stringOf(url));
    }
  }
  void OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool loading, bool canGoBack,
                            bool) override {
    if (main && main->IsSame(browser) && owner_.loadingChanged)
      owner_.loadingChanged(loading, canGoBack);
  }
  void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, TransitionType) override {
    inspections.erase(browser->GetIdentifier());
    if (frame->IsMain()) {
      redirectLinks.erase(browser->GetIdentifier());
      verificationPage(browser->GetIdentifier(), frame);
    }
    cancelBrowserCapture(browser->GetIdentifier(), frame);
    if (!closing && !stopping && frame->IsMain() && main && main->IsSame(browser) && owner_.documentStarted) {
      NSString *scheme = [NSURL URLWithString:stringOf(frame->GetURL())].scheme.lowercaseString;
      if ([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"]) {
        if (indexesVideos) ++videoDocument;
        owner_.documentStarted();
      }
    }
  }
  void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                   ErrorCode code, const CefString &message,
                   const CefString &failedURL) override {
    if (!frame->IsMain() || code == ERR_ABORTED || closing || stopping) return;
    workspaceRedirects.erase(browser->GetIdentifier());
    if (main && main->IsSame(browser) && owner_.documentResult)
      owner_.documentResult(static_cast<NSInteger>(code), stringOf(failedURL));
    else if (owner_.loadFailed)
      owner_.loadFailed(browser->IsPopup() ? @"A separate window failed to load. Check your connection or open the website in your browser."
                                         : stringOf(message));
  }
  // CEF SetZoomLevel is scoped to the origin in the account store. A
  // document stylesheet keeps a pop-out independent from its live pane.
  void applyPageZoom(double value) {
    if (!main || !std::isfinite(value) || value <= 0) return;
    auto frame = main->GetMainFrame();
    if (!frame || !frame->IsValid()) return;
    // Compensate for any host zoom persisted by earlier releases.
    double factor = value / std::pow(1.2, main->GetHost()->GetZoomLevel());
    NSString *script = [NSString stringWithFormat:
        @"(() => { const scale = %.8f, key = Symbol.for('dev.hangar.pageZoom'); "
         "const sheets = document.adoptedStyleSheets.filter(s => !s[key]); "
         "if (scale !== 1) { const sheet = new CSSStyleSheet(); sheet[key] = true; "
         "sheet.replaceSync(':root { zoom: ' + scale + ' !important }'); sheets.push(sheet); } "
         "document.adoptedStyleSheets = sheets; })()", factor];
    frame->ExecuteJavaScript(script.UTF8String, "", 0);
  }
  void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                 int status) override {
    if (status > 0 && !closing && !stopping && frame->IsMain() && main && main->IsSame(browser) && owner_.documentResult)
      owner_.documentResult(status, stringOf(frame->GetURL()));
    if (frame->IsMain() && main && main->IsSame(browser) &&
        (owner_.pageZoom != 1 || main->GetHost()->GetZoomLevel() != 0))
      applyPageZoom(owner_.pageZoom);
    NSString *url = stringOf(frame->GetURL());
    BOOL ownPage = frame->IsMain() && owner_.serviceOrigin && owner_.serviceOrigin(url);
    if (ownPage && owner_.enablesPush && owner_.pushScript.length)
      frame->ExecuteJavaScript(owner_.pushScript.UTF8String,"",0);
    if (ownPage && owner_.customJS.length)
      frame->ExecuteJavaScript(owner_.customJS.UTF8String, "", 0);
    NSMutableString *css = [NSMutableString string];
    if (blocking.load()) [css appendString:[owner_.filterRules stylesForURL:url] ?: @""];
    if (ownPage && owner_.customCSS.length) [css appendString:owner_.customCSS];
    if (!css.length)
      return;
    NSData *json =
        [NSJSONSerialization dataWithJSONObject:css
                                        options:NSJSONWritingFragmentsAllowed
                                          error:nil];
    NSString *quoted = [[NSString alloc] initWithData:json
                                             encoding:NSUTF8StringEncoding];
    if (!quoted)
      return;
    NSString *script = [NSString
        stringWithFormat:@"(() => { const s = new CSSStyleSheet(); "
                         @"s.replaceSync(%@); document.adoptedStyleSheets = "
                         @"[...document.adoptedStyleSheets, s]; })()",
                         quoted];
    frame->ExecuteJavaScript(script.UTF8String, "", 0);
  }
  void OnDevToolsEvent(CefRefPtr<CefBrowser> browser, const CefString &method,
                       const void *params, size_t size) override {
    if (method != "Media.playerEventsAdded" || size > 1024 * 1024)
      return;
    NSData *data = [NSData dataWithBytes:params length:size];
    NSDictionary *batch = [NSJSONSerialization JSONObjectWithData:data
                                                          options:0
                                                            error:nil];
    NSString *player = batch[@"playerId"];
    if (![player isKindOfClass:NSString.class])
      return;
    auto &active = players[browser->GetIdentifier()];
    for (NSDictionary *event in batch[@"events"]) {
      if (![event[@"value"] isKindOfClass:NSString.class])
        continue;
      NSDictionary *value = [NSJSONSerialization
          JSONObjectWithData:[event[@"value"]
                                 dataUsingEncoding:NSUTF8StringEncoding]
                     options:0
                       error:nil];
      if (![value isKindOfClass:NSDictionary.class])
        continue;
      NSString *kind = value[@"event"];
      if ([kind isEqualToString:@"kPlay"])
        active.insert(player.UTF8String);
      if ([@[ @"kPause", @"kEnded", @"kWebMediaPlayerDestroyed" ]
              containsObject:kind ?: @""])
        active.erase(player.UTF8String);
    }
  }
  void OnMediaAccessChange(CefRefPtr<CefBrowser> browser, bool video,
                           bool audio) override {
    if (video || audio)
      capturing.insert(browser->GetIdentifier());
    else
      capturing.erase(browser->GetIdentifier());
  }
  bool OnShowPermissionPrompt(
      CefRefPtr<CefBrowser> browser, uint64_t prompt, const CefString &origin,
      uint32_t requested,
      CefRefPtr<CefPermissionPromptCallback> callback) override {
    if (requested == CEF_PERMISSION_TYPE_LOOPBACK_NETWORK)
      return askLoopback(browser, prompt, stringOf(origin), callback);
    const uint32_t devices =
        CEF_PERMISSION_TYPE_CAMERA_STREAM | CEF_PERMISSION_TYPE_MIC_STREAM;
    if (requested == CEF_PERMISSION_TYPE_NOTIFICATIONS && owner_.enablesPush &&
        owner_.serviceOrigin && owner_.serviceOrigin(stringOf(origin)))
      return false;
    if (requested && !(requested & ~devices) && owner_.allowMediaPrompt &&
        owner_.allowMediaPrompt(stringOf(origin)))
      return false;
    callback->Continue(CEF_PERMISSION_RESULT_DENY);
    return true;
  }
  bool OnRequestMediaAccessPermission(
      CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
      const CefString &origin, uint32_t requested,
      CefRefPtr<CefMediaAccessCallback> callback) override {
    ++mediaRequests;
    auto allowed = owner_.allowMediaPrompt;
    NSString *url = stringOf(origin);
    NSView *surface = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
    if (closing || stopping || !allowed || !allowed(url) || !surface.window) {
      callback->Cancel();
      return true;
    }
    if (browser->GetHost()->GetRuntimeStyle() == CEF_RUNTIME_STYLE_CHROME)
      return false;
    const uint32_t desktop = CEF_MEDIA_PERMISSION_DESKTOP_VIDEO_CAPTURE |
                             CEF_MEDIA_PERMISSION_DESKTOP_AUDIO_CAPTURE;
    if (requested & desktop) {
      callback->Cancel();
      if (owner_.loadFailed)
        owner_.loadFailed(
            @"Screen sharing needs the window picker. Open Page actions → Open "
            @"call window and start the call there.");
      return true;
    }
    if (owner_.remembersCapturePermissions) {
      NSString *site = HGCaptureSite(url);
      auto topFrame = browser->GetMainFrame();
      NSString *top = topFrame ? HGCaptureSite(stringOf(topFrame->GetURL())) : nil;
      // about:blank has no URL origin. For a main-frame request Chromium
      // supplies its actual security origin, including one inherited from Slack.
      if (frame && frame->IsMain()) top = site;
      if (!site || !top || !frame || !requested || (requested & ~(microphone | camera))) {
        callback->Cancel();
        return true;
      }
      pendingCapture.push_back({++nextCaptureID, browser->GetIdentifier(), frame,
                                browser->GetHost()->GetRequestContext(), site, top,
                                requested, callback, owner_, surface.window});
      refreshCaptureRequests();
      return true;
    }
    auto alert = [[NSAlert alloc] init];
    alert.messageText = [@"Allow capture for "
        stringByAppendingString:[NSURL URLWithString:url].host ?: @"this site"];
    NSMutableArray *kinds = [NSMutableArray array];
    if (requested & CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE)
      [kinds addObject:@"microphone"];
    if (requested & CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE)
      [kinds addObject:@"camera"];
    alert.informativeText = [kinds componentsJoinedByString:@", "];
    [alert addButtonWithTitle:@"Deny"];
    [alert addButtonWithTitle:@"Allow"];
    [alert beginSheetModalForWindow:surface.window
                  completionHandler:^(NSModalResponse result) {
                    if (result == NSAlertSecondButtonReturn)
                      callback->Continue(requested);
                    else
                      callback->Cancel();
                  }];
    return true;
  }
  // The IO thread is the only writer to this request map. Bound peak memory
  // and discard partial data if a load fails or the page closes.
  const bool indexesVideos;
  std::atomic<uint64_t> videoDocument{0};
  std::map<uint64_t, CefRefPtr<XTimelineResponse>> timelineResponses;
  CefRefPtr<CefResponseFilter> GetResourceResponseFilter(
      CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
      CefRefPtr<CefResponse> response) override {
    if (!indexesVideos || timelineResponses.size() >= 4 || response->GetStatus() != 200 ||
        response->GetMimeType() != "application/json" || !XTimelineRequest(browser, frame, request))
      return nullptr;
    auto key = request->GetIdentifier();
    if (!key || timelineResponses.contains(key)) return nullptr;
    auto tap = CefRefPtr<XTimelineResponse>(new XTimelineResponse(videoDocument.load()));
    timelineResponses.emplace(key, tap);
    return tap;
  }
  void OnResourceLoadComplete(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                              CefRefPtr<CefRequest> request, CefRefPtr<CefResponse>,
                              URLRequestStatus status, int64_t) override {
    if (timelineResponses.empty()) return;
    auto it = timelineResponses.find(request->GetIdentifier());
    if (it == timelineResponses.end()) return;
    @autoreleasepool {
      uint64_t document = it->second->generation;
      NSData *bytes = it->second->take();
      timelineResponses.erase(it);
      if (status != UR_SUCCESS || !bytes.length || !frame || !frame->IsValid()) return;
      auto client = CefRefPtr<PaneClient>(this);
      dispatch_async(dispatch_get_main_queue(), ^{
        HGChromiumView *owner = client->owner_;
        if (!client->closing && !stopping && document == client->videoDocument.load() &&
            owner.xVideoResponse && frame->IsValid() &&
            [stringOf(frame->GetURL()) hasPrefix:@"https://x.com/"])
          owner.xVideoResponse(bytes);
      });
    }
  }
  CefRefPtr<CefResourceRequestHandler>
  GetResourceRequestHandler(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                            CefRefPtr<CefRequest>, bool, bool,
                            const CefString &, bool &) override {
    return (blocking.load() || indexesVideos) ? this : nullptr;
  }
  cef_return_value_t OnBeforeResourceLoad(CefRefPtr<CefBrowser>,
                                          CefRefPtr<CefFrame> frame,
                                          CefRefPtr<CefRequest> request,
                                          CefRefPtr<CefCallback>) override {
    // A shared host VM evaluates static filters on the IO thread. No page
    // receives a host bridge.
    @autoreleasepool {
      if (!blocking.load())
        return RV_CONTINUE;
      CefString source = request->GetReferrerURL();
      if (source.empty() && frame)
        source = frame->GetURL();
      if (source.empty())
        source = request->GetFirstPartyForCookies();
      return [filters.rules blocks:stringOf(request->GetURL())
                            source:stringOf(source)
                              type:filterType(request->GetResourceType())]
                 ? RV_CANCEL
                 : RV_CONTINUE;
    }
  }
  void Close() {
    closing = true;
    for (int id : std::set<int>(ids)) endVerification(id);
    cancelCaptureRequests([&](const auto &r) { return ids.contains(r.browserID); });
    for (int id : std::set<int>(ids))
      if (browsers.contains(id))
        browsers[id]->GetHost()->CloseBrowser(true);
  }
  CefRefPtr<CefBrowser> main;
  CefRefPtr<CefBrowser> callWindow;
  bool openingCall = false;
  bool openingPane = false;
  unsigned mediaRequests = 0;
  std::set<int> ids, capturing;
  std::map<int, std::set<std::string>> players;
  std::map<int, CefRefPtr<CefRegistration>> registrations;
  std::atomic<bool> blocking{false};
  HGFilterSlot *filters = [[HGFilterSlot alloc] init];
  bool closing = false;

private:
  __weak HGChromiumView *owner_;
  IMPLEMENT_REFCOUNTING(PaneClient);
};
#include "Endpoint.inc"
} // namespace

void HGConfigureSpelling(NSArray<NSString *> *languages) {
  auto list=CefListValue::Create();
  for (NSString *language in languages) list->SetString(list->GetSize(),language.UTF8String);
  spellLanguages=CefValue::Create();
  spellLanguages->SetList(list);
  for (auto &entry:contexts) setProxy(entry.second);
}
BOOL HGUsesSystemProxy(void) {
  return !proxyPreference || proxyPreference->GetDictionary()->GetString("mode") == "system";
}
void HGConfigureProxy(NSString *mode,NSString *host,NSInteger port) {
  auto dict=CefDictionaryValue::Create();
  if ([mode isEqualToString:@"system"]) dict->SetString("mode","system");
  else if ([mode isEqualToString:@"none"]) dict->SetString("mode","direct");
  else if ([@[@"http",@"socks4",@"socks5"] containsObject:mode] && port>0 && port<=65535 && host.length) {
    dict->SetString("mode","fixed_servers");
#ifdef HANGAR_FIXTURE
    if (!testIssuerAddress().empty()) dict->SetString("bypass_list", "fictional-organization.okta.com");
#endif
    dict->SetString("server",[NSString stringWithFormat:@"%@://%@:%ld",mode,host,(long)port].UTF8String);
  } else return;
  proxyPreference=CefValue::Create();proxyPreference->SetDictionary(dict);
  for (auto &entry : contexts) setProxy(entry.second);
}
void HGResetCapturePermissions(NSString *storeID, NSString *url, void (^reply)(BOOL)) {
  NSString *site = HGCaptureSite(url);
  if (!ready || stopping || !site || ![[NSUUID alloc] initWithUUIDString:storeID]) {
    reply(NO);
    return;
  }
  auto context = accountContext(storeID);
  auto handler = static_cast<ContextHandler *>(context->GetHandler().get());
  handler->whenReady(context, ^(CefRefPtr<CefRequestContext> ctx) {
    if (stopping) { reply(NO); return; }
    cancelCaptureRequests([&](const auto &r) { return ctx->IsSame(r.context) && [site isEqual:r.site]; });
    for (auto device : captureDevices)
      ctx->SetContentSetting(site.UTF8String, site.UTF8String, device.setting, CEF_CONTENT_SETTING_VALUE_DEFAULT);
    reply(YES);
  });
}
void HGClearAccountCache(NSString *storeID) {
  if (ready && !stopping && [[NSUUID alloc] initWithUUIDString:storeID])
    accountContext(storeID)->ClearHttpCache(nullptr);
}
void HGPollEndpoint(NSString *storeID,NSString *url,void (^reply)(int,NSData *)) {
  if (!ready || stopping || ![[NSUUID alloc] initWithUUIDString:storeID] ||
      ![[NSURL URLWithString:url].scheme isEqualToString:@"https"]) {reply(0,[NSData data]);return;}
  auto req=CefRequest::Create();req->SetURL(url.UTF8String);req->SetMethod("GET");
  req->SetFirstPartyForCookies(url.UTF8String);
  req->SetFlags(UR_FLAG_DISABLE_CACHE|UR_FLAG_ALLOW_STORED_CREDENTIALS|UR_FLAG_STOP_ON_REDIRECT|UR_FLAG_NO_RETRY_ON_5XX);
  int key=++nextEndpoint;
  auto operation=CefURLRequest::Create(req,new Endpoint(key,reply),accountContext(storeID));
  if (!operation) {reply(0,[NSData data]);return;}
  endpoints[key]=operation;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_SEC),dispatch_get_main_queue(),^{
    auto it=endpoints.find(key); if (it!=endpoints.end()) it->second->Cancel();
  });
}
BOOL HGStartChromium(NSString *root) {
  if (loader)
    return ready;
  if (![NSApp conformsToProtocol:@protocol(CefAppProtocol)])
    return NO;
  loader = std::make_unique<CefScopedLibraryLoader>();
  if (!loader->LoadInMain()) {
    loader.reset();
    return NO;
  }
  // Foundation can abbreviate /private/tmp to /tmp. Chromium compares profile paths
  // against the canonical root and may substitute an ephemeral context on a mismatch.
  char canonical[PATH_MAX];
  if (!realpath(root.fileSystemRepresentation, canonical)) { loader.reset(); return NO; }
  cacheRoot = [[NSString stringWithUTF8String:canonical] stringByAppendingPathComponent:@"Chromium"];
  waiting = [NSMutableArray array];
  CefSettings settings;
  CefString(&settings.root_cache_path) = cacheRoot.UTF8String;
  CefString(&settings.cache_path) = cacheRoot.UTF8String;
  settings.external_message_pump = true;
  settings.command_line_args_disabled = true;
  settings.persist_session_cookies = true;
  settings.log_severity = LOGSEVERITY_ERROR;
  CefMainArgs args(*_NSGetArgc(), *_NSGetArgv());
  if (!CefInitialize(args, settings, new Application(), nullptr)) {
    loader.reset();
    return NO;
  }
  scheduleWork(0);
  return YES;
}

void HGStopChromium(void (^finished)(void)) {
  if (!loader) {
    finished();
    return;
  }
  stopping = true;
  cancelCaptureRequests([](const auto &) { return true; });
  onStop = [finished copy];
  [waiting removeAllObjects];
  for (auto entry : std::map<int,CefRefPtr<CefURLRequest>>(endpoints)) entry.second->Cancel();
  spellLanguages=nullptr;
  proxyPreference=nullptr;
  for (auto entry : std::map<int, CefRefPtr<CefBrowser>>(browsers))
    entry.second->GetHost()->CloseBrowser(true);
  completeShutdown();
}

@implementation HGChromiumView {
  CefRefPtr<PaneClient> _client;
  __weak NSView *_browserView;
  NSString *_lastQuery;
  void (^_startWhenAttached)(void);
}
- (void)fitBrowserView {
  // AppKit can animate in half-points on Retina. Chromium rounds each resize
  // delta to whole logical pixels, so fractional deltas accumulate on its surface.
  NSSize size = self.bounds.size;
  // A folded or detached pane can have no drawable area. Resizing Chromium to
  // zero at that instant discards the document scroll offset. The host clips
  // the previous viewport until it has a visible size again.
  if (size.width <= 0 || size.height <= 0) return;
  NSRect frame = NSMakeRect(0, 0, std::ceil(size.width), std::ceil(size.height));
  if (!NSEqualRects(_browserView.frame, frame)) _browserView.frame = frame;
}
- (void)attachBrowserView:(NSView *)browserView {
  _browserView = browserView;
  browserView.autoresizingMask = NSViewNotSizable;
  self.clipsToBounds = YES;
  [self fitBrowserView];
}
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
  if (_browserView) [self fitBrowserView];
  else [super resizeSubviewsWithOldSize:oldSize];
}
- (void)viewWillMoveToWindow:(NSWindow *)next {
  if (self.window && self.window != next && _client && _client->main) {
    cancelBrowserCapture(_client->main->GetIdentifier());
    if (self.dismissVerification) self.dismissVerification(_client->main->GetIdentifier());
    NSResponder *responder = self.window.firstResponder;
    if ([responder isKindOfClass:NSView.class] &&
        [(NSView *)responder isDescendantOf:self])
      _client->main->GetHost()->SetFocus(false);
  }
  [super viewWillMoveToWindow:next];
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (self.window && _startWhenAttached) {
    auto start = _startWhenAttached;
    _startWhenAttached = nil;
    if (ready)
      start();
    else
      [waiting addObject:[start copy]];
  } else if (self.window.isKeyWindow && !self.window.attachedSheet &&
             self.acceptsPaneFocus && self.acceptsPaneFocus()) {
    // A cached browser can reattach after the workspace's selection callback.
    [self focusBrowser];
  }
}
- (NSString *)oktaSite {
  return _client ? _client->activeIssuer(_client->main) : nil;
}
- (BOOL)fastPassBlocked {
  NSString *site = self.oktaSite;
  if (!site) return NO;
  auto context = _client->main->GetHost()->GetRequestContext();
  return context->GetContentSetting(site.UTF8String, site.UTF8String, CEF_CONTENT_SETTING_TYPE_LOOPBACK_NETWORK)
         == CEF_CONTENT_SETTING_VALUE_BLOCK;
}
- (BOOL)resetFastPass {
  NSString *site = self.oktaSite;
  if (!site) return NO;
  auto context = _client->main->GetHost()->GetRequestContext();
  context->SetContentSetting(site.UTF8String, site.UTF8String,
                             CEF_CONTENT_SETTING_TYPE_LOOPBACK_NETWORK, CEF_CONTENT_SETTING_VALUE_DEFAULT);
  return !self.fastPassBlocked;
}
- (NSDictionary *)diagnostics {
  NSUInteger chromeWindows = 0;
  if (_client)
    for (int id : _client->ids)
      if (browsers[id]->GetHost()->GetRuntimeStyle() ==
          CEF_RUNTIME_STYLE_CHROME)
        ++chromeWindows;
  return @{
    @"initialized" : @(ready),
    @"pendingBrowserCount" : @(pendingCreations),
    @"hasBrowser" : @(_client && _client->main),
    @"attached" : @(self.window != nil),
    @"chromeWindows" : @(chromeWindows),
    @"childWindows" : @(_client && _client->main ? _client->ids.size() - 1 : 0),
    @"mediaRequests" : @(_client ? _client->mediaRequests : 0),
    @"capturing" : @(self.capturing)
  };
}
- (BOOL)openURL:(NSString *)url storeID:(NSString *)identifier {
  if (![[NSUUID alloc] initWithUUIDString:identifier]) return NO;
  return [self openURL:url inStore:identifier];
}
- (BOOL)openMuseURL:(NSString *)url {
  // Account stores are UUIDs. This named store is local to the Hangar profile and
  // remains independent of workspace import, sync and orphan-account cleanup.
  return [self openURL:url inStore:@"Muse"];
}
- (BOOL)openURL:(NSString *)url inStore:(NSString *)identifier {
  if (!loader || stopping) return NO;
  _client = new PaneClient(self);
  _client->blocking.store(self.blocking);
  __weak HGChromiumView *weakSelf = self;
  void (^start)(void) = ^{
    HGChromiumView *view = weakSelf;
    if (!view || !view->_client || view->_client->closing)
      return;
    auto context = accountContext(identifier);
    CefWindowInfo info;
    info.SetAsChild((__bridge void *)view,
                    CefRect(0, 0, std::max(1, (int)view.bounds.size.width),
                            std::max(1, (int)view.bounds.size.height)));
    info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
    if (context &&
        CefBrowserHost::CreateBrowser(info, view->_client, url.UTF8String,
                                      CefBrowserSettings(), nullptr, context)) {
      view->_client->openingPane = true;
      ++pendingCreations;
    } else if (view.loadFailed)
      view.loadFailed(@"Chromium could not create the account-bound pane.");
  };
  if (!self.window)
    _startWhenAttached = [start copy];
  else if (ready)
    start();
  else
    [waiting addObject:[start copy]];
  return YES;
}
- (BOOL)navigate:(NSString *)url {
  if (!_client || !_client->main || !self.allowNavigation || !self.allowNavigation(@"", url, @"GET", NO, NO, NO, NO, NO, NO)) return NO;
  _client->main->GetMainFrame()->LoadURL(url.UTF8String);
  return YES;
}
- (BOOL)openCallWindow {
  if (!_client || !_client->main || stopping || _client->closing)
    return NO;
  if (_client->callWindow) {
    NSView *view =
        (__bridge NSView *)_client->callWindow->GetHost()->GetWindowHandle();
    [view.window makeKeyAndOrderFront:nil];
    return YES;
  }
  if (_client->openingCall)
    return YES;
  auto browser = _client->main;
  auto url = browser->GetMainFrame()->GetURL();
  if (!self.allowNavigation || !self.allowNavigation(@"", stringOf(url), @"GET", NO, NO, NO, NO, NO, NO))
    return NO;
  CefWindowInfo info;
  info.runtime_style = CEF_RUNTIME_STYLE_CHROME;
  if (!CefBrowserHost::CreateBrowser(info, _client, url, CefBrowserSettings(),
                                     nullptr,
                                     browser->GetHost()->GetRequestContext()))
    return NO;
  _client->openingCall = true;
  ++pendingCreations;
  return YES;
}
- (BOOL)openTeamsInvite:(NSString *)url {
  if (!_client || !_client->main || stopping || _client->closing || !self.teamsOrigin ||
      !self.teamsOrigin(url) || !self.allowNavigation || !self.allowNavigation(@"", url, @"GET", NO, NO, NO, NO, NO, NO)) return NO;
  return _client->openCallLink(_client->main, url, url);
}
- (void)closePage {
  _startWhenAttached = nil;
  if (_client) {
    _client->Close();
    _client = nullptr;
  }
}
- (void)setPlaybackMuted:(BOOL)value {
  _playbackMuted = value;
  if (_client)
    for (int id : _client->ids)
      browsers[id]->GetHost()->SetAudioMuted(value);
}
- (void)setBlocking:(BOOL)value {
  _blocking = value;
  if (_client)
    _client->blocking.store(value);
}
- (void)setFilterRules:(HGFilterRules *)value {
  _filterRules = value;
  if (_client)
    _client->filters.rules = value;
}
- (void)setPageZoom:(double)value {
  if (_pageZoom == value) return;
  _pageZoom = value;
  if (_client) _client->applyPageZoom(value);
}
- (BOOL)playing {
  if (_client)
    for (const auto &entry : _client->players)
      if (!entry.second.empty())
        return YES;
  return NO;
}
- (BOOL)capturing {
  return _client && !_client->capturing.empty();
}
- (BOOL)hasPopup {
  return _client && (_client->openingCall || !_client->pendingCallLinks.empty() || _client->ids.size() > 1);
}
- (NSUInteger)beginUnloadInspection {
  if (!_client || !_client->main || self.hasPopup || _client->main->IsLoading() ||
      !_client->trustedDocument(_client->main)) return 0;
  // Invalidate even an in-flight poll. Its response has a different CDP message ID.
  auto &state = _client->inspections[_client->main->GetIdentifier()];
  state = {};
  NSUInteger ticket = state.ticket = ++_client->nextTicket;
  _client->Poll(_client->main);
  return ticket;
}
- (NSInteger)unloadInspectionStatus:(NSUInteger)ticket interruptedMain:(BOOL)interrupted {
  if (!ticket || !_client || !_client->main || self.hasPopup || _client->main->IsLoading() ||
      !_client->trustedDocument(_client->main)) return -1;
  auto &state = _client->inspections[_client->main->GetIdentifier()];
  if (state.ticket != ticket) return -1;
  if (state.stage != PaneClient::Inspection::ready) return 0;
  return [state.snapshot[interrupted ? @"childrenComplete" : @"complete"] isEqual:@YES] &&
         [state.snapshot[@"draft"] isEqual:@NO] &&
         [state.snapshot[@"frames"] unsignedLongValue] == _client->main->GetFrameCount() ? 1 : -1;
}
- (void)pollDocuments {
  if (_client) for (int id : _client->ids) _client->Poll(browsers[id]);
}
- (NSArray<NSDictionary *> *)documentStates {
  NSMutableArray *result=[NSMutableArray array];
  if (_client) for (int id : _client->ids) {
    auto &s=_client->inspections[id];
    BOOL fresh=s.snapshot && CFAbsoluteTimeGetCurrent()-s.lastRead<5 && _client->trustedDocument(browsers[id]);
    [result addObject:@{@"id":@(id), @"main":@(_client->main && _client->main->GetIdentifier()==id),
                        @"state":fresh ? s.snapshot : @{}, @"capturing":@(_client->capturing.contains(id))}];
  }
  return result;
}
- (BOOL)performDocumentAction:(NSString *)script browser:(int)identifier {
  if (!_client || !_client->ids.contains(identifier) || !_client->trustedDocument(browsers[identifier])) return NO;
  auto &state=_client->inspections[identifier];
  if (!state.context || !state.snapshot || CFAbsoluteTimeGetCurrent()-state.lastRead>5) return NO;
  return browsers[identifier]->GetHost()->ExecuteDevToolsMethod(0,"Runtime.evaluate",_client->expression(script,state.context))>0;
}
- (BOOL)downloading { return _client && !_client->downloads.empty(); }
- (BOOL)hasCallWindow { return _client && (_client->callWindow || !_client->callPopups.empty()); }
- (BOOL)raiseCallWindow {
  if (!_client) return NO;
  auto target = !_client->callPopups.empty() ? browsers[*_client->callPopups.rbegin()] : _client->callWindow;
  if (!target) return NO;
  NSView *view = (__bridge NSView *)target->GetHost()->GetWindowHandle();
  [view.window makeKeyAndOrderFront:nil];
  return view.window != nil;
}
- (BOOL)raiseBrowser:(int)identifier {
  if (!_client || !_client->ids.contains(identifier)) return NO;
  auto browser = browsers.at(identifier);
  NSView *view = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
  if (!view.window || !view.window.isVisible) return NO;
  [view.window makeKeyAndOrderFront:nil];
  browser->GetHost()->SetFocus(true);
  return YES;
}
- (void)focusBrowser {
  if (self.window && _client && _client->main) _client->main->GetHost()->SetFocus(true);
}
- (void)showDeveloperTools {
  if (!_client || !_client->main) return;
  CefWindowInfo window; CefBrowserSettings settings;
  _client->main->GetHost()->ShowDevTools(window, nullptr, settings, CefPoint());
}
- (void)printPage {
  if (_client && _client->main) _client->main->GetHost()->Print();
}
- (void)stopFinding {
  if (_client && _client->main) _client->main->GetHost()->StopFinding(true);
  _lastQuery = nil;
}
- (void)stopLoading { if (_client && _client->main) _client->main->StopLoad(); }
- (void)reloadIgnoringCache { if (_client && _client->main) _client->main->ReloadIgnoreCache(); }
- (void)reload {
  if (_client && _client->main)
    _client->main->Reload();
}
- (void)goBack {
  if (_client && _client->main)
    _client->main->GoBack();
}
- (BOOL)canGoBack { return _client && _client->main && _client->main->CanGoBack(); }
- (BOOL)mainBrowserReady { return _client && _client->main; }
- (void)goForward {
  if (_client && _client->main)
    _client->main->GoForward();
}
- (void)findText:(NSString *)text {
  if (_client && _client->main)
    {
      if (!text.length) { [self stopFinding]; return; }
      _client->main->GetHost()->Find(text.UTF8String, true, false, [_lastQuery isEqualToString:text]);
      _lastQuery = [text copy];
    }
}
@end
