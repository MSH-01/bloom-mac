// The Loupe: composes ring, neck, rim, shadow and magnified photo into one picture on the GPU.
// Where it sits and what it shows are decided in loupe.blood; photos come from lab.m as finished pixels.
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <mach/mach.h>
#include <simd/simd.h>

// Matches the order in Lab.loupe_params, loupe.blood. All lengths are screen pixels, all photo places are pixels of the finished crop.
typedef struct {
    simd_float2 ring, lens;       // centres, in the picture being drawn
    float hole, ring_out, inner, outer; // radii
    float fillet, px, zoom, fade; // neck curve, pixels per point, screen pixels per photo pixel, how far the sharp picture has faded in
    simd_float2 at, photo;        // photo place at the lens's centre; photo size
    simd_float4 base, sharp;      // x, y, w, h the two pictures cover
    simd_float4 more;             // has base, has sharp, overall opacity, tab width
} Glass;

static NSString *const SHADER = @"#include <metal_stdlib>\nusing namespace metal;\n"
"struct Glass { float2 ring, lens; float hole, ring_out, inner, outer, fillet, px, zoom, fade; float2 at, photo; float4 base, sharp, more; };\n"
"constexpr sampler smp(coord::normalized, filter::linear, address::clamp_to_edge);\n"
// B-spline from four bilinear taps: an enlarged thumbnail reads as soft, not blocky.
"static float3 soft(texture2d<float> t, float2 uv) {\n"
"  float2 n = float2(t.get_width(), t.get_height()), p = uv * n - 0.5, f = fract(p); p = floor(p);\n"
"  float2 w0 = (1-f)*(1-f)*(1-f)/6, w1 = (4 - 6*f*f + 3*f*f*f)/6, w3 = f*f*f/6, w2 = 1 - w0 - w1 - w3, a = w0 + w1, b = w2 + w3;\n"
"  float2 u = (p - 0.5 + w1/a) / n, v = (p + 1.5 + w3/b) / n;\n"
"  return a.y*(a.x*t.sample(smp, u).rgb + b.x*t.sample(smp, float2(v.x, u.y)).rgb) + b.y*(a.x*t.sample(smp, float2(u.x, v.y)).rgb + b.x*t.sample(smp, v).rgb);\n"
"}\n"
// Distance to the outline: two circles joined by a neck whose sides are arcs touching both.
"static float outline(float2 p, constant Glass &g) {\n"
"  float2 axis = g.lens - g.ring; float d = length(axis); axis /= d;\n"
"  float2 q = p - g.ring; q = float2(dot(q, axis), abs(dot(q, float2(-axis.y, axis.x))));\n"
"  float s = min(length(q) - g.ring_out, length(q - float2(d, 0)) - g.outer);\n"
"  float a = g.ring_out + g.fillet, b = g.outer + g.fillet;\n"
"  float fx = (a*a - b*b + d*d) / (2*d); float2 f = float2(fx, sqrt(max(a*a - fx*fx, 0.0)));\n"
"  bool in = q.x*f.y - q.y*f.x >= 0 && (d - q.x)*f.y - q.y*(d - f.x) >= 0;\n" // under both lines to the arc's centre
"  return in ? min(s, g.fillet - length(q - f)) : s;\n"
"}\n"
"static float cover(float d) { return saturate(0.5 - d); }\n"
"static float3 encode(float3 c) { c = saturate(c); return select(1.055*pow(c, 1/2.4) - 0.055, 12.92*c, c <= 0.0031308); }\n"
"kernel void loupe(texture2d<float> base [[texture(0)]], texture2d<float> sharp [[texture(1)]], texture2d<float, access::write> out [[texture(2)]],\n"
"                  constant Glass &g [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {\n"
"  float2 p = float2(at) + 0.5, q = p - g.lens;\n"
"  float s = outline(p, g), lens = length(q) - g.inner;\n"
// A tab rises from the rim to carry the zoom level.
"  float2 t = abs(q - float2(0, g.inner)) - float2(g.more.w/2 - 7*g.px, 9*g.px);\n"
"  float tab = length(max(t, 0.0)) + min(max(t.x, t.y), 0.0) - 7*g.px, k = 7*g.px, h = max(k - abs(lens + tab), 0.0) / k;\n"
"  float hole = max(lens, -tab) + h*h*k/4;\n"
"  float4 c = 0;\n" // premultiplied while composing
"  float drop = outline(p - float2(0, 5*g.px), g) / (13*g.px);\n"
"  if (s > -1) c = float4(0, 0, 0, 0.62 * exp(-pow(max(drop, 0.0), 2.0) * 1.6) * (1 - smoothstep(0.7, 1.7, drop)) * (1 - cover(s)));\n"
"  float body = cover(s) * (1 - cover(length(p - g.ring) - g.hole)), glass = cover(hole);\n"
"  if (body > 0) {\n"
"    float lit = saturate(1 - abs(s + 0.75*g.px) / (0.75*g.px)) * (0.30 - 0.14 * q.y / g.outer), inset = saturate(1 - abs(hole - 0.6*g.px) / (0.6*g.px)) * 0.45;\n"
"    float3 ink = mix(mix(float3(0.145), float3(1), lit), float3(0), inset); float a = mix(0.955, 0.98, max(lit, inset));\n"
"    c += float4(ink * a, a) * body * (1 - glass);\n"
"  }\n"
"  if (glass > 0) {\n"
"    float2 w = g.at + q / g.zoom;\n"
"    float3 v = float3(0.0075);\n"
"    float2 e = min(w, g.photo - w); float on = saturate(0.5 + min(e.x, e.y) * g.zoom);\n"
"    if (on > 0) {\n"
"      float3 x = v;\n"
"      if (g.more.x > 0) { float2 b = min(w - g.base.xy, g.base.xy + g.base.zw - w); if (min(b.x, b.y) > -1) x = soft(base, (w - g.base.xy) / g.base.zw); }\n"
"      if (g.more.y > 0) {\n"
"        float2 lo = w - g.sharp.xy, hi = g.sharp.xy + g.sharp.zw - w; float r = 1e6;\n" // blends into the soft picture, except at the photo's own edges
"        if (g.sharp.x > 0.5) r = min(r, lo.x); if (g.sharp.y > 0.5) r = min(r, lo.y);\n"
"        if (g.sharp.x + g.sharp.z < g.photo.x - 0.5) r = min(r, hi.x); if (g.sharp.y + g.sharp.w < g.photo.y - 0.5) r = min(r, hi.y);\n"
"        float m = saturate(r * g.zoom / 24) * g.fade;\n"
"        if (m > 0) x = mix(x, sharp.sample(smp, lo / g.sharp.zw).rgb, m);\n"
"      }\n"
"      v = mix(v, x, on);\n"
"    }\n"
"    float shade = 1 - 0.22 * smoothstep(-7*g.px, 0.0, hole);\n" // the rim's own shadow on the glass
"    c += float4(encode(v) * shade, 1) * glass;\n"
"  }\n"
"  c.rgb /= max(c.a, 1e-4); c.a *= g.more.z;\n"
"  out.write(c, at);\n"
"}\n";

