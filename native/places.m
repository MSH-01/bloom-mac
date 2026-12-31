// The map in Places: Apple's own map view laid over the picture area, with our pins, label and overview on it.
// Bloom keeps what is chosen and where photos are; the map only reports what was done to it, through lab_map_take.
#import <AppKit/AppKit.h>
#import <MapKit/MapKit.h>
#import <CoreLocation/CoreLocation.h>

static NSString *str(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }
static NSString *const SEP = @"\x1f"; // between fields; lines are records

static NSMutableArray<NSString *> *news; // main thread only, like everything here
static void tell(NSString *s) { if (!news) news = [NSMutableArray new]; [news addObject:s]; }
static NSString *flat(NSString *s) { return [[[s ?: @"" stringByReplacingOccurrencesOfString:@"\n" withString:@" "] stringByReplacingOccurrencesOfString:SEP withString:@" "] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]; }

// ---------------------------------------------------------------- Pins

// Every photo at one exact spot.
@interface GRPin : NSObject <MKAnnotation>
@property (nonatomic) CLLocationCoordinate2D coordinate;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSArray<NSString *> *paths;
@end
@implementation GRPin
@end

enum { RED, PURPLE };
// A glossy ball on a steel needle, standing in the map with its shadow to the right, as Aperture's were.
static NSImage *pin_picture(int color, BOOL lit, NSUInteger count) {
    static NSCache *made; if (!made) made = [NSCache new];
    NSString *key = [NSString stringWithFormat:@"%d %d %lu", color, lit, (unsigned long)count];
    NSImage *had = [made objectForKey:key]; if (had) return had;
    CGFloat ball = count > 1 ? (count > 99 ? 25 : 21) : 14, needle = 13, w = 44, h = 44;
    NSImage *im = [NSImage imageWithSize:NSMakeSize(w, h) flipped:NO drawingHandler:^BOOL(NSRect r) {
        CGFloat x = w / 2, foot = 4;
        NSRect b = NSMakeRect(x - ball / 2, foot + needle - 2, ball, ball);
        NSColor *top = color == PURPLE ? [NSColor colorWithSRGBRed:0.74 green:0.56 blue:0.96 alpha:1] : [NSColor colorWithSRGBRed:1.0 green:0.45 blue:0.38 alpha:1];
        NSColor *low = color == PURPLE ? [NSColor colorWithSRGBRed:0.38 green:0.16 blue:0.66 alpha:1] : [NSColor colorWithSRGBRed:0.72 green:0.06 blue:0.06 alpha:1];
        // Its shadow, lying on the map from the foot of the needle.
        [NSGraphicsContext saveGraphicsState];
        NSShadow *soft = [NSShadow new]; soft.shadowBlurRadius = 3; soft.shadowOffset = NSMakeSize(0, -100); soft.shadowColor = [NSColor colorWithWhite:0 alpha:0.42]; [soft set];
        NSBezierPath *cast = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x + 1, 102, 13, 6)]; [NSColor.blackColor setFill]; [cast fill];
        [NSGraphicsContext restoreGraphicsState];
        [[[NSGradient alloc] initWithColors:@[ [NSColor colorWithWhite:0.45 alpha:1], [NSColor colorWithWhite:0.97 alpha:1], [NSColor colorWithWhite:0.38 alpha:1] ]] drawInRect:NSMakeRect(x - 1.25, foot, 2.5, needle) angle:0];
        if (lit) { [[NSColor colorWithWhite:1 alpha:1] setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(b, -2, -2)] fill]; }
        NSBezierPath *face = [NSBezierPath bezierPathWithOvalInRect:b];
        [[[NSGradient alloc] initWithStartingColor:top endingColor:low] drawInBezierPath:face relativeCenterPosition:NSMakePoint(-0.3, 0.42)];
        [[low colorWithAlphaComponent:0.9] setStroke]; face.lineWidth = 0.75; [face stroke];
        CGFloat g = ball * 0.34;
        NSRect shine = NSMakeRect(b.origin.x + ball * 0.2, NSMaxY(b) - g * 0.72 - ball * 0.1, g, g * 0.62);
        [[NSColor colorWithWhite:1 alpha:0.62] setFill]; [[NSBezierPath bezierPathWithOvalInRect:shine] fill];
        if (count > 1) {
            NSString *n = count > 999 ? @"999+" : [NSString stringWithFormat:@"%lu", (unsigned long)count];
            NSShadow *under = [NSShadow new]; under.shadowOffset = NSMakeSize(0, 1); under.shadowColor = [NSColor colorWithWhite:0 alpha:0.35];
            NSDictionary *a = @{ NSFontAttributeName : [NSFont systemFontOfSize:n.length > 2 ? 9 : 11 weight:NSFontWeightBold], NSForegroundColorAttributeName : NSColor.whiteColor, NSShadowAttributeName : under };
            NSSize s = [n sizeWithAttributes:a];
            [n drawAtPoint:NSMakePoint(NSMidX(b) - s.width / 2, NSMidY(b) - s.height / 2) withAttributes:a];
        }
        return YES;
    }];
    [made setObject:im forKey:key];
    return im;
}

