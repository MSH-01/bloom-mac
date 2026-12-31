// What the library needs from macOS: shooting data read in the background, pop-up menus, and the words written into exports.
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#include <time.h>

static NSString *str(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }
static uint64_t give(NSString *s, uint8_t *out, size_t cap) {
    const char *u = s.UTF8String; size_t n = strlen(u);
    if (n > cap) return 0;
    memcpy(out, u, n); return n;
}

// Clock time where the photo was taken, counted as if it were UTC, which is how cameras write it.
static long long camera_time(NSString *s) {
    struct tm t = { 0 };
    if (!s || sscanf(s.UTF8String, "%d:%d:%d %d:%d:%d", &t.tm_year, &t.tm_mon, &t.tm_mday, &t.tm_hour, &t.tm_min, &t.tm_sec) != 6 || t.tm_year < 1900) return 0;
    t.tm_year -= 1900; t.tm_mon -= 1;
    return timegm(&t);
}
int64_t lab_now(void) { NSDate *d = NSDate.date; return (int64_t)(d.timeIntervalSince1970 + [NSTimeZone.localTimeZone secondsFromGMTForDate:d]); }

static NSString *clean(NSString *s) {
    s = [[s ?: @"" stringByReplacingOccurrencesOfString:@"|" withString:@"/"] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

// "path\nwhen|camera|lens|width|height|bytes|ISO 500|f/2.8|1/30 s|18 mm"
static NSString *facts_of(NSString *path) {
    NSDictionary *file = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], (__bridge CFDictionaryRef)@{ (id)kCGImageSourceShouldCache : @NO });
    NSDictionary *d = src ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL)) : nil;
    if (src) CFRelease(src);
    NSDictionary *e = d[(id)kCGImagePropertyExifDictionary], *t = d[(id)kCGImagePropertyTIFFDictionary];
    long long when = camera_time(e[(id)kCGImagePropertyExifDateTimeOriginal]) ?: camera_time(t[(id)kCGImagePropertyTIFFDateTime]);
    if (!when && file.fileModificationDate) when = (long long)(file.fileModificationDate.timeIntervalSince1970 + [NSTimeZone.localTimeZone secondsFromGMTForDate:file.fileModificationDate]);
    double w = [d[(id)kCGImagePropertyPixelWidth] doubleValue], h = [d[(id)kCGImagePropertyPixelHeight] doubleValue];
    if ([d[(id)kCGImagePropertyOrientation] intValue] >= 5) { double x = w; w = h; h = x; }
    NSNumber *iso = [e[(id)kCGImagePropertyExifISOSpeedRatings] firstObject], *f = e[(id)kCGImagePropertyExifFNumber], *s = e[(id)kCGImagePropertyExifExposureTime], *mm = e[(id)kCGImagePropertyExifFocalLength], *ev = e[(id)kCGImagePropertyExifExposureBiasValue];
    double sec = s.doubleValue;
    NSDictionary *g = d[(id)kCGImagePropertyGPSDictionary]; NSNumber *lat = g[(id)kCGImagePropertyGPSLatitude], *lon = g[(id)kCGImagePropertyGPSLongitude];
    NSString *at = @"|";
    // Cameras without a fix write 0, 0, in the sea off Africa.
    if ([lat isKindOfClass:NSNumber.class] && [lon isKindOfClass:NSNumber.class] && lat.doubleValue <= 90 && lon.doubleValue <= 180 && (lat.doubleValue != 0 || lon.doubleValue != 0))
        at = [NSString stringWithFormat:@"%.6f|%.6f", [g[(id)kCGImagePropertyGPSLatitudeRef] isEqual:@"S"] ? -lat.doubleValue : lat.doubleValue, [g[(id)kCGImagePropertyGPSLongitudeRef] isEqual:@"W"] ? -lon.doubleValue : lon.doubleValue];
    return [NSString stringWithFormat:@"%@\n%lld|%@|%@|%.0f|%.0f|%llu|%@|%@|%@|%@|%@|%@", path, when, clean(t[(id)kCGImagePropertyTIFFModel]), clean(e[(id)kCGImagePropertyExifLensModel]), w, h, file.fileSize,
        iso ? [NSString stringWithFormat:@"ISO %@", iso] : @"", f ? [NSString stringWithFormat:@"f/%.1f", f.doubleValue] : @"",
        sec > 0 ? (sec < 0.4 ? [NSString stringWithFormat:@"1/%.0f s", 1 / sec] : [NSString stringWithFormat:@"%.1f s", sec]) : @"", mm ? [NSString stringWithFormat:@"%.0f mm", mm.doubleValue] : @"", ev ? [NSString stringWithFormat:fabs(ev.doubleValue) < 0.05 ? @"0" : @"%+.1f", ev.doubleValue] : @"", at];
}

