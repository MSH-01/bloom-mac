// The window's own buttons and full screen.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>

static const CGFloat NUDGE = 6; // macOS leaves more room before the buttons than a bar this tall needs

static NSWindow *ours(NSWindow *w) { return w && !w.sheetParent && ![w isKindOfClass:NSPanel.class] && (w.styleMask & NSWindowStyleMaskResizable) ? w : nil; }

// macOS puts the buttons back whenever it lays the title bar out, so each is moved again as soon as that happens.
static void nudge(NSButton *b) {
    static NSMutableDictionary<NSNumber *, NSNumber *> *home;
    if (!home) home = [NSMutableDictionary new];
    if (!b || b.window.styleMask & NSWindowStyleMaskFullScreen) return;
    NSNumber *k = @(b.tag ?: (NSInteger)(uintptr_t)b);
    CGFloat x = b.frame.origin.x;
    if (home[k] && fabs(x - (home[k].doubleValue - NUDGE)) < 0.1) return;
    home[k] = @(x);
    [b setFrameOrigin:NSMakePoint(x - NUDGE, b.frame.origin.y)];
}
static void nudge_all(NSWindow *w) { for (int i = NSWindowCloseButton; i <= NSWindowZoomButton; i++) nudge([w standardWindowButton:i]); }

__attribute__((constructor)) static void watch(void) {
    NSNotificationCenter *c = NSNotificationCenter.defaultCenter;
    [c addObserverForName:NSWindowDidUpdateNotification object:nil queue:nil usingBlock:^(NSNotification *n) { NSWindow *w = ours(n.object); if (w) nudge_all(w); }];
    [c addObserverForName:NSWindowDidResizeNotification object:nil queue:nil usingBlock:^(NSNotification *n) { NSWindow *w = ours(n.object); if (w) nudge_all(w); }];
    // The title bar's own toolbar is empty and only there to make it tall. In full screen macOS would lay it, opaque, over ours.
    [c addObserverForName:NSWindowWillEnterFullScreenNotification object:nil queue:nil usingBlock:^(NSNotification *n) { ((NSWindow *)n.object).toolbar.visible = NO; }];
    [c addObserverForName:NSWindowWillExitFullScreenNotification object:nil queue:nil usingBlock:^(NSNotification *n) { ((NSWindow *)n.object).toolbar.visible = YES; }];
}

int32_t gr_full_screen(void) {
    for (NSWindow *w in NSApp.windows) if (ours(w) && w.isVisible) return (w.styleMask & NSWindowStyleMaskFullScreen) != 0;
    return 0;
}
void gr_test_full(void) { for (NSWindow *w in NSApp.windows) if (ours(w) && w.isVisible) { [w toggleFullScreen:nil]; return; } }

// ---------------------------------------------------------------- The flight between grid and viewer
uint64_t gr_now_us(void) { return (uint64_t)(CACurrentMediaTime() * 1e6); }
// Whether the Mac is set to reduce motion.
int32_t gr_calm(void) { return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? 1 : 0; }