static NSArray<NSString *> *paths_of(id<MKAnnotation> a) {
    if ([a isKindOfClass:GRPin.class]) return ((GRPin *)a).paths;
    if (![a isKindOfClass:MKClusterAnnotation.class]) return @[];
    NSMutableArray *all = [NSMutableArray new];
    for (id<MKAnnotation> m in ((MKClusterAnnotation *)a).memberAnnotations) [all addObjectsFromArray:paths_of(m)];
    return all;
}

@interface GRPinView : MKAnnotationView @end
@implementation GRPinView
- (instancetype)initWithAnnotation:(id<MKAnnotation>)a reuseIdentifier:(NSString *)i {
    self = [super initWithAnnotation:a reuseIdentifier:i];
    self.canShowCallout = NO; self.collisionMode = MKAnnotationViewCollisionModeCircle;
    return self;
}
@end

// ---------------------------------------------------------------- The label over a pin

@interface GRLabel : NSView { @public NSString *name, *count; BOOL arrow; } @end
@implementation GRLabel
- (NSDictionary *)font:(CGFloat)s weight:(NSFontWeight)w { return @{ NSFontAttributeName : [NSFont systemFontOfSize:s weight:w], NSForegroundColorAttributeName : NSColor.whiteColor }; }
- (void)fit {
    CGFloat w = MAX([name sizeWithAttributes:[self font:12 weight:NSFontWeightBold]].width, [count sizeWithAttributes:[self font:10.5 weight:NSFontWeightSemibold]].width);
    [self setFrameSize:NSMakeSize(ceil(MIN(w, 220)) + 24 + (arrow ? 22 : 0), 46)];
    self.needsDisplay = YES;
}
- (NSRect)button { return NSMakeRect(self.bounds.size.width - 27, 17, 18, 18); }
- (void)drawRect:(NSRect)r {
    NSRect b = NSMakeRect(1, 8, self.bounds.size.width - 2, 37);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:b xRadius:6 yRadius:6];
    CGFloat x = NSMidX(b);
    NSBezierPath *tail = [NSBezierPath new]; [tail moveToPoint:NSMakePoint(x - 8, 8.5)]; [tail lineToPoint:NSMakePoint(x, 1)]; [tail lineToPoint:NSMakePoint(x + 8, 8.5)]; [tail closePath];
    [[NSColor colorWithWhite:0.09 alpha:0.92] setFill]; [p fill]; [tail fill];
    [NSGraphicsContext saveGraphicsState]; [p addClip];
    [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:1 alpha:0.17] endingColor:[NSColor colorWithWhite:1 alpha:0.05]] drawInRect:NSMakeRect(1, 26, b.size.width, 19) angle:-90];
    [NSGraphicsContext restoreGraphicsState];
    NSMutableParagraphStyle *mid = [NSMutableParagraphStyle new]; mid.alignment = NSTextAlignmentCenter; mid.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableDictionary *big = [self font:12 weight:NSFontWeightBold].mutableCopy, *small = [self font:10.5 weight:NSFontWeightSemibold].mutableCopy;
    big[NSParagraphStyleAttributeName] = small[NSParagraphStyleAttributeName] = mid;
    CGFloat w = self.bounds.size.width - 20 - (arrow ? 22 : 0);
    [name drawInRect:NSMakeRect(10, 26, w, 16) withAttributes:big];
    [count drawInRect:NSMakeRect(10, 11, w, 14) withAttributes:small];
    if (arrow) {
        NSRect o = [self button];
        NSBezierPath *ball = [NSBezierPath bezierPathWithOvalInRect:o];
        [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:0.45 green:0.68 blue:0.98 alpha:1] endingColor:[NSColor colorWithSRGBRed:0.12 green:0.36 blue:0.78 alpha:1]] drawInBezierPath:ball angle:-90];
        [NSColor.whiteColor set]; ball.lineWidth = 1.25; [ball stroke];
        NSBezierPath *a = [NSBezierPath new]; a.lineWidth = 1.75; a.lineCapStyle = NSLineCapStyleRound; a.lineJoinStyle = NSLineJoinStyleRound;
        CGFloat cx = NSMidX(o), cy = NSMidY(o);
        [a moveToPoint:NSMakePoint(cx - 4, cy)]; [a lineToPoint:NSMakePoint(cx + 4, cy)]; [a moveToPoint:NSMakePoint(cx + 1, cy + 3.2)]; [a lineToPoint:NSMakePoint(cx + 4.2, cy)]; [a lineToPoint:NSMakePoint(cx + 1, cy - 3.2)]; [a stroke];
    }
}
- (NSView *)hitTest:(NSPoint)p { NSPoint q = [self convertPoint:p fromView:self.superview]; return arrow && NSPointInRect(q, NSInsetRect([self button], -5, -5)) ? self : nil; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)mouseDown:(NSEvent *)e { }
- (void)mouseUp:(NSEvent *)e { [NSNotificationCenter.defaultCenter postNotificationName:@"GRCloser" object:self]; }
@end

// ---------------------------------------------------------------- The map

