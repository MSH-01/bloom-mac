// Film around the pictures: a strip's rebate with its perforations and edge print, for single exports and contact sheets.
// lab.m develops the pictures; this file only lays them on film. Measurements are millimetres on the film itself.
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#include <stdatomic.h>

extern uint32_t lab_job_new(void);
extern BOOL lab_job_wanted(uint32_t id);
extern void lab_job_done(uint32_t id, int state, NSData *pixels, uint32_t w, uint32_t h);
extern dispatch_queue_t lab_queue(BOOL exporting);
extern CGColorSpaceRef lab_space(BOOL web);
extern NSData *lab_params(const float *p, size_t n);
extern NSData *lab_shape(const float *g, size_t n);
extern BOOL lab_shape_web(NSData *g);
extern CGSize lab_shape_canvas(NSData *g);
extern NSData *lab_develop(NSString *file, uint32_t edge, NSData *params, NSData *shape, BOOL web, BOOL keep, CGSize (^fit)(CGSize), uint32_t *w, uint32_t *h);
extern BOOL lab_write(NSData *d, uint32_t w, uint32_t h, BOOL web, NSString *file, NSString *name, NSString *to, double dpi);
extern void lab_cancel(uint32_t id);

static NSString *str(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }

// ---------------------------------------------------------------- Film
enum { F35, FHALF, F67 };            // Look.format
enum { K_NEGATIVE, K_SLIDE, K_MONO }; // film_kind in sheet.blood

// Perforations as in ISO 1007: 4.75 apart, 1.98 along the film, 2.79 across it, 2.01 in from the edge.
static const double PITCH = 4.75, HOLE_L = 1.98, HOLE_W = 2.79, HOLE_IN = 2.01;
typedef struct { double width, gate, along; BOOL perfs; } Gauge; // film width, picture height and length
static Gauge gauge(int format) {
    if (format == F67) return (Gauge){ 61.5, 56, 69, NO };
    return (Gauge){ 35, 24, format == FHALF ? 18 : 36, YES };
}

static uint32_t mix(uint32_t x) { x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; return x ^ x >> 16; }
static double chance(uint32_t seed, int32_t i) { return mix(seed * 0x9e3779b9u + (uint32_t)i) / 4294967295.0; } // 0...1
static double wander(uint32_t seed, double x) { // smooth noise, -1...1
    double f = floor(x), t = x - f;
    t = t * t * (3 - 2 * t);
    return 2 * (chance(seed, (int32_t)f) * (1 - t) + chance(seed, (int32_t)f + 1) * t) - 1;
}
static double step01(double a, double b, double x) { x = MIN(1, MAX(0, (x - a) / (b - a))); return x * x * (3 - 2 * x); }

typedef struct { double r, g, b; } Ink;
static const Ink PAPER = { .012, .012, .012 };
static Ink base_ink(int kind) { return kind == K_MONO ? (Ink){ .070, .070, .070 } : kind == K_SLIDE ? (Ink){ .060, .058, .058 } : (Ink){ .076, .065, .058 }; }
static Ink print_ink(int kind) { return kind == K_MONO ? (Ink){ .86, .85, .82 } : kind == K_SLIDE ? (Ink){ .96, .70, .30 } : (Ink){ .95, .60, .22 }; }

static CGColorRef colour(Ink i, double a) CF_RETURNS_RETAINED;
static CGColorRef colour(Ink i, double a) { return CGColorCreate(lab_space(YES), (CGFloat[]){ i.r, i.g, i.b, a }); }
static void set_fill(CGContextRef c, Ink i, double a) { CGColorRef k = colour(i, a); CGContextSetFillColorWithColor(c, k); CGColorRelease(k); }
static void set_line(CGContextRef c, Ink i, double a) { CGColorRef k = colour(i, a); CGContextSetStrokeColorWithColor(c, k); CGColorRelease(k); }