static NSOperationQueue *readers;
static NSMutableArray<NSString *> *known;
void lab_facts_ask(const uint8_t *p, size_t n) {
    if (!readers) { readers = [NSOperationQueue new]; readers.maxConcurrentOperationCount = 4; readers.qualityOfService = NSQualityOfServiceUtility; known = [NSMutableArray new]; }
    NSString *path = str(p, n);
    [readers addOperationWithBlock:^{ @autoreleasepool { NSString *s = facts_of(path); @synchronized(known) { [known addObject:s]; } } }];
}
// The next finished answer, or 0 when none is waiting.
uint64_t lab_facts_take(uint8_t *out, size_t cap) {
    if (!known) return 0;
    NSString *s = nil;
    @synchronized(known) { s = known.lastObject; if (s) [known removeLastObject]; }
    return s ? give(s, out, cap) : 0;
}

// ---------------------------------------------------------------- Menus
@interface LabMenu : NSObject { @public NSInteger picked; } @end
@implementation LabMenu
- (void)pick:(NSMenuItem *)i { picked = i.tag; }
@end

// A walk names the item to choose. The menu opens for real, and is answered from inside its own loop.
static NSString *test_pick;
void lab_test_pick(const uint8_t *p, size_t n) { test_pick = str(p, n); }
static NSMenuItem *find_item(NSMenu *m, NSString *title) {
    for (NSMenuItem *i in m.itemArray) {
        if (!i.submenu && i.enabled && [i.title isEqualToString:title]) return i;
        NSMenuItem *in = i.submenu ? find_item(i.submenu, title) : nil; if (in) return in;
    }
    return nil;
}

// One item a line: "-" divides, "#" is a heading, "*" is ticked, "!" can't be chosen, and a tab puts it under the item above.
// Answers with the line chosen, or -1.
int32_t lab_menu(const uint8_t *p, size_t n) {
    if (getenv("GR_LABTEST") && !test_pick) return -1; // a walk has nobody to close it
    LabMenu *to = [LabMenu new]; to->picked = -1;
    NSMenu *top = [NSMenu new]; top.autoenablesItems = NO;
    NSMenuItem *last = nil;
    NSInteger line = 0;
    for (NSString *raw in [str(p, n) componentsSeparatedByString:@"\n"]) {
        NSString *s = raw; NSMenu *into = top;
        if ([s hasPrefix:@"\t"] && last) {
            s = [s substringFromIndex:1];
            if (!last.submenu) { last.submenu = [NSMenu new]; last.submenu.autoenablesItems = NO; last.action = nil; }
            into = last.submenu;
        }
        if ([s isEqualToString:@"-"]) { [into addItem:NSMenuItem.separatorItem]; line++; continue; }
        BOOL ticked = [s hasPrefix:@"*"], head = [s hasPrefix:@"#"], off = [s hasPrefix:@"!"];
        if (ticked || head || off) s = [s substringFromIndex:1];
        NSMenuItem *i = head ? [NSMenuItem sectionHeaderWithTitle:s] : [[NSMenuItem alloc] initWithTitle:s action:@selector(pick:) keyEquivalent:@""];
        if (!head) { i.target = to; i.tag = line; i.state = ticked ? NSControlStateValueOn : NSControlStateValueOff; i.enabled = !off; }
        [into addItem:i];
        if (into == top) last = i;
        line++;
    }
    if (test_pick) {
        NSTimer *t = [NSTimer timerWithTimeInterval:0.15 repeats:NO block:^(NSTimer *x) {
            NSMenuItem *i = find_item(top, test_pick);
            if (i) [to pick:i]; else NSLog(@"gr: failed: no menu item called %@", test_pick);
            test_pick = nil; [top cancelTrackingWithoutAnimation];
        }];
        [NSRunLoop.currentRunLoop addTimer:t forMode:NSRunLoopCommonModes];
    }
    [top popUpMenuPositioningItem:nil atLocation:NSEvent.mouseLocation inView:nil];
    return (int32_t)to->picked;
}

