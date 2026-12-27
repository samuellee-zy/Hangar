#import "../chromium/Chromium.h"
#include <cmath>
#include <cstdio>

// Link against Chromium.o, Filters.o and cef-wrapper.a from the release build,
// with the Cocoa, AVFoundation and JavaScriptCore frameworks. This check runs without a window.
@interface HGChromiumView (ViewportContract)
- (void)attachBrowserView:(NSView *)browserView;
@end

int main() {
  @autoreleasepool {
    HGChromiumView *pane = [[HGChromiumView alloc] initWithFrame:NSMakeRect(0, 0, 900.5, 650.5)];
    NSView *browser = [[NSView alloc] initWithFrame:NSZeroRect];
    [pane addSubview:browser];
    [pane attachBrowserView:browser];

    // Exercise successive Retina half-points along both axes, including reversals
    // before an animation reaches its endpoint.
    for (int cycle = 0; cycle < 24; ++cycle) {
      int steps = cycle % 2 ? 25 : 11;
      for (int i = 0; i <= 2 * steps; ++i) {
        CGFloat offset = (steps - std::abs(steps - i)) * 0.5;
        NSSize size = NSMakeSize(900.5 - offset, 650.5 + offset);
        [pane setFrameSize:size];
        NSRect expected = NSMakeRect(0, 0, std::ceil(size.width), std::ceil(size.height));
        if (!NSEqualRects(browser.frame, expected)) {
          NSLog(@"Chromium frame %@ did not cover pane %@ at whole-point boundaries",
                NSStringFromRect(browser.frame), NSStringFromSize(size));
          return 1;
        }
      }
    }
    NSRect visible = browser.frame;
    for (NSValue *folded in @[[NSValue valueWithSize:NSMakeSize(0, 600)],
                              [NSValue valueWithSize:NSMakeSize(400, 0)]]) {
      [pane setFrameSize:folded.sizeValue];
      if (!NSEqualRects(browser.frame, visible)) return 1;
    }
    [pane setFrameSize:NSMakeSize(170.5, 240.5)];
    if (!NSEqualRects(browser.frame, NSMakeRect(0, 0, 171, 241))) return 1;
    puts("Chromium viewport passed fractional resizing, folding and interrupted reversals.");
  }
  return 0;
}