// Pixels with a drawing context over them, top row first and y downwards.
typedef struct { NSMutableData *data; CGContextRef c; int w, h; } Canvas;
static Canvas canvas(double w, double h, BOOL web) {
    Canvas k = { .w = MAX(1, (int)w), .h = MAX(1, (int)h) };
    void *room = calloc((size_t)k.w * k.h, 4);
    if (!room) return (Canvas){ 0 };
    k.data = [[NSMutableData alloc] initWithBytesNoCopy:room length:(size_t)k.w * k.h * 4 freeWhenDone:YES];
    k.c = CGBitmapContextCreate(k.data.mutableBytes, k.w, k.h, 8, (size_t)k.w * 4, lab_space(web), (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    if (!k.c) return (Canvas){ 0 };
    CGContextTranslateCTM(k.c, 0, k.h); CGContextScaleCTM(k.c, 1, -1);
    set_fill(k.c, PAPER, 1); CGContextFillRect(k.c, CGRectMake(0, 0, k.w, k.h));
    return k;
}

// Light spreading in the emulsion around whatever is drawn next.
static void lamp(CGContextRef c, Ink ink, double px) {
    CGColorRef glow = colour(ink, .4);
    CGContextSetShadowWithColor(c, CGSizeZero, MAX(1, .2 * px), glow);
    CGColorRelease(glow);
}

// Text exposed onto the film's edge by a row of lamps: condensed capitals, a little soft. Returns its width.
static double edge_text(CGContextRef c, NSString *s, double x, double mid, double cap, Ink ink, double px) {
    CTFontRef f = CTFontCreateWithName(CFSTR("HelveticaNeue-CondensedBold"), cap / .716, NULL);
    CGColorRef k = colour(ink, .93);
    NSDictionary *look = @{ (id)kCTFontAttributeName : (__bridge id)f, (id)kCTForegroundColorAttributeName : (__bridge id)k, (id)kCTKernAttributeName : @(cap * .11) };
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:s attributes:look]);
    CGContextSaveGState(c);
    lamp(c, ink, px);
    CGContextSetTextMatrix(c, CGAffineTransformMakeScale(1, -1));
    CGContextSetTextPosition(c, x, mid + cap / 2);
    CTLineDraw(line, c);
    CGContextRestoreGState(c);
    double w = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
    CFRelease(line); CFRelease(f); CGColorRelease(k);
    return w;
}

static void arrow(CGContextRef c, double x, double mid, double size, Ink ink, double px) {
    CGContextSaveGState(c);
    lamp(c, ink, px);
    set_fill(c, ink, .9);
    CGContextMoveToPoint(c, x, mid - size / 2); CGContextAddLineToPoint(c, x + size * .8, mid); CGContextAddLineToPoint(c, x, mid + size / 2);
    CGContextClosePath(c); CGContextFillPath(c);
    CGContextRestoreGState(c);
}

// A made-up machine code: a clock row over a data row, as film carries beside its frame numbers.
static void bars(CGContextRef c, double x, double mid, uint32_t seed, Ink ink, double px) {
    CGContextSaveGState(c);
    lamp(c, ink, px);
    set_fill(c, ink, .85);
    const double unit = .29;
    for (int row = 0; row < 2; row++)
        for (int i = 0, from = -1; i <= 23; i++) { // neighbouring marks are one mark
            BOOL on = i < 23 && (i > 20 || (row ? i < 2 || chance(seed, i) > .5 : i % 2 == 0));
            if (on && from < 0) from = i;
            if (!on && from >= 0) { CGContextFillRect(c, CGRectMake(x + from * unit, mid + (row ? .04 : -.5), (i - from) * unit, .46)); from = -1; }
        }
    CGContextRestoreGState(c);
}

typedef struct { double length, first; int format, kind; uint32_t seed; } Strip; // `first` is where one perforation sits

// Film from x = 0 to `length`, y = 0 to its width, in a context already scaled to millimetres.
static void draw_film(CGContextRef c, Strip s, double px) {
    Gauge g = gauge(s.format);
    set_fill(c, base_ink(s.kind), 1);
    CGContextFillRect(c, CGRectMake(0, 0, s.length, g.width));
    const Ink light = { 1, .98, .95 };
    double line = MAX(.05, .8 / px);
    CGContextSetLineWidth(c, line);
    if (g.perfs) {
        double from = fmod(s.first, PITCH) - PITCH;
        for (double x = from; x < s.length + PITCH; x += PITCH)
            for (int side = 0; side < 2; side++) {
                CGRect r = CGRectMake(x - HOLE_L / 2, side ? g.width - HOLE_IN - HOLE_W : HOLE_IN, HOLE_L, HOLE_W);
                CGPathRef hole = CGPathCreateWithRoundedRect(r, .5, .5, NULL);
                CGContextSaveGState(c);
                CGContextClipToRect(c, CGRectMake(0, 0, s.length, g.width));
                CGContextAddPath(c, hole); set_fill(c, PAPER, 1); CGContextFillPath(c);
                // The punched edge catches light along one side.
                CGContextAddPath(c, hole); set_line(c, light, .10); CGContextStrokePath(c);
                for (int i = 0; i < 8; i++) {
                    CGContextClipToRect(c, CGRectMake(r.origin.x - 1, CGRectGetMaxY(r) - 1.4 + i * .17, HOLE_L + 2, 3));
                    CGContextAddPath(c, hole); set_line(c, light, .026); CGContextStrokePath(c);
                }
                CGContextRestoreGState(c);
                CGPathRelease(hole);
            }
    }
    set_fill(c, light, .16);
    CGContextFillRect(c, CGRectMake(0, 0, s.length, line));
    CGContextFillRect(c, CGRectMake(0, g.width - line, s.length, line));
}