// ---------------------------------------------------------------- Words for exports
static NSMutableDictionary<NSString *, NSDictionary *> *said;
// Caption, keywords (one a line) and stars for a photo, kept until its export is written.
void lab_say(const uint8_t *p, size_t pn, const uint8_t *cap, size_t cn, const uint8_t *words, size_t wn, int32_t stars) {
    static dispatch_once_t once; dispatch_once(&once, ^{ said = [NSMutableDictionary new]; });
    NSString *w = str(words, wn);
    @synchronized(said) { said[str(p, pn)] = @{ @"caption" : str(cap, cn), @"words" : w.length ? [w componentsSeparatedByString:@"\n"] : @[], @"stars" : @(stars) }; }
}
void library_describe(NSString *path, NSMutableDictionary *meta) {
    if (!said || !path) return;
    NSDictionary *d; @synchronized(said) { d = said[path]; }
    if (!d) return;
    NSMutableDictionary *iptc = [meta[(id)kCGImagePropertyIPTCDictionary] mutableCopy] ?: [NSMutableDictionary new];
    NSMutableDictionary *tiff = [meta[(id)kCGImagePropertyTIFFDictionary] mutableCopy] ?: [NSMutableDictionary new];
    if ([d[@"caption"] length]) { iptc[(id)kCGImagePropertyIPTCCaptionAbstract] = d[@"caption"]; tiff[(id)kCGImagePropertyTIFFImageDescription] = d[@"caption"]; }
    if ([d[@"words"] count]) iptc[(id)kCGImagePropertyIPTCKeywords] = d[@"words"];
    if ([d[@"stars"] intValue] > 0) iptc[(id)kCGImagePropertyIPTCStarRating] = d[@"stars"];
    if (iptc.count) meta[(id)kCGImagePropertyIPTCDictionary] = iptc;
    meta[(id)kCGImagePropertyTIFFDictionary] = tiff;
}

// ---------------------------------------------------------------- Right clicks
// The window toolkit drops these, so they are caught here: x << 32 | y from the top left, or 0.
// The pointer is said to move there first, and the click is held back a moment, so the app knows what is beneath it.
static uint64_t right_at; static NSTimeInterval right_when; static BOOL right_down;
uint64_t lab_right_click(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskRightMouseDown | NSEventMaskRightMouseUp | NSEventMaskLeftMouseDown | NSEventMaskLeftMouseUp handler:^NSEvent *(NSEvent *e) {
            BOOL left = e.type == NSEventTypeLeftMouseDown || e.type == NSEventTypeLeftMouseUp;
            if (e.type == NSEventTypeLeftMouseDown && !(e.modifierFlags & NSEventModifierFlagControl)) { right_down = NO; return e; }
            if (e.type == NSEventTypeLeftMouseUp && !right_down) return e;
            NSView *v = e.window.contentView;
            if (e.type == NSEventTypeRightMouseDown || e.type == NSEventTypeLeftMouseDown) {
                NSPoint p = [v convertPoint:e.locationInWindow fromView:nil];
                if (!v || !NSPointInRect(p, v.bounds)) return e;
                float y = v.isFlipped ? p.y : v.bounds.size.height - p.y;
                right_at = (uint64_t)fmax(p.x, 0) << 32 | (uint64_t)fmax(y, 1);
                right_when = NSProcessInfo.processInfo.systemUptime;
                right_down = left;
                [NSApp postEvent:[NSEvent mouseEventWithType:NSEventTypeMouseMoved location:e.locationInWindow modifierFlags:0 timestamp:right_when windowNumber:e.windowNumber context:nil eventNumber:0 clickCount:0 pressure:0] atStart:YES];
            } else right_down = NO;
            return left ? nil : e;
        }];
    });
    if (!right_at || NSProcessInfo.processInfo.systemUptime - right_when < 0.03) return 0;
    uint64_t r = right_at; right_at = 0;
    return r;
}
