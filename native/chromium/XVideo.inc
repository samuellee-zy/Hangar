// Passive pass-through for X's first-party timeline responses in one browser.
// No additional timeline requests are made. Never handle request bodies,
// messages, authentication endpoints, third-party frames or arbitrary JSON.
static bool XTimelineRequest(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                             CefRefPtr<CefRequest> request) {
  if (!browser || browser->IsPopup() || !frame || !frame->IsMain() ||
      request->GetResourceType() != RT_XHR)
    return false;
  @autoreleasepool {
    NSString *document = stringOf(frame->GetURL());
    if (![document hasPrefix:@"https://x.com/"]) return false;
    NSString *page = [NSURLComponents componentsWithString:document].path;
    if ([page hasPrefix:@"/messages"] || [page hasPrefix:@"/i/chat"] || [page hasPrefix:@"/login"] ||
        [page hasPrefix:@"/i/flow"] || [page hasPrefix:@"/logout"] || [page hasPrefix:@"/settings"]) return false;
    NSURLComponents *url = [NSURLComponents componentsWithString:stringOf(request->GetURL())];
    if (![url.scheme isEqualToString:@"https"] || url.user || url.password || url.port) return false;
    NSString *path = url.percentEncodedPath;
    NSString *prefix = [url.host isEqualToString:@"x.com"] ? @"/i/api/graphql/" :
                       [url.host isEqualToString:@"api.x.com"] ? @"/graphql/" : nil;
    if (!prefix || ![path hasPrefix:prefix]) return false;
    NSArray<NSString *> *pieces = [[path substringFromIndex:prefix.length] componentsSeparatedByString:@"/"];
    if (pieces.count != 2 || !pieces.firstObject.length) return false;
    NSString *operation = pieces.lastObject;
    if (request->GetMethod() == "POST")
      return [operation isEqualToString:@"HomeTimeline"] || [operation isEqualToString:@"HomeLatestTimeline"];
    if (request->GetMethod() != "GET") return false;
    static NSSet<NSString *> *operations = [NSSet setWithArray:@[
      @"HomeTimeline", @"HomeLatestTimeline", @"TweetDetail", @"TweetResultByRestId",
      @"UserTweets", @"UserTweetsAndReplies", @"UserMedia", @"SearchTimeline",
      @"ListLatestTweetsTimeline", @"Bookmarks", @"Likes"
    ]];
    return [operations containsObject:operation];
  }
}

class XTimelineResponse final : public CefResponseFilter {
public:
  explicit XTimelineResponse(uint64_t generation) : generation(generation) {}
  const uint64_t generation;
  bool InitFilter() override { return true; }

  FilterStatus Filter(void *input, size_t length, size_t &consumed, void *output,
                      size_t capacity, size_t &written) override {
    consumed = written = std::min(length, capacity);
    if (written) {
      memcpy(output, input, written);
      if (bytes_.length + written > 4 * 1024 * 1024) bytes_ = nil;
      [bytes_ appendBytes:input length:written];
    }
    return RESPONSE_FILTER_DONE;
  }
  NSData *take() {
    NSData *value = bytes_;
    bytes_ = nil;
    return value;
  }

private:
  NSMutableData *bytes_ = [[NSMutableData alloc] init];
  IMPLEMENT_REFCOUNTING(XTimelineResponse);
};