// Edge print around a frame centred on x. 35mm film numbers every half frame, "12" then "12A"; on half frame each picture gets its own.
static void draw_marks(CGContextRef c, int format, int kind, double x, int number, BOOL name_it, NSString *name, uint32_t seed, double px) {
    Gauge g = gauge(format);
    Ink ink = print_ink(kind);
    if (number < 0) return;
    NSString *n = [NSString stringWithFormat:@"%d", number];
    if (!g.perfs) {
        double band = (g.width - g.gate) / 2;
        if (name_it) edge_text(c, name, x - 24, band / 2, 1.5, ink, px);
        edge_text(c, n, x - 3, g.width - band / 2, 1.7, ink, px);
        arrow(c, x - 5.2, g.width - band / 2, 1.5, ink, px);
        return;
    }
    double top = HOLE_IN / 2, low = g.width - top;
    if (format == FHALF) { // one number for each half frame
        if (name_it) edge_text(c, name, x - 7.5, top, 1.15, ink, px);
        edge_text(c, n, x - 6.5, low, 1.3, ink, px);
        bars(c, x - 2.5, low, seed, ink, px);
        return;
    }
    if (name_it) edge_text(c, name, x - 11.5, top, 1.15, ink, px);
    edge_text(c, n, x - 11.5, low, 1.3, ink, px);
    bars(c, x - 6, low, seed, ink, px);
    arrow(c, x + 5.6, low, 1.05, ink, px);
    edge_text(c, [n stringByAppendingString:@"A"], x + 7.5, low, 1.3, ink, px);
}

// ---------------------------------------------------------------- Pixels
// Grain in the film base between two columns: faint in the black, stronger in the edge print.
static void add_grain(Canvas k, int from, int to, double px, uint32_t seed) {
    uint8_t *d = k.data.mutableBytes;
    int w = k.w, a = MAX(0, from), z = MIN(w, to);
    double cell = MAX(1.0, px * .035); // clumps about 35 microns across
    dispatch_apply(k.h, DISPATCH_APPLY_AUTO, ^(size_t y) {
        uint8_t *p = d + (y * w + a) * 4;
        uint32_t row = mix(seed + (uint32_t)y * 7919u), line = (uint32_t)(y / cell);
        uint32_t above = mix(seed * 31u + line * 104729u), below = mix(seed * 31u + (line + 1) * 104729u);
        double down = y / cell - line;
        for (int x = a; x < z; x++, p += 4) {
            double n = (mix(row + x) & 255) / 127.5 - 1, across = x / cell;
            uint32_t at = (uint32_t)across;
            across -= at;
            double hi = (mix(above + at) & 255) * (1 - across) + (mix(above + at + 1) & 255) * across;
            double lo = (mix(below + at) & 255) * (1 - across) + (mix(below + at + 1) & 255) * across;
            double m = (hi * (1 - down) + lo * down) / 127.5 - 1;
            double v = (n * .5 + m * .7) * (1.3 + p[0] * .055);
            for (int i = 0; i < 3; i++) p[i] = (uint8_t)MIN(255, MAX(0, p[i] + v + .5));
        }
    });
}