@interface GRMap : MKMapView { @public NSView *band; NSPoint from; NSSize off; MKAnnotationView *held; BOOL moving; void (^dropped)(GRPin *); void (^pulled)(void); } @end
@implementation GRMap
// Holding Command, a box dragged over the map is what it zooms in to.
// While pins are being moved, a pin follows the pointer at once; MapKit's own way wants it held still first, and pans the map otherwise.
- (NSView *)hitTest:(NSPoint)p {
    NSView *v = [super hitTest:p]; if (!v || NSApp.currentEvent.type != NSEventTypeLeftMouseDown) return v;
    BOOL mine = NSEvent.modifierFlags & NSEventModifierFlagCommand || (moving && [self pinAt:[self convertPoint:p fromView:self.superview]]);
    self.scrollEnabled = !mine; // its panning would hear the same drag, and take the map along
    return mine ? self : v;
}
- (MKAnnotationView *)pinAt:(NSPoint)p {
    MKAnnotationView *best = nil; double near = 20;
    for (id<MKAnnotation> a in [self annotationsInMapRect:self.visibleMapRect]) {
        MKAnnotationView *v = [a isKindOfClass:GRPin.class] ? [self viewForAnnotation:(id<MKAnnotation>)a] : nil; if (!v) continue;
        NSPoint foot = [self convertCoordinate:a.coordinate toPointToView:self]; double up = self.isFlipped ? -1 : 1;
        double d = hypot(p.x - foot.x, p.y - (foot.y + up * 16)); if (d < near) { near = d; best = v; }
    }
    return best;
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint at = [self convertPoint:e.locationInWindow fromView:nil];
    if (moving && !(e.modifierFlags & NSEventModifierFlagCommand) && (held = [self pinAt:at])) { NSPoint foot = [self convertCoordinate:held.annotation.coordinate toPointToView:self]; from = at; off = NSMakeSize(foot.x - at.x, foot.y - at.y); return; }
    if (!(e.modifierFlags & NSEventModifierFlagCommand)) { [super mouseDown:e]; return; }
    from = [self convertPoint:e.locationInWindow fromView:nil];
    band = [NSView new]; band.wantsLayer = YES; band.layer.borderWidth = 1.5; band.layer.borderColor = NSColor.systemRedColor.CGColor; band.layer.backgroundColor = [NSColor.systemRedColor colorWithAlphaComponent:0.12].CGColor;
    [self addSubview:band];
}
- (NSRect)box:(NSEvent *)e { NSPoint p = [self convertPoint:e.locationInWindow fromView:nil]; return NSMakeRect(MIN(p.x, from.x), MIN(p.y, from.y), fabs(p.x - from.x), fabs(p.y - from.y)); }
- (void)mouseDragged:(NSEvent *)e {
    if (held) { NSPoint p = [self convertPoint:e.locationInWindow fromView:nil]; ((GRPin *)held.annotation).coordinate = [self convertPoint:NSMakePoint(p.x + off.width, p.y + off.height) toCoordinateFromView:self]; if (pulled) pulled(); return; }
    if (band) band.frame = [self box:e]; else [super mouseDragged:e];
}
- (void)mouseUp:(NSEvent *)e {
    self.scrollEnabled = YES;
    if (held) { GRPin *a = (GRPin *)held.annotation; held = nil; NSPoint p = [self convertPoint:e.locationInWindow fromView:nil]; if (hypot(p.x - from.x, p.y - from.y) > 2 && dropped) dropped(a); return; }
    if (!band) { [super mouseUp:e]; return; }
    NSRect b = [self box:e]; [band removeFromSuperview]; band = nil;
    if (b.size.width > 8 && b.size.height > 8) [self setRegion:[self convertRect:b toRegionFromView:self] animated:YES];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
@end

// The overview in the corner: where the map is looking, as a red box that can be dragged.
@interface GRFrame : NSView { @public NSRect box; void (^moved)(NSPoint, BOOL); NSPoint off; } @end
@implementation GRFrame
- (void)drawRect:(NSRect)r {
    [[NSColor colorWithWhite:0 alpha:0.55] setStroke]; NSFrameRectWithWidth(self.bounds, 1);
    NSRect b = NSInsetRect(NSIntersectionRect(NSInsetRect(box, -1, -1), NSInsetRect(self.bounds, 2, 2)), 0.75, 0.75);
    [[NSColor.systemRedColor colorWithAlphaComponent:0.13] setFill]; [NSBezierPath fillRect:b];
    [[NSColor colorWithSRGBRed:0.86 green:0.12 blue:0.1 alpha:1] setStroke]; NSBezierPath *p = [NSBezierPath bezierPathWithRect:b]; p.lineWidth = 1.5; [p stroke];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (NSView *)hitTest:(NSPoint)p { return NSPointInRect([self convertPoint:p fromView:self.superview], self.bounds) ? self : nil; }
- (void)mouseDown:(NSEvent *)e { NSPoint p = [self convertPoint:e.locationInWindow fromView:nil]; NSPoint c = NSMakePoint(NSMidX(box), NSMidY(box)); off = NSPointInRect(p, NSInsetRect(box, -4, -4)) ? NSMakePoint(c.x - p.x, c.y - p.y) : NSZeroPoint; [self mouseDragged:e]; }
- (void)mouseDragged:(NSEvent *)e { NSPoint p = [self convertPoint:e.locationInWindow fromView:nil]; if (moved) moved(NSMakePoint(p.x + off.x, p.y + off.y), NO); }
- (void)mouseUp:(NSEvent *)e { if (moved) moved(NSZeroPoint, YES); }
@end

@interface GRWorld : NSObject <MKMapViewDelegate, MKLocalSearchCompleterDelegate> {
@public
    NSView *room; GRMap *map; GRLabel *label; MKMapView *over; GRFrame *frame; NSView *corner;
    NSArray<GRPin *> *pins; NSSet<NSString *> *chosen; NSString *focus; GRPin *want;
    MKLocalSearchCompleter *hints; NSArray<MKLocalSearchCompletion *> *found; MKLocalSearch *search; NSUInteger asked;
    CLGeocoder *namer; NSMutableArray<NSArray *> *queue; BOOL naming; double next_name;
    BOOL moving, steering, fitted; int kind, labels, dark;
    NSArray<NSString *> *near;
}
@end

static GRWorld *world;

@implementation GRWorld
- (instancetype)init {
    self = [super init];
    room = [NSView new]; room.wantsLayer = YES; room.layer.masksToBounds = YES;
    map = [[GRMap alloc] initWithFrame:NSMakeRect(0, 0, 600, 400)];
    map.delegate = self; map.showsCompass = NO; map.showsZoomControls = NO; map.pitchEnabled = NO; map.rotateEnabled = NO;
    map.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [map registerClass:GRPinView.class forAnnotationViewWithReuseIdentifier:@"pin"];
    [map registerClass:GRPinView.class forAnnotationViewWithReuseIdentifier:MKMapViewDefaultClusterAnnotationViewReuseIdentifier];
    [room addSubview:map];
    label = [GRLabel new]; label.hidden = YES; label.wantsLayer = YES; [room addSubview:label];
    corner = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 168, 124)]; corner.hidden = YES; corner.wantsLayer = YES;
    corner.shadow = [NSShadow new]; corner.shadow.shadowBlurRadius = 6; corner.shadow.shadowOffset = NSMakeSize(0, -1); corner.shadow.shadowColor = [NSColor colorWithWhite:0 alpha:0.5];
    over = [[MKMapView alloc] initWithFrame:corner.bounds]; over.showsCompass = NO; over.showsZoomControls = NO; over.pitchEnabled = NO; over.rotateEnabled = NO; over.scrollEnabled = NO; over.zoomEnabled = NO;
    [corner addSubview:over];
    frame = [[GRFrame alloc] initWithFrame:corner.bounds]; [corner addSubview:frame]; [room addSubview:corner];
    __weak GRWorld *me = self;
    map->dropped = ^(GRPin *a) { [me moved:a]; }; map->pulled = ^{ [me place_label]; };
    frame->moved = ^(NSPoint p, BOOL done) { [me steer:p done:done]; };
    pins = @[]; chosen = [NSSet set]; focus = @""; near = @[]; kind = labels = dark = -1;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(closer) name:@"GRCloser" object:label];
    return self;
}

