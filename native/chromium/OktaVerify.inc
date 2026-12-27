// Included inside PaneClient. The app handoff is only available on a committed
// Google Workspace -> Okta sign-in in this browser. A mail link, another
// tenant, an allowed custom host and a cross-origin frame cannot opt in.
// A server redirect may arrive before there is a committed frame. Remember
// only the preceding approved HTTPS origin until commit, never a URL or body.
std::map<int, NSString *> workspaceRedirects;
std::map<int, NSString *> verificationSites;
std::map<int, uint64_t> verificationDocuments;
std::map<int, uint64_t> loopbackPrompts;
uint64_t nextVerificationDocument = 0;

static bool verifyScheme(NSString *raw) {
  return [raw hasPrefix:@"com-okta-authenticator:"];
}

void enteredWorkspaceLogin(int id, NSString *origin, NSString *target) {
  auto eligible = owner_.oktaOrigin;
  if (!eligible) return;
  NSString *site = HGCaptureSite(target);
  if (site && eligible(site) && [HGCaptureSite(origin) isEqual:@"https://accounts.google.com"])
    verificationSites[id] = site;
}

NSString *activeIssuer(CefRefPtr<CefBrowser> browser) {
  if (closing || stopping || !browser || !browser->IsValid()) return nil;
  const int id = browser->GetIdentifier();
  auto found = verificationSites.find(id);
  if (found == verificationSites.end() || !verificationDocuments.contains(id)) return nil;
  auto frame = browser->GetMainFrame();
  if (!frame || !frame->IsValid() || ![found->second isEqual:HGCaptureSite(stringOf(frame->GetURL()))])
    return nil;
  auto eligible = owner_.oktaOrigin;
  return eligible && eligible(found->second) ? found->second : nil;
}

void endVerification(int id) {
  verificationDocuments.erase(id);
  if (owner_.dismissVerification) owner_.dismissVerification(id);
  loopbackPrompts.erase(id);
}

void verificationPage(int id, CefRefPtr<CefFrame> frame) {
  workspaceRedirects.erase(id);
  if (!verificationSites.contains(id)) return;
  endVerification(id);
  auto &site = verificationSites.at(id);
  if (![site isEqual:HGCaptureSite(stringOf(frame->GetURL()))]) {
    verificationSites.erase(id);
    return;
  }
  verificationDocuments[id] = ++nextVerificationDocument;
#ifdef HANGAR_FIXTURE
  if (getenv("HANGAR_WORKSPACE_FIXTURE") && [site isEqual:@"https://fictional-organization.okta.com"] &&
      [stringOf(frame->GetURL()) hasPrefix:@"https://fictional-organization.okta.com/login/verify-click/"]) {
    if ([stringOf(frame->GetURL()) hasSuffix:@"/loopback-reset"]) {
      auto context = browsers.at(id)->GetHost()->GetRequestContext();
      context->SetContentSetting(site.UTF8String, site.UTF8String,
          CEF_CONTENT_SETTING_TYPE_LOOPBACK_NETWORK, CEF_CONTENT_SETTING_VALUE_BLOCK);
    }
    // Send a click only to the hidden synthetic page. Never inspect an
    // identity provider's DOM or synthesize input for a live sign-in.
    auto self = CefRefPtr<PaneClient>(this);
    auto generation = verificationDocuments.at(id);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 350 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      if (!self->verificationDocuments.contains(id) || self->verificationDocuments.at(id) != generation ||
          !browsers.contains(id) || !self->activeIssuer(browsers.at(id))) return;
      CefMouseEvent event;
      event.x = 60; event.y = 30;
      browsers.at(id)->GetHost()->SendMouseClickEvent(event, MBT_LEFT, false, 1);
      browsers.at(id)->GetHost()->SendMouseClickEvent(event, MBT_LEFT, true, 1);
    });
  }
#endif
}

void requestVerification(CefRefPtr<CefBrowser> browser, NSString *site, NSString *link, void (^reply)(BOOL)) {
  auto verify = owner_.verifyRequest;
  if (!verify || !site || ![site isEqual:activeIssuer(browser)]) { reply(NO); return; }
  const int id = browser->GetIdentifier();
  const auto generation = verificationDocuments.at(id);
  auto self = CefRefPtr<PaneClient>(this);
  NSView *view = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
  verify(site, link, id, view.window, ^BOOL{
    auto current = self->verificationDocuments.find(id);
    return current != self->verificationDocuments.end() && current->second == generation &&
           [site isEqual:self->activeIssuer(browser)];
  }, reply);
}

void verifyLink(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, NSString *link) {
  NSString *site = activeIssuer(browser);
  if (!site || !frame || !frame->IsValid()) return;
  // An initial empty iframe can inherit the document's origin. Check every
  // ancestor, including the top page, before offering a native confirmation.
  for (auto f = frame; !f->IsMain();) {
    NSString *url = stringOf(f->GetURL());
    if (url.length && ![url isEqual:@"about:blank"] && ![site isEqual:HGCaptureSite(url)]) return;
    f = f->GetParent();
    if (!f || !f->IsValid()) return;
  }
  requestVerification(browser, site, link, ^(BOOL){});
}

bool askLoopback(CefRefPtr<CefBrowser> browser, uint64_t prompt, NSString *origin,
                 CefRefPtr<CefPermissionPromptCallback> callback) {
  NSString *site = activeIssuer(browser);
  const int id = browser->GetIdentifier();
  if (!site || ![site isEqual:HGCaptureSite(origin)] || loopbackPrompts.contains(id)) {
    callback->Continue(CEF_PERMISSION_RESULT_DISMISS);
    return true;
  }
  loopbackPrompts[id] = prompt;
  auto self = CefRefPtr<PaneClient>(this);
  requestVerification(browser, site, nil, ^(BOOL allowed) {
    auto it = self->loopbackPrompts.find(id);
    if (it == self->loopbackPrompts.end() || it->second != prompt) return;
    self->loopbackPrompts.erase(it);
    callback->Continue(allowed && [site isEqual:self->activeIssuer(browser)]
                       ? CEF_PERMISSION_RESULT_ACCEPT : CEF_PERMISSION_RESULT_DISMISS);
  });
  return true;
}

void OnDismissPermissionPrompt(CefRefPtr<CefBrowser> browser, uint64_t prompt,
                               cef_permission_request_result_t) override {
  int id = browser->GetIdentifier();
  auto it = loopbackPrompts.find(id);
  if (it == loopbackPrompts.end() || it->second != prompt) return;
  loopbackPrompts.erase(it);
  if (owner_.dismissVerification) owner_.dismissVerification(id);
}