// Lays a developed picture on the film. The edge follows a hand-filed opening: it wavers by a tenth of a millimetre or two,
// is slightly soft and never quite square in the corners.
static void lay_picture(Canvas k, NSData *pic, int pw, int ph, int x0, int y0, double px, double rough, uint32_t seed) {
    uint8_t *to = k.data.mutableBytes;
    const uint8_t *from = pic.bytes;
    int cw = k.w, ch = k.h;
    double soft = MAX(.6, .035 * px), radius = (.35 + .3 * chance(seed, 99)) * rough * px;
    float *in[4]; // how far the opening comes in from the left, right, top and bottom at each pixel
    for (int e = 0; e < 4; e++) {
        int n = e < 2 ? ph : pw;
        in[e] = malloc(n * sizeof(float));
        uint32_t s = mix(seed + e * 7717u);
        double lean = (chance(s, 1) - .5) * .12;
        for (int i = 0; i < n; i++) {
            double mm = i / px / rough, v = .10 + lean * (2.0 * i / n - 1);
            v += .055 * wander(s, mm / 7) + .05 * wander(s + 1, mm / 1.9) + .032 * wander(s + 2, mm / .6) + .02 * wander(s + 3, mm / .17);
            double nick = wander(s + 4, mm / 1.3); // the odd burr left by the file
            if (nick > .82) v += (nick - .82) * .9;
            in[e][i] = (float)(MAX(0, v) * rough * px);
        }
    }
    int band = MIN((int)ceil(.75 * rough * px + 2 * soft + radius) + 1, MIN(pw, ph) / 2);
    float *l = in[0], *r = in[1], *t = in[2], *b = in[3];
    dispatch_apply(ph, DISPATCH_APPLY_AUTO, ^(size_t row) {
        int y = (int)row, Y = y0 + y;
        if (Y < 0 || Y >= ch) return;
        uint8_t *o = to + ((size_t)Y * cw + x0) * 4;
        const uint8_t *s = from + (size_t)y * pw * 4;
        int a = MAX(0, -x0), z = MIN(pw, cw - x0);
        BOOL edge = y < band || y >= ph - band;
        for (int x = a; x < z; x++) {
            if (!edge && x == MAX(a, band)) { // nothing but picture in the middle
                int stop = MIN(z, pw - band);
                if (stop > x) { memcpy(o + x * 4, s + x * 4, (size_t)(stop - x) * 4); x = stop - 1; continue; }
            }
            double dx = MIN(x + .5 - l[y], pw - x - .5 - r[y]), dy = MIN(y + .5 - t[x], ph - y - .5 - b[x]);
            double d = dx < radius && dy < radius ? radius - hypot(radius - dx, radius - dy) : MIN(dx, dy);
            double on = step01(-soft, soft, d);
            for (int i = 0; i < 3; i++) o[x * 4 + i] = (uint8_t)(o[x * 4 + i] * (1 - on) + s[x * 4 + i] * on + .5);
        }
    });
    for (int e = 0; e < 4; e++) free(in[e]);
}

// A quarter turn clockwise, the way draw_film's edge print stands beside an upright picture.
static NSData *turned(NSData *d, int w, int h) {
    NSMutableData *o = [NSMutableData dataWithLength:d.length];
    const uint32_t *s = d.bytes; uint32_t *t = o.mutableBytes;
    dispatch_apply(w, DISPATCH_APPLY_AUTO, ^(size_t y) { for (int x = 0; x < h; x++) t[y * h + x] = s[(size_t)(h - 1 - x) * w + y]; });
    return o;
}

// ---------------------------------------------------------------- One picture on its film
typedef struct { double w, h, x, y, pw, ph, px; BOOL upright; } Plate; // canvas, picture and pixels per millimetre

// `own` is the picture's size in pixels. With no canvas given the film is cut close around it at full size.
static Plate plate(CGSize own, int format, CGSize room) {
    Gauge g = gauge(format);
    BOOL tall = own.height > own.width * 1.0001;
    double longest = MAX(own.width, own.height), shortest = MIN(own.width, own.height), ratio = longest / shortest;
    // Half frame lies the other way: its long side goes across the film.
    BOOL upright = format == FHALF ? own.width > own.height * 1.0001 : tall; // the film itself runs up and down
    double along = format == FHALF ? g.gate / ratio : g.gate * ratio, gap = g.perfs ? 3.4 : 5;
    double run = along + 2 * gap;
    Plate p = { .upright = upright };
    if (room.width > 0) {
        double rl = upright ? room.height : room.width, ra = upright ? room.width : room.height;
        p.px = MIN(rl / run, ra / (g.width + .6));
        p.w = room.width; p.h = room.height;
    } else {
        p.px = (format == FHALF ? longest : shortest) / g.gate;
        p.w = round((upright ? g.width : run) * p.px); p.h = round((upright ? run : g.width) * p.px);
    }
    p.pw = room.width > 0 ? round((upright ? g.gate : along) * p.px) : own.width;
    p.ph = room.width > 0 ? round((upright ? along : g.gate) * p.px) : own.height;
    p.x = round((p.w - p.pw) / 2); p.y = round((p.h - p.ph) / 2);
    return p;
}

