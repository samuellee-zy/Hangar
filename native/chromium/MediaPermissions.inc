// Accessed on the CEF UI (AppKit main) thread.
constexpr uint32_t microphone = CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE;
constexpr uint32_t camera = CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE;
constexpr struct {
  uint32_t bit;
  cef_content_setting_types_t setting;
} captureDevices[] = {{microphone, CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC},
                      {camera, CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA}};

struct CaptureRequest {
  uint64_t id;
  int browserID;
  CefRefPtr<CefFrame> frame;
  CefRefPtr<CefRequestContext> context;
  NSString *site;
  NSString *topSite;
  uint32_t requested;
  CefRefPtr<CefMediaAccessCallback> callback;
  __weak HGChromiumView *owner;
  __weak NSWindow *window;
  NSAlert *sheet = nil;
  uint32_t prompted = 0;

  bool sameSite(const CaptureRequest &other) const {
    return context->IsSame(other.context) && [site isEqual:other.site] &&
           [topSite isEqual:other.topSite];
  }

  // CEF requires the full requested mask or cancellation for getUserMedia.
  std::optional<uint32_t> missing() const {
    auto policy = owner.allowMediaPrompt;
    if (stopping || !window || !frame->IsValid() || !policy || !policy(site))
      return std::nullopt;
    uint32_t ask = 0;
    for (auto [bit, setting] : captureDevices) {
      if (!(requested & bit)) continue;
      auto os = [AVCaptureDevice authorizationStatusForMediaType:bit == microphone ? AVMediaTypeAudio : AVMediaTypeVideo];
      if (os == AVAuthorizationStatusDenied || os == AVAuthorizationStatusRestricted) return std::nullopt;
      auto value = context->GetContentSetting(site.UTF8String, topSite.UTF8String, setting);
      if (value == CEF_CONTENT_SETTING_VALUE_BLOCK) return std::nullopt;
      if (value != CEF_CONTENT_SETTING_VALUE_ALLOW) ask |= bit;
    }
    return ask;
  }
};

uint64_t nextCaptureID = 0;
std::list<CaptureRequest> pendingCapture;

void endCaptureSheet(const CaptureRequest &r) {
  if (r.sheet) [r.window endSheet:r.sheet.window returnCode:NSModalResponseCancel];
}

void refreshCaptureRequests();

void answerCapture(uint64_t id, NSModalResponse result) {
  auto it = std::find_if(pendingCapture.begin(), pendingCapture.end(),
                         [id](const auto &r) { return r.id == id; });
  if (it == pendingCapture.end()) return; // The presenting document went away.
  CaptureRequest presenter = *it;
  pendingCapture.erase(it);
  auto missing = presenter.missing();
  if (result == NSAlertFirstButtonReturn && missing && !(*missing & ~presenter.prompted)) {
    for (auto [bit, setting] : captureDevices)
      if (*missing & bit)
        presenter.context->SetContentSetting(presenter.site.UTF8String, presenter.topSite.UTF8String,
                                             setting, CEF_CONTENT_SETTING_VALUE_ALLOW);
    // Read back the effective settings, including managed policy.
    if (presenter.missing() == 0) presenter.callback->Continue(presenter.requested);
    else presenter.callback->Cancel();
  } else {
    presenter.callback->Cancel();
    // A single "Not now" answers all equivalent requests already waiting.
    if (result != NSAlertFirstButtonReturn) {
      std::erase_if(pendingCapture, [&](const auto &r) {
        if (!r.sameSite(presenter) || r.missing() != presenter.prompted) return false;
        r.callback->Cancel();
        return true;
      });
    }
  }
  refreshCaptureRequests();
}

void refreshCaptureRequests() {
  for (auto it = pendingCapture.begin(); it != pendingCapture.end();) {
    auto &r = *it;
    auto missing = r.missing();
    if (!missing || !*missing) {
      CaptureRequest done = r;
      it = pendingCapture.erase(it);
      endCaptureSheet(done);
      if (missing) done.callback->Continue(done.requested);
      else done.callback->Cancel();
      continue;
    }
    ++it;
    if (r.sheet) continue;
    // Queue overlapping device requests too, so a pending mic approval can
    // reduce a later mic + camera sheet to just camera.
    if (std::any_of(pendingCapture.begin(), pendingCapture.end(), [&](const auto &other) {
          return other.sheet && (r.sameSite(other) || r.window == other.window);
        })) continue;
    r.prompted = *missing;
    r.sheet = [[NSAlert alloc] init];
    NSString *devices = *missing == microphone ? @"microphone" :
                        *missing == camera ? @"camera" : @"microphone and camera";
    r.sheet.messageText = [NSString stringWithFormat:@"Allow %@ to use your %@?", r.site, devices];
    [r.sheet addButtonWithTitle:@"Always allow for this site"];
    [r.sheet addButtonWithTitle:@"Not now"].keyEquivalent = @"\e";
    uint64_t id = r.id;
    [r.sheet beginSheetModalForWindow:r.window completionHandler:^(NSModalResponse result) {
      answerCapture(id, result);
    }];
  }
}

template <typename Matches>
void cancelCaptureRequests(Matches matches) {
  std::list<CaptureRequest> cancelled;
  for (auto it = pendingCapture.begin(); it != pendingCapture.end();) {
    auto current = it++;
    if (matches(*current)) cancelled.splice(cancelled.end(), pendingCapture, current);
  }
  for (auto &r : cancelled) {
    endCaptureSheet(r);
    r.callback->Cancel();
  }
  if (!cancelled.empty()) refreshCaptureRequests();
}

void cancelBrowserCapture(int browserID, CefRefPtr<CefFrame> frame = nullptr) {
  cancelCaptureRequests([&](const auto &r) {
    return r.browserID == browserID && (!frame || frame->IsMain() ||
                                       frame->GetIdentifier() == r.frame->GetIdentifier());
  });
}
