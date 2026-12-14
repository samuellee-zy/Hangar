#import "../chromium/Filters.h"

int main() {
  @autoreleasepool {
    NSString *list = @"[Adblock Plus 2.0]\n||ads.example.test^\nnews.example.test##.ad-banner";
    NSString *page = @"https://news.example.test/";
    for (NSNumber *deferred in @[ @NO, @YES ]) {
      NSError *error = nil;
      HGFilterRules *rules = [[HGFilterRules alloc] initWithList:list
                                                       deferred:deferred.boolValue
                                                          error:&error];
      if (!rules || error ||
          ![rules blocks:@"https://ads.example.test/pixel" source:page type:@"image"] ||
          [rules blocks:@"https://news.example.test/image" source:page type:@"image"] ||
          ![[rules stylesForURL:page] containsString:@".ad-banner"])
        return 1;
    }
    NSError *error = nil;
    if ([[HGFilterRules alloc] initWithList:@"invalid" deferred:NO error:&error] || !error)
      return 1;
    puts("Passed eager and deferred network and cosmetic rules, and invalid import rejection.");
    return 0;
  }
}