// For the tests: the layout above as eight numbers.
int32_t lab_film_layout(float w, float h, int32_t format, float room_w, float room_h, float *out, size_t n) {
    if (n < 8) return 0;
    Plate p = plate(CGSizeMake(w, h), format, CGSizeMake(room_w, room_h));
    float v[8] = { p.w, p.h, p.x, p.y, p.pw, p.ph, p.px, p.upright };
    memcpy(out, v, sizeof v);
    return 1;
}

static NSData *picture_on_film(NSString *file, uint32_t edge, NSData *params, NSData *shape, BOOL web, BOOL keep, NSString *name, int number, int format, int kind, uint32_t *w, uint32_t *h) {
    if (!shape) return nil;
    CGSize room = lab_shape_canvas(shape);
    __block Plate p;
    uint32_t pw = 0, ph = 0;
    NSData *pic = lab_develop(file, edge, params, shape, web, keep, ^CGSize(CGSize own) { p = plate(own, format, room); return CGSizeMake(p.pw, p.ph); }, &pw, &ph);
    if (!pic) return nil;
    Canvas k = canvas(p.w, p.h, web);
    if (!k.data) return nil;
    Gauge g = gauge(format);
    uint32_t seed = mix(number * 977u + (uint32_t)name.hash);
    double length = (p.upright ? p.h : p.w) / p.px, mid = length / 2, x = p.upright ? p.x + p.pw / 2.0 : p.y + p.ph / 2.0;
    CGContextSaveGState(k.c);
    // From here x runs along the film. Film running up the picture reads from the bottom.
    if (p.upright) { CGContextTranslateCTM(k.c, x, k.h); CGContextRotateCTM(k.c, -M_PI_2); }
    else CGContextTranslateCTM(k.c, 0, x);
    CGContextScaleCTM(k.c, p.px, p.px);
    CGContextTranslateCTM(k.c, 0, -g.width / 2);
    draw_film(k.c, (Strip){ length, mid + PITCH * chance(seed, 5), format, kind, seed }, p.px);
    double pitch = format == FHALF ? 19 : g.perfs ? 38 : 74;
    for (int i = -6; i <= 6; i++) if (fabs(i * pitch) < length / 2 + pitch / 2) draw_marks(k.c, format, kind, mid + i * pitch, number + i, format != FHALF || i % 2 == 0, name, seed + i, p.px);
    CGContextRestoreGState(k.c);
    add_grain(k, 0, k.w, p.px, seed);
    lay_picture(k, pic, pw, ph, (int)p.x, (int)p.y, p.px, g.perfs ? 1 : 1.7, seed);
    CGContextRelease(k.c);
    *w = k.w; *h = k.h;
    return k.data;
}

// Like lab_render's small pictures, with film around. The geometry's output size, if any, is the canvas.
uint32_t lab_film_render(const uint8_t *path, size_t pn, const float *p, size_t n, const float *geo, size_t gn, uint32_t edge, const uint8_t *label, size_t ln, uint32_t number, uint32_t format, uint32_t kind) {
    uint32_t s = lab_job_new();
    NSString *file = str(path, pn), *name = str(label, ln);
    NSData *params = lab_params(p, n), *shape = lab_shape(geo, gn);
    dispatch_async(lab_queue(NO), ^{
        @autoreleasepool {
            if (!lab_job_wanted(s)) { lab_job_done(s, -2, nil, 0, 0); return; }
            uint32_t w = 0, h = 0;
            NSData *d = picture_on_film(file, edge, params, shape, YES, YES, name, number, format, kind, &w, &h);
            lab_job_done(s, d ? 1 : -1, d, w, h);
        }
    });
    return s;
}