// ---- What the pins look like
- (void)dress:(MKAnnotationView *)v {
    if (![v isKindOfClass:GRPinView.class] || !v.annotation) return;
    BOOL mine = v.annotation == want; NSArray *all = paths_of(v.annotation); BOOL lit = NO;
    for (NSString *p in all) if ([chosen containsObject:p]) { lit = YES; break; }
    v.image = pin_picture(mine || moving ? PURPLE : RED, lit && !mine, all.count);
    v.centerOffset = CGPointMake(0, -18);
    v.zPriority = mine || lit ? MKAnnotationViewZPriorityMax : MKAnnotationViewZPriorityDefaultUnselected;
}
- (MKAnnotationView *)mapView:(MKMapView *)m viewForAnnotation:(id<MKAnnotation>)a {
    if (m != map || [a isKindOfClass:MKUserLocation.class]) return nil;
    BOOL group = [a isKindOfClass:MKClusterAnnotation.class];
    MKAnnotationView *v = [m dequeueReusableAnnotationViewWithIdentifier:group ? MKMapViewDefaultClusterAnnotationViewReuseIdentifier : @"pin" forAnnotation:a];
    // While pins are being moved each stands alone, so it is plain what will go.
    v.clusteringIdentifier = group || a == want || moving ? nil : @"photos";
    v.displayPriority = MKFeatureDisplayPriorityRequired;
    [self dress:v];
    return v;
}
- (void)redress { for (id<MKAnnotation> a in [map annotationsInMapRect:map.visibleMapRect]) { MKAnnotationView *v = [map viewForAnnotation:a]; if (v) [self dress:v]; } [self place_label]; }