static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLComputePipelineState> pipe_;
static id<MTLTexture> base_tex, sharp_tex, canvas, blank;
static uint32_t base_job;
static double spent[2], worst; static uint32_t frames;

static BOOL ready(void) {
    if (pipe_) return YES;
    dev = MTLCreateSystemDefaultDevice(); queue = [dev newCommandQueue];
    NSError *e = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:SHADER options:nil error:&e];
    id<MTLFunction> f = [lib newFunctionWithName:@"loupe"];
    if (f) pipe_ = [dev newComputePipelineStateWithFunction:f error:&e];
    if (!pipe_) NSLog(@"loupe: %@", e);
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB width:1 height:1 mipmapped:NO];
    blank = [dev newTextureWithDescriptor:d];
    return pipe_ != nil;
}
static id<MTLTexture> photo(NSData *d, uint32_t w, uint32_t h) {
    if (!d || !w || !h || d.length < (size_t)w * h * 4) return nil;
    MTLTextureDescriptor *k = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB width:w height:h mipmapped:NO];
    k.usage = MTLTextureUsageShaderRead; k.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [dev newTextureWithDescriptor:k];
    [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:d.bytes bytesPerRow:(size_t)w * 4];
    return t;
}

// Pictures already on screen, shared rather than copied, so the lens has something to show at once.
// The small ones are kept up to 64 MB, oldest out first; of the large ones only the latest preview.
typedef struct { uint32_t job, w, h; } Kept;
static NSMutableDictionary<NSNumber *, NSArray *> *small;
static NSMutableArray<NSNumber *> *order;
static size_t held;
static NSArray *large;
static uint32_t large_job;
void loupe_keep(uint32_t job, NSData *d, uint32_t w, uint32_t h) { // main thread only, from lab_take
    if (!small) { small = [NSMutableDictionary new]; order = [NSMutableArray new]; }
    NSArray *it = @[ d, @(w), @(h) ];
    if (d.length > 1 << 20) { large = it; large_job = job; return; }
    small[@(job)] = it; [order addObject:@(job)]; held += d.length;
    while (held > 64u << 20) { NSNumber *old = order.firstObject; held -= [small[old][0] length]; [small removeObjectForKey:old]; [order removeObjectAtIndex:0]; }
}
// Uses a picture that lab_take has handed over as the soft one. 0 when it is no longer held.
int32_t lab_loupe_base(uint32_t job) {
    if (!ready()) return 0;
    if (job && job == base_job && base_tex) return 1;
    NSArray *it = job == large_job ? large : small[@(job)];
    id<MTLTexture> t = it ? photo(it[0], [it[1] unsignedIntValue], [it[2] unsignedIntValue]) : nil;
    if (!t) return 0;
    base_tex = t; base_job = job;
    return 1;
}
NSData *lab_pixels(uint32_t job, uint32_t *w, uint32_t *h);
// Moves a finished close-up onto the glass. width << 32 | height.
uint64_t lab_loupe_sharp(uint32_t job) {
    uint32_t w = 0, h = 0;
    NSData *d = lab_pixels(job, &w, &h);
    id<MTLTexture> t = ready() ? photo(d, w, h) : nil;
    if (!t) return 0;
    sharp_tex = t;
    return (uint64_t)w << 32 | h;
}
void lab_loupe_drop(void) { base_tex = nil; sharp_tex = nil; canvas = nil; base_job = 0; }