uint32_t lab_film_export(const uint8_t *path, size_t pn, const uint8_t *dest, size_t dn, const uint8_t *film, size_t fn, const float *p, size_t n, const float *geo, size_t gn, const uint8_t *label, size_t ln, uint32_t number, uint32_t format, uint32_t kind) {
    uint32_t s = lab_job_new();
    NSString *file = str(path, pn), *to = str(dest, dn), *title = str(film, fn), *name = str(label, ln);
    NSData *params = lab_params(p, n), *shape = lab_shape(geo, gn);
    dispatch_async(lab_queue(YES), ^{
        @autoreleasepool {
            uint32_t w = 0, h = 0;
            BOOL web = shape && lab_shape_web(shape);
            NSData *d = picture_on_film(file, 0, params, shape, web, YES, name, number, format, kind, &w, &h);
            lab_job_done(s, d && lab_write(d, w, h, web, file, title, to, 0) ? 1 : -1, nil, 0, 0);
        }
    });
    return s;
}

// ---------------------------------------------------------------- Contact sheets
static const double DPI = 300, A3_LONG = 420, A3_SHORT = 297, MARGIN = 11, TAIL = 1.6; // paper millimetres, but TAIL is film

@interface GRSheet : NSObject { @public
    NSArray<NSNumber *> *counts, *formats;
    dispatch_group_t work;
    _Atomic uint32_t done, blank;
    _Atomic BOOL over;
    uint32_t sent;
    // Only the export queue touches these.
    Canvas paper, film;
    double left, top, height, gap; // of the strips on the paper, in pixels
    BOOL laid, table; // a light table is one sheet of paper with photos anywhere on it
} @end
@implementation GRSheet
- (void)dealloc { if (paper.c) CGContextRelease(paper.c); if (film.c) CGContextRelease(film.c); }
@end

static NSMutableDictionary<NSNumber *, GRSheet *> *sheets; // main thread only

static double frame_pitch(int format) { Gauge g = gauge(format); return format == F67 ? 73 : g.along + (format == FHALF ? 1 : 2); }
static double strip_length(int count, int format) { return count * frame_pitch(format) + 2 * TAIL; }

typedef struct { double w, h, left, top, height, gap; } Layout; // millimetres of paper
// Strips share one height, as large as the paper allows either way up. Upright paper wins when it costs little size.
static Layout arrange(const uint32_t *plan, int strips) {
    double longest = 0;
    for (int i = 0; i < strips; i++) longest = MAX(longest, strip_length(plan[i * 2], plan[i * 2 + 1]) / gauge(plan[i * 2 + 1]).width);
    Layout two[2];
    for (int i = 0; i < 2; i++) {
        double w = i ? A3_SHORT : A3_LONG, h = i ? A3_LONG : A3_SHORT, rw = w - 2 * MARGIN, rh = h - 2 * MARGIN;
        double k = MIN(130, MIN(rw / longest, rh / (strips + .09 * (strips - 1)))); // 130 keeps a lone frame from becoming a poster
        double gap = strips > 1 ? MIN(.34 * k, (rh - strips * k) / (strips - 1)) : 0;
        if (i) h = MIN(h, MAX(w * 1.25, strips * k + gap * (strips - 1) + 4 * MARGIN)); // cut to 8 x 10 proportions rather than leave bare paper
        two[i] = (Layout){ w, h, (w - longest * k) / 2, (h - strips * k - gap * (strips - 1)) / 2, k, gap };
    }
    double tall = strips * two[1].height + two[1].gap * (strips - 1);
    return two[1].height >= two[0].height * .9 && tall >= longest * two[1].height ? two[1] : two[0];
}

// For the tests: paper width, height, left, top, strip height and gap.
int32_t lab_sheet_layout(const uint32_t *plan, size_t n, float *out, size_t cap) {
    if (n < 2 || cap < 6) return 0;
    Layout l = arrange(plan, (int)n / 2);
    float v[6] = { l.w, l.h, l.left, l.top, l.height, l.gap };
    memcpy(out, v, sizeof v);
    return 1;
}