- (NSString *)name_for:(id<MKAnnotation>)a {
    if ([a isKindOfClass:GRPin.class]) return ((GRPin *)a).name;
    NSMutableOrderedSet *names = [NSMutableOrderedSet new];
    for (GRPin *p in ((MKClusterAnnotation *)a).memberAnnotations) [names addObject:p.name ?: @""];
    return names.count == 1 ? names[0] : [NSString stringWithFormat:@"%lu places", (unsigned long)names.count];
}
// The label stands over the pin that holds the current photo, whichever way the pins are grouped now.
- (void)place_label {
    id<MKAnnotation> at = want;
    if (!at) for (id<MKAnnotation> a in [map annotationsInMapRect:map.visibleMapRect]) {
        MKAnnotationView *v = [a isKindOfClass:GRPin.class] || [a isKindOfClass:MKClusterAnnotation.class] ? [map viewForAnnotation:(id<MKAnnotation>)a] : nil;
        if (!v || v.hidden || ([a isKindOfClass:GRPin.class] && v.clusterAnnotationView)) continue;
        if (focus.length && [paths_of(a) containsObject:focus]) { at = a; break; }
    }
    if (!at) { label.hidden = YES; near = @[]; return; }
    NSArray *all = paths_of(at); NSUInteger on = 0; for (NSString *p in all) if ([chosen containsObject:p]) on++;
    NSString *name = [self name_for:at], *count = at == want ? @"New location" : all.count == 1 ? @"1 photo" : on == all.count ? [NSString stringWithFormat:@"All %lu photos", (unsigned long)on] : [NSString stringWithFormat:@"%lu of %lu photos", (unsigned long)on, (unsigned long)all.count];
    if (!name.length) name = @"Finding its name…";
    BOOL arrow = [at isKindOfClass:MKClusterAnnotation.class];
    if (![label->name isEqual:name] || ![label->count isEqual:count] || label->arrow != arrow) { label->name = name; label->count = count; label->arrow = arrow; [label fit]; }
    near = all;
    NSPoint p = [map convertCoordinate:at.coordinate toPointToView:room];
    CGFloat up = 14 + (all.count > 1 ? 26 : 19); // the needle and the ball
    [label setFrameOrigin:NSMakePoint(round(p.x - label.frame.size.width / 2), round(p.y + up))];
    label.hidden = !NSIntersectsRect(label.frame, room.bounds);
}
- (void)closer { [self show:near animated:YES]; }

// ---- Moving the map
- (void)show:(NSArray<NSString *> *)paths animated:(BOOL)slow {
    NSSet *set = paths ? [NSSet setWithArray:paths] : nil; MKMapRect r = MKMapRectNull;
    for (GRPin *p in pins) {
        BOOL in = !set; if (set) for (NSString *s in p.paths) if ([set containsObject:s]) { in = YES; break; }
        if (!in) continue;
        MKMapPoint q = MKMapPointForCoordinate(p.coordinate); r = MKMapRectUnion(r, MKMapRectMake(q.x, q.y, 0.1, 0.1));
    }
    if (MKMapRectIsNull(r)) { [map setVisibleMapRect:MKMapRectWorld animated:slow]; return; }
    double least = MKMapPointsPerMeterAtLatitude(MKCoordinateForMapPoint(MKMapPointMake(MKMapRectGetMidX(r), MKMapRectGetMidY(r))).latitude) * 1500; // never closer than a neighbourhood
    if (r.size.width < least) r = MKMapRectInset(r, (r.size.width - least) / 2, 0);
    if (r.size.height < least) r = MKMapRectInset(r, 0, (r.size.height - least) / 2);
    [map setVisibleMapRect:r edgePadding:NSEdgeInsetsMake(78, 60, 40, 60) animated:slow];
}
- (void)mapViewDidChangeVisibleRegion:(MKMapView *)m { if (m == map) { [self place_label]; [self overview]; } }
- (void)mapView:(MKMapView *)m regionDidChangeAnimated:(BOOL)a { if (m == map) { [self redress]; [self overview]; } }
- (void)mapView:(MKMapView *)m didAddAnnotationViews:(NSArray<MKAnnotationView *> *)v { if (m == map) dispatch_async(dispatch_get_main_queue(), ^{ [self redress]; }); }

- (void)overview {
    MKCoordinateRegion r = map.region;
    BOOL show = r.span.longitudeDelta < 40 && room.bounds.size.width > 420 && room.bounds.size.height > 260;
    corner.hidden = !show;
    if (!show) return;
    [corner setFrameOrigin:NSMakePoint(room.bounds.size.width - corner.frame.size.width - 10, 10)];
    if (!steering) {
        double k = MIN(9, 90 / MAX(r.span.longitudeDelta, 0.0001));
        [over setRegion:MKCoordinateRegionMake(r.center, MKCoordinateSpanMake(MIN(r.span.latitudeDelta * k, 90), MIN(r.span.longitudeDelta * k, 120))) animated:NO];
    }
    CLLocationCoordinate2D a = CLLocationCoordinate2DMake(r.center.latitude + r.span.latitudeDelta / 2, r.center.longitude - r.span.longitudeDelta / 2), b = CLLocationCoordinate2DMake(r.center.latitude - r.span.latitudeDelta / 2, r.center.longitude + r.span.longitudeDelta / 2);
    NSPoint p = [over convertCoordinate:a toPointToView:frame], q = [over convertCoordinate:b toPointToView:frame];
    NSRect box = NSMakeRect(MIN(p.x, q.x), MIN(p.y, q.y), fabs(p.x - q.x), fabs(p.y - q.y));
    if (box.size.width < 8) box = NSInsetRect(box, (box.size.width - 8) / 2, 0);
    if (box.size.height < 6) box = NSInsetRect(box, 0, (box.size.height - 6) / 2);
    frame->box = box; frame.needsDisplay = YES;
}
- (void)steer:(NSPoint)p done:(BOOL)done {
    if (done) { steering = NO; [self overview]; return; }
    steering = YES;
    [map setCenterCoordinate:[over convertPoint:p toCoordinateFromView:frame] animated:NO];
}