int32_t lab_loupe_draw(const float *p, size_t n, uint8_t *out, size_t cap, uint32_t side) {
    @autoreleasepool {
        if (n * 4 != sizeof(Glass) || cap < (size_t)side * side * 4 || !ready()) return 0;
        double t0 = CACurrentMediaTime();
        Glass g; memcpy(&g, p, sizeof g);
        if (canvas.width != side) {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:side height:side mipmapped:NO];
            d.usage = MTLTextureUsageShaderWrite; d.storageMode = MTLStorageModeShared;
            canvas = [dev newTextureWithDescriptor:d];
        }
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLComputeCommandEncoder> c = [cb computeCommandEncoder];
        [c setComputePipelineState:pipe_];
        [c setTexture:base_tex ?: blank atIndex:0]; [c setTexture:sharp_tex ?: blank atIndex:1]; [c setTexture:canvas atIndex:2];
        [c setBytes:&g length:sizeof g atIndex:0];
        NSUInteger tw = pipe_.threadExecutionWidth;
        [c dispatchThreads:MTLSizeMake(side, side, 1) threadsPerThreadgroup:MTLSizeMake(tw, pipe_.maxTotalThreadsPerThreadgroup / tw, 1)];
        [c endEncoding]; [cb commit]; [cb waitUntilCompleted];
        if (cb.error) { NSLog(@"loupe: gpu %@", cb.error); return 0; }
        [canvas getBytes:out bytesPerRow:side * 4 fromRegion:MTLRegionMake2D(0, 0, side, side) mipmapLevel:0];
        double dt = CACurrentMediaTime() - t0;
        spent[0] += dt; worst = MAX(worst, dt); frames++;
        return 1;
    }
}