// `plan` holds a frame count and a film format for each strip. Frames follow in order, then lab_sheet_save.
uint32_t lab_sheet_begin(const uint32_t *plan, size_t n) {
    uint32_t id = lab_job_new();
    GRSheet *s = [GRSheet new];
    NSMutableArray *c = [NSMutableArray new], *f = [NSMutableArray new];
    for (size_t i = 0; i + 1 < n; i += 2) { [c addObject:@(plan[i])]; [f addObject:@(plan[i + 1])]; }
    s->counts = c; s->formats = f; s->work = dispatch_group_create();
    if (!sheets) sheets = [NSMutableDictionary new];
    sheets[@(id)] = s;
    NSData *copy = [NSData dataWithBytes:plan length:n * sizeof *plan];
    dispatch_group_async(s->work, lab_queue(YES), ^{
        Layout l = arrange(copy.bytes, (int)c.count);
        double k = DPI / 25.4;
        s->paper = canvas(round(l.w * k), round(l.h * k), NO);
        s->left = l.left * k; s->top = l.top * k; s->height = l.height * k; s->gap = l.gap * k;
    });
    return id;
}

// Lays the finished strip on the paper, a touch out of true like anything placed by hand.
static void lay_strip(GRSheet *s, int at) {
    CGImageRef im = CGBitmapContextCreateImage(s->film.c);
    uint32_t seed = mix(at * 131u + s->counts.count);
    CGContextRef c = s->paper.c;
    if (im && c) {
        CGContextSaveGState(c);
        CGContextTranslateCTM(c, s->left + (chance(seed, 1) - .5) * 26, s->top + at * (s->height + s->gap) + s->height / 2);
        CGContextRotateCTM(c, (chance(seed, 2) - .5) * .0075);
        CGContextScaleCTM(c, 1, -1);
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        CGContextDrawImage(c, CGRectMake(0, -s->film.h / 2.0, s->film.w, s->film.h), im);
        CGContextRestoreGState(c);
    }
    CGImageRelease(im);
    CGContextRelease(s->film.c);
    s->film = (Canvas){ 0 };
}

void lab_sheet_frame(uint32_t id, const uint8_t *path, size_t pn, const float *p, size_t n, const float *geo, size_t gn, const uint8_t *label, size_t ln, uint32_t number, uint32_t kind) {
    GRSheet *s = sheets[@(id)];
    if (!s) return;
    NSString *file = str(path, pn), *name = str(label, ln);
    NSData *params = lab_params(p, n), *shape = lab_shape(geo, gn);
    int at = 0, first = 0, index = s->sent++;
    while (at + 1 < (int)s->counts.count && index >= first + s->counts[at].intValue) first += s->counts[at++].intValue;
    int slot = index - first, count = s->counts[at].intValue, format = s->formats[at].intValue;
    dispatch_group_async(s->work, lab_queue(YES), ^{
        @autoreleasepool {
            if (!lab_job_wanted(id) || !s->paper.data) return;
            Gauge g = gauge(format);
            double px = s->height / g.width, pitch = frame_pitch(format), length = strip_length(count, format), mid = TAIL + (slot + .5) * pitch;
            uint32_t seed = mix(id * 13u + at * 17u);
            if (slot == 0) {
                s->film = canvas(round(length * px), round(s->height), NO);
                if (!s->film.data) { s->blank += count; s->done += count; return; }
                CGContextScaleCTM(s->film.c, px, px);
                draw_film(s->film.c, (Strip){ length, PITCH * chance(seed, 3), format, kind, seed }, px);
            }
            if (!s->film.data) return;
            draw_marks(s->film.c, format, kind, mid, number, format != FHALF || slot % 2 == 0, name, seed + slot, px);
            // Before the picture goes on: its own grain comes from the film model.
            add_grain(s->film, slot ? (int)round((mid - pitch / 2) * px) : 0, slot == count - 1 ? s->film.w : (int)round((mid + pitch / 2) * px), px, seed + slot);
            // On the strip a picture lies the way the camera held it, so most uprights are sideways.
            double sl = g.along * px, sa = g.gate * px;
            __block BOOL side = NO;
            uint32_t w = 0, h = 0;
            uint32_t edge = (uint32_t)MIN(3200, MAX(1200, 1.6 * MAX(sl, sa)));
            NSData *d = lab_develop(file, edge, params, shape, NO, NO, ^CGSize(CGSize own) {
                side = g.along > g.gate ? own.height > own.width * 1.0001 : own.width > own.height * 1.0001;
                double wl = side ? own.height : own.width, wa = side ? own.width : own.height, k = MIN(sl / wl, sa / wa);
                return side ? CGSizeMake(MAX(1, round(wa * k)), MAX(1, round(wl * k))) : CGSizeMake(MAX(1, round(wl * k)), MAX(1, round(wa * k)));
            }, &w, &h);
            if (d) {
                if (side) { d = turned(d, w, h); uint32_t t = w; w = h; h = t; }
                lay_picture(s->film, d, w, h, (int)round(mid * px - w / 2.0), (int)round((s->film.h - (int)h) / 2.0), px, g.perfs ? .5 : .9, mix(seed + slot * 7u));
            } else s->blank++;
            if (slot == count - 1) lay_strip(s, at);
            s->done++;
        }
    });
}