// ---- What is done to the pins. Bloom answers by changing what is chosen, so the map itself keeps nothing selected.
- (void)mapView:(MKMapView *)m didSelectAnnotationView:(MKAnnotationView *)v {
    if (m != map || moving) return;
    NSArray *all = paths_of(v.annotation);
    [m deselectAnnotation:v.annotation animated:NO];
    if (!all.count) return;
    tell([[@[ @"pick", NSEvent.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagCommand) ? @"1" : @"0" ] arrayByAddingObjectsFromArray:all] componentsJoinedByString:SEP]);
}
- (void)moved:(GRPin *)a { tell([[@[ @"move", [NSString stringWithFormat:@"%.6f", a.coordinate.latitude], [NSString stringWithFormat:@"%.6f", a.coordinate.longitude] ] arrayByAddingObjectsFromArray:a.paths] componentsJoinedByString:SEP]); }

// ---- Finding places
- (void)completerDidUpdateResults:(MKLocalSearchCompleter *)c {
    found = c.results.count > 7 ? [c.results subarrayWithRange:NSMakeRange(0, 7)] : c.results;
    NSMutableArray *out = [NSMutableArray arrayWithObject:@"found"];
    for (MKLocalSearchCompletion *r in found) { [out addObject:flat(r.title)]; [out addObject:flat(r.subtitle)]; }
    tell([out componentsJoinedByString:SEP]);
}
- (void)completer:(MKLocalSearchCompleter *)c didFailWithError:(NSError *)e { found = @[]; tell([e.domain isEqual:MKErrorDomain] && e.code == MKErrorPlacemarkNotFound ? @"found" : @"offline"); }

- (void)name_more {
    if (naming || !queue.count || NSDate.timeIntervalSinceReferenceDate < next_name) return;
    NSArray *q = queue[0]; naming = YES;
    if (!namer) namer = [CLGeocoder new];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [namer reverseGeocodeLocation:[[CLLocation alloc] initWithLatitude:[q[1] doubleValue] longitude:[q[2] doubleValue]] completionHandler:^(NSArray<CLPlacemark *> *marks, NSError *e) {
        self->naming = NO;
        // Apple answers about one a second. When it has had enough, or there is no network, wait and ask again.
        if (e && e.code != kCLErrorGeocodeFoundNoResult && e.code != kCLErrorGeocodeFoundPartialResult) { self->next_name = NSDate.timeIntervalSinceReferenceDate + 20; return; }
        self->next_name = NSDate.timeIntervalSinceReferenceDate + 1.1;
        [self->queue removeObject:q];
        CLPlacemark *m = marks.firstObject;
        NSString *n = m.locality ?: m.subAdministrativeArea ?: m.administrativeArea ?: m.inlandWater ?: m.ocean ?: m.name ?: m.country;
        tell([@[ @"name", q[0], n.length ? flat(n) : @"Unnamed place", flat(m.country) ] componentsJoinedByString:SEP]);
    }];
#pragma clang diagnostic pop
}
@end

// ---------------------------------------------------------------- What Bloom calls

static NSView *stage(void) { for (NSWindow *w in NSApp.windows) if (w.isVisible && !w.sheetParent && ![w isKindOfClass:NSPanel.class] && w.styleMask & NSWindowStyleMaskResizable) return w.contentView; return nil; }