// The pointer in the window's own coordinates, x << 32 | y in points, or 0 when it is elsewhere.
uint64_t lab_loupe_pointer(void) {
    NSWindow *w = NSApp.keyWindow;
    if (!w || getenv("GR_LABTEST")) return 0;
    NSPoint p = [w convertPointFromScreen:NSEvent.mouseLocation]; NSSize s = w.contentView.bounds.size;
    if (p.x < 1 || p.y < 1 || p.x >= s.width || p.y >= s.height) return 0;
    return (uint64_t)p.x << 32 | (uint64_t)(s.height - p.y);
}

// ---------------------------------------------------------------- For the lab test (GR_LABTEST=loupe)
// Events are queued for our own window. The real pointer never moves, and the window ignores it.
static NSWindow *stage(void) { for (NSWindow *x in NSApp.windows) if (x.isVisible && x.styleMask & NSWindowStyleMaskResizable) return x; return nil; }
// kind 0 move, 1 click, 2 press, 3 drag, 4 let go, 5 right click, 6 double click
void lab_test_mouse(int32_t kind, float x, float y) {
    NSWindow *w = stage(); if (!w) return;
    w.ignoresMouseEvents = YES;
    for (NSView *v in w.contentView.superview.subviews) { // or AppKit reports that the real pointer has left
        for (NSTrackingArea *t in v.trackingAreas) [v removeTrackingArea:t];
        for (NSView *u in v.subviews) for (NSTrackingArea *t in u.trackingAreas) [u removeTrackingArea:t];
    }
    NSPoint p = NSMakePoint(x, w.contentView.bounds.size.height - y);
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSEventType all[7][4] = { { NSEventTypeMouseMoved }, { NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp }, { NSEventTypeLeftMouseDown }, { NSEventTypeLeftMouseDragged }, { NSEventTypeLeftMouseUp },
        { NSEventTypeRightMouseDown, NSEventTypeRightMouseUp }, { NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp, NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp } };
    for (int i = 0; i < 4; i++) if (all[kind][i])
        [NSApp postEvent:[NSEvent mouseEventWithType:all[kind][i] location:p modifierFlags:0 timestamp:now windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:kind ? 1 + i / 2 : 0 pressure:kind != 0] atStart:NO];
}
void lab_test_press(const uint8_t *p, size_t n, uint32_t code) {
    NSString *k = [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding];
    NSWindow *w = stage();
    for (NSNumber *t in @[ @(NSEventTypeKeyDown), @(NSEventTypeKeyUp) ])
        [NSApp postEvent:[NSEvent keyEventWithType:t.unsignedIntegerValue location:NSZeroPoint modifierFlags:[k isEqualToString:@"?"] ? NSEventModifierFlagShift : 0 timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:w.windowNumber context:nil characters:k charactersIgnoringModifiers:k isARepeat:NO keyCode:code] atStart:NO];
}
// How far down the middle of the close button is.
float lab_test_lights(void) {
    NSWindow *w = stage(); NSView *b = [w standardWindowButton:NSWindowCloseButton]; if (!b) return 0;
    NSRect r = [b convertRect:b.bounds toView:nil];
    return w.frame.size.height - NSMidY(r);
}
// 1 when the app is active, 2 when its window has the keyboard: both, or a first click only wakes the window.
uint32_t lab_test_awake(void) { return (NSApp.isActive ? 1 : 0) | (stage().isKeyWindow ? 2 : 0); }
uint64_t lab_test_us(void) { return (uint64_t)(CACurrentMediaTime() * 1e6); }
uint64_t lab_test_mb(void) { // memory charged to the app, graphics included
    task_vm_info_data_t i; mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&i, &n) == KERN_SUCCESS ? i.phys_footprint >> 20 : 0;
}
// Mean << 32 | worst microseconds to compose a frame since last asked.
uint64_t lab_test_cost(void) {
    uint64_t r = frames ? (uint64_t)(spent[0] / frames * 1e6) << 32 | (uint64_t)(worst * 1e6) : 0;
    spent[0] = worst = 0; frames = 0;
    return r;
}