// A light table: paper of this size, then photos where they lie, later ones over earlier. lab_sheet_save finishes it.
uint32_t lab_table_begin(uint32_t w, uint32_t h, uint32_t white) {
    uint32_t id = lab_job_new();
    GRSheet *s = [GRSheet new];
    s->table = YES; s->work = dispatch_group_create();
    if (!sheets) sheets = [NSMutableDictionary new];
    sheets[@(id)] = s;
    dispatch_group_async(s->work, lab_queue(YES), ^{
        s->paper = canvas(MIN(w, 12000), MIN(h, 12000), NO);
        if (s->paper.data) memset(s->paper.data.mutableBytes, white ? 0xff : 0x1e, s->paper.data.length);
    });
    return id;
}
void lab_table_photo(uint32_t id, const uint8_t *path, size_t pn, const float *p, size_t n, const float *geo, size_t gn, int32_t x, int32_t y, uint32_t w, uint32_t h) {
    GRSheet *s = sheets[@(id)];
    if (!s) return;
    NSString *file = str(path, pn);
    NSData *params = lab_params(p, n), *shape = lab_shape(geo, gn);
    dispatch_group_async(s->work, lab_queue(YES), ^{
        @autoreleasepool {
            if (!lab_job_wanted(id) || !s->paper.data) return;
            uint32_t pw = 0, ph = 0;
            NSData *d = lab_develop(file, MIN(8000, MAX(600, MAX(w, h))), params, shape, NO, NO, ^CGSize(CGSize own) { return CGSizeMake(w, h); }, &pw, &ph);
            if (d) {
                uint8_t *to = s->paper.data.mutableBytes; const uint8_t *from = d.bytes;
                int left = MAX(0, x), right = MIN(s->paper.w, x + (int)pw);
                for (int r = 0; r < (int)ph && right > left; r++) if (y + r >= 0 && y + r < s->paper.h)
                    memcpy(to + ((size_t)(y + r) * s->paper.w + left) * 4, from + ((size_t)r * pw + left - x) * 4, (size_t)(right - left) * 4);
            } else s->blank++;
            s->done++;
        }
    });
}

void lab_sheet_save(uint32_t id, const uint8_t *dest, size_t dn) {
    GRSheet *s = sheets[@(id)];
    if (!s) return;
    NSString *to = str(dest, dn);
    dispatch_group_async(s->work, lab_queue(YES), ^{
        @autoreleasepool {
            BOOL ok = lab_job_wanted(id) && s->paper.data && s->blank < s->done;
            if (ok) {
                ok = lab_write(s->paper.data, s->paper.w, s->paper.h, NO, nil, s->table ? @"light table" : @"contact sheet", to, DPI);
            }
            if (s->paper.c) CGContextRelease(s->paper.c);
            s->paper = (Canvas){ 0 };
            s->over = YES;
            lab_job_done(id, ok ? 1 : -1, nil, 0, 0);
        }
    });
}

uint32_t lab_sheet_done(uint32_t id) { GRSheet *s = sheets[@(id)]; return s ? s->done : 0; }

// Forgets a sheet. One still in progress stops after the frame in hand and leaves no file; `wait` until it has.
// Returns how many photos couldn't be opened.
uint32_t lab_sheet_end(uint32_t id, int32_t wait) {
    GRSheet *s = sheets[@(id)];
    if (!s) return 0;
    [sheets removeObjectForKey:@(id)];
    lab_cancel(id);
    if (wait) dispatch_group_wait(s->work, DISPATCH_TIME_FOREVER);
    dispatch_group_notify(s->work, lab_queue(YES), ^{ if (!s->over) lab_job_done(id, -2, nil, 0, 0); });
    return s->blank;
}