// Every turn: where the map lies in the window, from the top left, or no width when it is away.
void lab_map_place(float x, float y, float w, float h) {
    if (w < 1 || h < 1) { if (world && !world->room.hidden) world->room.hidden = YES; return; }
    NSView *root = stage(); if (!root) return;
    if (!world) world = [GRWorld new];
    NSRect r = NSMakeRect(x, root.bounds.size.height - y - h, w, h);
    BOOL fresh = world->room.superview != root;
    if (fresh) [root addSubview:world->room];
    if (!NSEqualRects(world->room.frame, r)) { world->room.frame = r; world->map.frame = world->room.bounds; [world overview]; [world place_label]; }
    if (world->room.hidden) world->room.hidden = NO;
    // The keyboard stays with Bloom, whatever was clicked.
    static __weak NSResponder *keys; NSResponder *now = root.window.firstResponder;
    if ([now isKindOfClass:NSView.class] && [(NSView *)now isDescendantOf:world->room]) [root.window makeFirstResponder:keys]; else keys = now;
    [world place_label]; // pins come and go in their own time
    [world name_more];
}
// Lines of latitude, longitude, name, then the photos there.
void lab_map_pins(const uint8_t *p, size_t n) {
    if (!world) return;
    NSMutableArray *list = [NSMutableArray new];
    for (NSString *line in [str(p, n) componentsSeparatedByString:@"\n"]) {
        NSArray<NSString *> *v = [line componentsSeparatedByString:SEP]; if (v.count < 4) continue;
        GRPin *a = [GRPin new]; a.coordinate = CLLocationCoordinate2DMake(v[0].doubleValue, v[1].doubleValue); a.name = v[2]; a.paths = [v subarrayWithRange:NSMakeRange(3, v.count - 3)];
        if (CLLocationCoordinate2DIsValid(a.coordinate)) [list addObject:a];
    }
    // Everything is brought into view the first time, and never moved from under a photo that was just dropped.
    BOOL first = !world->fitted; world->fitted = YES;
    // Pins that only gained a name stay standing, so nothing blinks.
    BOOL same = list.count == world->pins.count;
    for (NSUInteger i = 0; same && i < list.count; i++) { GRPin *a = list[i], *b = world->pins[i]; same = a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude && [a.paths isEqual:b.paths]; }
    if (same) { for (NSUInteger i = 0; i < list.count; i++) world->pins[i].name = ((GRPin *)list[i]).name; [world place_label]; return; }
    [world->map removeAnnotations:world->pins];
    world->pins = list;
    [world->map addAnnotations:list];
    if (first) [world show:nil animated:NO];
}
// The current photo, then every chosen one. `go` brings its pin into view.
void lab_map_chosen(const uint8_t *p, size_t n, int32_t go) {
    if (!world) return;
    NSArray *v = [str(p, n) componentsSeparatedByString:SEP];
    world->focus = v[0]; world->chosen = [NSSet setWithArray:v];
    if (go && world->focus.length) for (GRPin *a in world->pins) if ([a.paths containsObject:world->focus]) {
        NSPoint q = [world->map convertCoordinate:a.coordinate toPointToView:world->room];
        if (!NSPointInRect(q, NSInsetRect(world->room.bounds, 40, 40))) [world->map setCenterCoordinate:a.coordinate animated:YES];
        break;
    }
    [world redress];
}
// 0 roads, 1 satellite.
void lab_map_look(int32_t kind, int32_t labels, int32_t dark) {
    if (!world || (world->kind == kind && world->labels == labels && world->dark == dark)) return;
    world->kind = kind; world->labels = labels; world->dark = dark;
    MKMapConfiguration *c = nil;
    if (kind == 0) { MKStandardMapConfiguration *s = [[MKStandardMapConfiguration alloc] initWithElevationStyle:MKMapElevationStyleFlat]; s.pointOfInterestFilter = [[MKPointOfInterestFilter alloc] initIncludingCategories:@[ MKPointOfInterestCategoryPark, MKPointOfInterestCategoryNationalPark, MKPointOfInterestCategoryMuseum, MKPointOfInterestCategoryBeach, MKPointOfInterestCategoryAirport ]]; c = s; }
    else c = labels ? [[MKHybridMapConfiguration alloc] initWithElevationStyle:MKMapElevationStyleFlat] : [[MKImageryMapConfiguration alloc] initWithElevationStyle:MKMapElevationStyleFlat];
    world->map.preferredConfiguration = c;
    MKStandardMapConfiguration *plain = [[MKStandardMapConfiguration alloc] initWithElevationStyle:MKMapElevationStyleFlat]; plain.pointOfInterestFilter = MKPointOfInterestFilter.filterExcludingAllCategories;
    world->over.preferredConfiguration = plain;
    world->room.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
}
void lab_map_home(void) { if (world) [world show:nil animated:YES]; }
// Brings one spot into the middle, `span` degrees across.
void lab_map_go(double lat, double lon, double span) { if (world) [world->map setRegion:MKCoordinateRegionMake(CLLocationCoordinate2DMake(lat, lon), MKCoordinateSpanMake(MIN(span, 100), MIN(span, 180))) animated:YES]; }
// How far in it is zoomed, 0 the whole world and 1 a street, in even steps to the eye.
static const double FAR = 160, CLOSE = 0.004;
float lab_map_level(void) { if (!world) return 0; double s = MAX(world->map.region.span.longitudeDelta, 1e-6); return (float)MAX(0, MIN(1, log(FAR / s) / log(FAR / CLOSE))); }
void lab_map_zoom(float level, int32_t slow) {
    if (!world) return;
    double s = FAR * pow(CLOSE / FAR, MAX(0, MIN(1, level))); MKCoordinateRegion r = world->map.region;
    double k = s / MAX(r.span.longitudeDelta, 1e-6);
    r.span = MKCoordinateSpanMake(MIN(r.span.latitudeDelta * k, 150), MIN(s, 340));
    [world->map setRegion:r animated:slow != 0];
}
// The spot under a point in the window. Answers 0 when that isn't on the map.
int32_t lab_map_at(float x, float y, double *out, size_t n) {
    if (!world || world->room.hidden || n < 2) return 0;
    NSView *root = world->room.superview; NSPoint p = NSMakePoint(x, root.bounds.size.height - y);
    if (!NSPointInRect(p, world->room.frame)) return 0;
    CLLocationCoordinate2D c = [world->map convertPoint:p toCoordinateFromView:root];
    if (!CLLocationCoordinate2DIsValid(c)) return 0;
    out[0] = c.latitude; out[1] = c.longitude; return 1;
}
void lab_map_move(int32_t on) {
    if (!world || world->moving == (on != 0)) return;
    world->moving = world->map->moving = on != 0;
    [world->map removeAnnotations:world->pins]; [world->map addAnnotations:world->pins]; // to come apart, or gather again
}
void lab_map_find(const uint8_t *p, size_t n) {
    if (!world) return;
    if (!world->hints) { world->hints = [MKLocalSearchCompleter new]; world->hints.delegate = world; world->hints.resultTypes = MKLocalSearchCompleterResultTypeAddress | MKLocalSearchCompleterResultTypePointOfInterest | MKLocalSearchCompleterResultTypePhysicalFeature; }
    NSString *s = str(p, n);
    if (!s.length) { [world->hints cancel]; world->found = @[]; return; }
    world->hints.region = world->map.region; world->hints.queryFragment = s;
}
// Looks up one of the suggestions, and answers "spot" with where it is.
void lab_map_choose(uint32_t i) {
    if (!world || i >= world->found.count) return;
    MKLocalSearchCompletion *c = world->found[i]; NSUInteger mine = ++world->asked;
    [world->search cancel];
    world->search = [[MKLocalSearch alloc] initWithRequest:[[MKLocalSearchRequest alloc] initWithCompletion:c]];
    [world->search startWithCompletionHandler:^(MKLocalSearchResponse *r, NSError *e) {
        if (mine != world->asked) return;
        MKMapItem *m = r.mapItems.firstObject;
        if (!m) { tell(@"offline"); return; }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        CLLocationCoordinate2D at = m.placemark.coordinate; NSString *country = m.placemark.country;
#pragma clang diagnostic pop
        double span = MAX(r.boundingRegion.span.longitudeDelta, r.boundingRegion.span.latitudeDelta);
        tell([@[ @"spot", [NSString stringWithFormat:@"%.6f", at.latitude], [NSString stringWithFormat:@"%.6f", at.longitude], [NSString stringWithFormat:@"%.6f", MAX(span, 0.02)], flat(c.title), flat(country) ] componentsJoinedByString:SEP]);
    }];
}
// A purple pin where photos may be put, or none.
void lab_map_want(int32_t on, double lat, double lon, const uint8_t *p, size_t n) {
    if (!world) return;
    if (world->want) [world->map removeAnnotation:world->want];
    world->want = nil;
    if (on) { world->want = [GRPin new]; world->want.coordinate = CLLocationCoordinate2DMake(lat, lon); world->want.name = str(p, n); world->want.paths = @[]; [world->map addAnnotation:world->want]; }
    [world place_label];
}
void lab_map_name(const uint8_t *k, size_t kn, double lat, double lon) {
    if (!world) return;
    if (!world->queue) world->queue = [NSMutableArray new];
    [world->queue addObject:@[ str(k, kn), @(lat), @(lon) ]];
}
// How long the next piece of news is, and the news itself.
uint64_t lab_map_size(void) { return news.count ? [news[0] lengthOfBytesUsingEncoding:NSUTF8StringEncoding] : 0; }
uint64_t lab_map_take(uint8_t *out, size_t cap) {
    if (!news.count) return 0;
    NSData *d = [news[0] dataUsingEncoding:NSUTF8StringEncoding]; [news removeObjectAtIndex:0];
    if (!d || d.length > cap) return 0;
    memcpy(out, d.bytes, d.length); return d.length;
}

