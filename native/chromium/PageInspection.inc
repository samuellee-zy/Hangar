// Included in PaneClient. Every call originates in the host. A renderer only returns bounded DOM data.
struct Inspection {
  NSUInteger ticket = 0;
  int message = 0;
  enum Stage { idle, frame, world, installing, ready, reading } stage = idle;
  int context = 0;
  NSDictionary *snapshot = nil;
  CFAbsoluteTime started = 0, lastRead = 0;
};
std::map<int, Inspection> inspections;
NSUInteger nextTicket = 0;

bool trustedDocument(CefRefPtr<CefBrowser> browser) {
  auto frame = browser->GetMainFrame();
  if (!frame || !frame->IsValid()) return false;
  NSString *url = stringOf(frame->GetURL());
  return (owner_.trustedOrigin && owner_.trustedOrigin(url)) ||
    ((callPopups.contains(browser->GetIdentifier()) || teamsPopups.contains(browser->GetIdentifier())) &&
     [url isEqualToString:@"about:blank"]);
}
void sendInspection(CefRefPtr<CefBrowser> browser, Inspection::Stage stage,
                    const char *method, CefRefPtr<CefDictionaryValue> params = nullptr) {
  auto &state = inspections[browser->GetIdentifier()];
  state.stage = stage;
  state.started = CFAbsoluteTimeGetCurrent();
  state.message = browser->GetHost()->ExecuteDevToolsMethod(0,method,params);
  if (!state.message) state = Inspection();
}
CefRefPtr<CefDictionaryValue> expression(NSString *script, int context) {
  auto params = CefDictionaryValue::Create();
  params->SetString("expression", script.UTF8String);
  params->SetInt("contextId",context);
  params->SetBool("returnByValue",true);
  return params;
}
void Poll(CefRefPtr<CefBrowser> browser) {
  int id = browser->GetIdentifier();
  if (!owner_.inspectionScript.length || !trustedDocument(browser)) {inspections.erase(id); return;}
  auto &s = inspections[id];
  if (s.stage != Inspection::idle && s.stage != Inspection::ready && CFAbsoluteTimeGetCurrent()-s.started > 6) s = Inspection();
  if (s.stage == Inspection::idle) sendInspection(browser,Inspection::frame,"Page.getFrameTree");
  else if (s.stage == Inspection::ready) {
    // Only the first read of a new ticket authorizes disposal. A periodic
    // read may invalidate a pending check, but can never satisfy one.
    NSString *script = owner_.inspectionScript;
    script = [NSString stringWithFormat:@"((unloading) => %@)(%@)", script, s.ticket && !s.snapshot ? @"true" : @"false"];
    sendInspection(browser,Inspection::reading,"Runtime.evaluate",expression(script,s.context));
  }
}
void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser, int message, bool success,
                            const void *result,size_t size) override {
  auto it = inspections.find(browser->GetIdentifier());
  if (it == inspections.end() || it->second.message != message) return;
  auto &s=it->second;
  if (!success || size > 96*1024 || !trustedDocument(browser)) {s=Inspection();return;}
  NSData *data=[NSData dataWithBytes:result length:size];
  id decoded=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (![decoded isKindOfClass:NSDictionary.class] || decoded[@"exceptionDetails"]) {s=Inspection();return;}
  if (s.stage==Inspection::frame) {
    NSString *identifier=decoded[@"frameTree"][@"frame"][@"id"];
    if (![identifier isKindOfClass:NSString.class]) {s=Inspection();return;}
    auto params=CefDictionaryValue::Create();
    params->SetString("frameId",identifier.UTF8String);
    params->SetString("worldName","Hangar Workspace Reader");
    sendInspection(browser,Inspection::world,"Page.createIsolatedWorld",params);
  } else if (s.stage==Inspection::world) {
    s.context=[decoded[@"executionContextId"] intValue];
    if (!s.context || !owner_.inspectionLibrary.length) {s=Inspection();return;}
    sendInspection(browser,Inspection::installing,"Runtime.evaluate",expression(owner_.inspectionLibrary,s.context));
  } else if (s.stage==Inspection::installing) {
    s.stage=Inspection::ready; Poll(browser);
  } else if (s.stage==Inspection::reading) {
    id value=decoded[@"result"][@"value"];
    s.snapshot=[value isKindOfClass:NSDictionary.class] ? value : nil;
    s.lastRead=CFAbsoluteTimeGetCurrent();
    s.stage=Inspection::ready;
#ifdef HANGAR_FIXTURE
    // A hidden, loopback-only test window. Exercise Chromium's trusted click
    // path without sending mouse events to the user's desktop.
    bool videoClick = owner_.playXVideo && getenv("HANGAR_X_VIDEO_FIXTURE") &&
                      [s.snapshot[@"fixtureIndicator"] isEqual:@"x-video-test"];
    bool accountClick = getenv("HANGAR_WORKSPACE_FIXTURE") &&
                        [s.snapshot[@"fixtureIndicator"] isEqual:@"workspace-test"];
    if (videoClick || accountClick) {
      CefMouseEvent event;
      event.x = 60;
      event.y = 30;
      browser->GetHost()->SendMouseClickEvent(event, MBT_LEFT, false, 1);
      browser->GetHost()->SendMouseClickEvent(event, MBT_LEFT, true, 1);
    }
#endif
    id clip = s.snapshot[@"xVideo"];
    if (owner_.playXVideo && main && main->IsSame(browser) &&
        [clip isKindOfClass:NSDictionary.class] && [s.snapshot[@"origin"] isEqual:@"https://x.com"] &&
        [stringOf(browser->GetMainFrame()->GetURL()) hasPrefix:@"https://x.com/"]) {
      owner_.playXVideo(clip);
    }
  }
}