// ---------------------------------------------------------------- For the walk
// Clicks the pin holding this photo, as a hand would through the map's own delegate.
int32_t lab_test_pin(const uint8_t *p, size_t n) {
    NSString *path = str(p, n);
    for (id<MKAnnotation> a in [world->map annotationsInMapRect:world->map.visibleMapRect]) {
        MKAnnotationView *v = [a isKindOfClass:GRPin.class] || [a isKindOfClass:MKClusterAnnotation.class] ? [world->map viewForAnnotation:(id<MKAnnotation>)a] : nil;
        if (v && !([a isKindOfClass:GRPin.class] && v.clusterAnnotationView) && [paths_of(a) containsObject:path]) { [world mapView:world->map didSelectAnnotationView:v]; return (int32_t)paths_of(a).count; }
    }
    return 0;
}
// Where a photo's pin is in the window, from the top left.
uint64_t lab_test_pin_at(const uint8_t *p, size_t n) {
    NSString *path = str(p, n);
    for (GRPin *a in world->pins) if ([a.paths containsObject:path]) {
        NSPoint q = [world->map convertCoordinate:a.coordinate toPointToView:world->room.superview];
        return ((uint64_t)(uint32_t)q.x << 32) | (uint32_t)(world->room.superview.bounds.size.height - q.y);
    }
    return 0;
}
