// Film Lab host: decodes photos to linear light, runs film.metal on the GPU and writes the results.
// The film model itself (which constants go in) belongs to lab.blood.
#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#include <objc/runtime.h>
#include <stdatomic.h>

// Moves a finished photo into place without ever replacing one: if the name is taken it becomes "name 2.jpg", "name 3.jpg"...
static BOOL publish_new(NSURL *from, NSString *dest) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = dest.stringByDeletingLastPathComponent, *stem = dest.stringByDeletingPathExtension, *ext = dest.pathExtension;
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]) return NO;
    NSString *part = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.part", NSUUID.UUID.UUIDString]];
    if (![fm moveItemAtPath:from.path toPath:part error:nil]) return NO; // same volume from here on
    for (int n = 1; n < 10000; n++) {
        NSString *to = n == 1 ? dest : [NSString stringWithFormat:@"%@ %d.%@", stem, n, ext];
        if (renamex_np(part.fileSystemRepresentation, to.fileSystemRepresentation, RENAME_EXCL) == 0) return YES;
        if (errno != EEXIST) break;
    }
    [fm removeItemAtPath:part error:nil];
    return NO;
}
#define SLOTS 8192
#define PARAMS 1790
#include <sys/stdio.h>
static NSString *str(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }

// A request is known by a handle, never just its slot, so a late worker can't answer someone else's question.
typedef struct { uint32_t id, w, h; int state; BOOL running; NSData *pixels; } Job; // 0 pending, 1 done, -1 failed, -2 superseded
static Job jobs[SLOTS];
static uint32_t next_job;
static NSLock *lock;
static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static NSDictionary<NSString *, id<MTLComputePipelineState>> *pipes;
static CIContext *ci;
static CGColorSpaceRef linear_srgb, p3, srgb;
static dispatch_queue_t preview_q, thumb_q, export_q;
static _Atomic uint32_t preview_gen;
static NSCache<NSString *, id<MTLTexture>> *cache;

typedef struct { simd_float2 origin; float pitch, seed; } Region;
typedef struct { simd_float4 r0, r1, r2; } Finish;
static const Finish TO_SRGB = { { 1, 0, 0, 0 }, { 0, 1, 0, 0 }, { 0, 0, 1, 0 } };
static const Finish TO_P3 = { { .8224621f, .1775380f, 0, 0 }, { .0331941f, .9668058f, 0, 0 }, { .0170827f, .0723974f, .9105199f, 0 } };

static NSString *resource(NSString *name) {
    NSString *p = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:name];
    if ([NSFileManager.defaultManager fileExistsAtPath:p]) return p;
    return [@"resources" stringByAppendingPathComponent:name]; // running from the source tree
}

int32_t lab_init(void) {
    lock = [NSLock new];
    dev = MTLCreateSystemDefaultDevice();
    queue = [dev newCommandQueue];
    NSError *e = nil;
    NSString *src = [NSString stringWithContentsOfFile:resource(@"film.metal") encoding:NSUTF8StringEncoding error:&e];
    id<MTLLibrary> lib = src ? [dev newLibraryWithSource:src options:nil error:&e] : nil;
    NSMutableDictionary *all = [NSMutableDictionary new];
    for (NSString *n in @[ @"expose", @"halate", @"inhibit", @"noise", @"develop", @"finish" ]) {
        id<MTLFunction> f = [lib newFunctionWithName:n];
        id<MTLComputePipelineState> s = f ? [dev newComputePipelineStateWithFunction:f error:&e] : nil;
        if (!s) { NSLog(@"lab: %@: %@", n, e); return 0; }
        all[n] = s;
    }
    pipes = all;
    linear_srgb = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
    p3 = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    ci = [CIContext contextWithMTLDevice:dev options:@{ kCIContextWorkingColorSpace : (__bridge id)linear_srgb,
        kCIContextWorkingFormat : @(kCIFormatRGBAh), kCIContextCacheIntermediates : @NO }];
    cache = [NSCache new];
    cache.totalCostLimit = 3ull << 30;
    dispatch_queue_attr_t hi = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
    dispatch_queue_attr_t lo = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
    preview_q = dispatch_queue_create("gr.lab.preview", hi);
    thumb_q = dispatch_queue_create("gr.lab.thumb", lo);
    export_q = dispatch_queue_create("gr.lab.export", lo);
    return 1;
}
uint64_t lab_resource(const uint8_t *n, size_t nn, uint8_t *out, size_t cap) {
    const char *u = resource(str(n, nn)).UTF8String; size_t len = strlen(u);
    if (len > cap) return 0;
    memcpy(out, u, len); return len;
}

static id<MTLTexture> texture(NSUInteger w, NSUInteger h, MTLPixelFormat f, MTLStorageMode m) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
    d.storageMode = m;
    return [dev newTextureWithDescriptor:d];
}
static BOOL is_raw(NSString *path) { return [@[ @"dng" ] containsObject:path.pathExtension.lowercaseString]; }

// The photo upright in linear sRGB (values outside 0...1 allowed), longest edge at most `edge` (0 = full size).
static id<MTLTexture> load(NSString *path, uint32_t edge) {
    NSDate *when = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil][NSFileModificationDate];
    NSString *key = [NSString stringWithFormat:@"%@|%u|%f", path, edge, when.timeIntervalSince1970];
    id<MTLTexture> hit = [cache objectForKey:key];
    if (hit) return hit;
    NSURL *url = [NSURL fileURLWithPath:path];
    CIImage *im = nil;
    if (is_raw(path)) {
        CIRAWFilter *f = [CIRAWFilter filterWithImageURL:url];
        f.boostAmount = 0; f.boostShadowAmount = 0; f.gamutMappingEnabled = NO; // scene light, no camera look
        f.extendedDynamicRangeAmount = 1;
        im = f.outputImage;
    } else im = [CIImage imageWithContentsOfURL:url options:@{ kCIImageApplyOrientationProperty : @YES }];
    if (!im || CGRectIsInfinite(im.extent) || CGRectIsEmpty(im.extent)) return nil;
    double w = im.extent.size.width, h = im.extent.size.height, k = edge ? MIN(1.0, edge / MAX(w, h)) : 1.0;
    if (k < 1) {
        CIFilter *s = [CIFilter filterWithName:@"CILanczosScaleTransform"];
        [s setValue:[im imageByClampingToExtent] forKey:kCIInputImageKey];
        [s setValue:@(k) forKey:kCIInputScaleKey]; [s setValue:@1 forKey:kCIInputAspectRatioKey];
        CGRect box = im.extent;
        im = s.outputImage;
        im = [im imageByApplyingTransform:CGAffineTransformMakeTranslation(-box.origin.x * k, -box.origin.y * k)];
    } else im = [im imageByApplyingTransform:CGAffineTransformMakeTranslation(-im.extent.origin.x, -im.extent.origin.y)];
    NSUInteger tw = MAX(1, (NSUInteger)floor(w * k + 1e-6)), th = MAX(1, (NSUInteger)floor(h * k + 1e-6));
    id<MTLTexture> t = texture(tw, th, MTLPixelFormatRGBA16Float, MTLStorageModePrivate);
    CIRenderDestination *d = [[CIRenderDestination alloc] initWithMTLTexture:t commandBuffer:nil];
    d.colorSpace = linear_srgb; d.flipped = YES;
    NSError *e = nil;
    CIRenderTask *task = [ci startTaskToRender:im fromRect:CGRectMake(0, 0, tw, th) toDestination:d atPoint:CGPointZero error:&e];
    if (!task || ![task waitUntilCompletedAndReturnError:&e]) { NSLog(@"lab: decode %@", e); return nil; }
    [cache setObject:t forKey:key cost:tw * th * 8];
    return t;
}

static void run(id<MTLCommandBuffer> cb, NSString *pipe, NSArray<id<MTLTexture>> *tex, const void *p, size_t pn, const void *r, size_t rn) {
    id<MTLComputeCommandEncoder> c = [cb computeCommandEncoder];
    id<MTLComputePipelineState> s = pipes[pipe];
    [c setComputePipelineState:s];
    for (NSUInteger i = 0; i < tex.count; i++) [c setTexture:tex[i] atIndex:i];
    if (pn > 4096) [c setBuffer:[dev newBufferWithBytes:p length:pn options:0] offset:0 atIndex:0];
    else if (pn) [c setBytes:p length:pn atIndex:0];
    if (rn) [c setBytes:r length:rn atIndex:1];
    id<MTLTexture> out = tex.lastObject;
    NSUInteger tw = s.threadExecutionWidth;
    [c dispatchThreads:MTLSizeMake(out.width, out.height, 1) threadsPerThreadgroup:MTLSizeMake(tw, s.maxTotalThreadsPerThreadgroup / tw, 1)];
    [c endEncoding];
}
static id<MTLTexture> blur(id<MTLCommandBuffer> cb, id<MTLTexture> t, float sigma) {
    if (sigma < 0.25f) return t;
    id<MTLTexture> o = texture(t.width, t.height, t.pixelFormat, MTLStorageModePrivate);
    MPSImageGaussianBlur *g = [[MPSImageGaussianBlur alloc] initWithDevice:dev sigma:MIN(sigma, 160.0f)];
    g.edgeMode = MPSImageEdgeModeClamp;
    [g encodeToCommandBuffer:cb sourceTexture:t destinationTexture:o];
    return o;
}

// Runs the whole process. `crop` is in pixels of src; an empty crop means everything.
static NSData *render(id<MTLTexture> src, const float *p, CGRect crop, const Finish *m) {
    @autoreleasepool {
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        NSUInteger full = MAX(src.width, src.height);
        // Room for halation and development to arrive from outside the crop: three sigmas of the widest blurs.
        double margin = p ? ceil(3 * (2.2 * p[41] + p[49]) * full / p[46]) + 4 : 0;
        CGRect all = CGRectMake(0, 0, src.width, src.height), want = CGRectIsEmpty(crop) ? all : CGRectIntegral(CGRectIntersection(crop, all));
        CGRect area = CGRectIntegral(CGRectIntersection(CGRectInset(want, -margin, -margin), all));
        NSUInteger w = area.size.width, h = area.size.height;
        id<MTLTexture> in = src, out = nil;
        if (!CGRectEqualToRect(area, all)) {
            in = texture(w, h, src.pixelFormat, MTLStorageModePrivate);
            id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
            [b copyFromTexture:src sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(area.origin.x, area.origin.y, 0) sourceSize:MTLSizeMake(w, h, 1)
                     toTexture:in destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
            [b endEncoding];
        }
        if (p) {
            size_t pn = PARAMS * sizeof(float);
            Region r = { { (float)area.origin.x, (float)area.origin.y }, p[46] / full, p[50] };
            id<MTLTexture> (^tmp)(void) = ^{ return texture(w, h, MTLPixelFormatRGBA16Float, MTLStorageModePrivate); };
            id<MTLTexture> e = tmp();
            run(cb, @"expose", @[ in, e ], p, pn, NULL, 0);
            e = blur(cb, e, p[48] / r.pitch);
            if (p[38] > 0.0005f) {
                id<MTLTexture> o = tmp();
                run(cb, @"halate", @[ e, blur(cb, e, p[41] / r.pitch), blur(cb, e, 2.2f * p[41] / r.pitch), o ], p, pn, NULL, 0);
                e = o;
            }
            id<MTLTexture> inh = tmp(), n = tmp(), c = tmp();
            run(cb, @"inhibit", @[ e, inh ], p, pn, NULL, 0);
            inh = blur(cb, inh, p[49] / r.pitch);
            // Gaussian equivalent of a dye cloud of diameter d is 0.32 d; the rest is the pixel's own averaging.
            Region r2 = r; r2.seed += 101;
            run(cb, @"noise", @[ n ], NULL, 0, &r, sizeof r);
            run(cb, @"noise", @[ c ], NULL, 0, &r2, sizeof r2);
            n = blur(cb, n, hypotf(0.32f * p[45] / r.pitch, 0.29f));
            c = blur(cb, c, hypotf(0.32f * 2.3f * p[45] / r.pitch, 0.29f));
            out = tmp();
            run(cb, @"develop", @[ e, inh, n, c, out ], p, pn, &r, sizeof r);
        } else out = in;
        NSUInteger ow = want.size.width, oh = want.size.height;
        id<MTLTexture> fin = texture(ow, oh, MTLPixelFormatRGBA8Unorm, MTLStorageModeShared);
        simd_int2 off = { (int)(want.origin.x - area.origin.x), (int)(want.origin.y - area.origin.y) };
        run(cb, @"finish", @[ out, fin ], m, sizeof *m, &off, sizeof off);
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.error) { NSLog(@"lab: gpu %@", cb.error); return nil; }
        NSMutableData *d = [NSMutableData dataWithLength:ow * oh * 4];
        [fin getBytes:d.mutableBytes bytesPerRow:ow * 4 fromRegion:MTLRegionMake2D(0, 0, ow, oh) mipmapLevel:0];
        objc_setAssociatedObject(d, "w", @(ow), OBJC_ASSOCIATION_RETAIN); objc_setAssociatedObject(d, "h", @(oh), OBJC_ASSOCIATION_RETAIN);
        return d;
    }
}

static uint32_t new_job(void) {
    [lock lock];
    do next_job++; while (jobs[next_job % SLOTS].running || next_job < SLOTS); // handles below SLOTS are never used
    uint32_t id = next_job;
    jobs[id % SLOTS] = (Job){ .id = id, .running = YES };
    [lock unlock];
    return id;
}
static BOOL wanted(uint32_t id) { [lock lock]; BOOL y = jobs[id % SLOTS].id == id; [lock unlock]; return y; }
static void finish_job(uint32_t id, int state, NSData *pixels, uint32_t w, uint32_t h) {
    [lock lock];
    Job *j = &jobs[id % SLOTS];
    j->running = NO;
    if (j->id == id) { j->state = state; j->pixels = pixels; j->w = w; j->h = h; }
    [lock unlock];
}
void lab_cancel(uint32_t id) {
    [lock lock];
    Job *j = &jobs[id % SLOTS];
    if (j->id == id) { j->id = 0; j->pixels = nil; }
    [lock unlock];
}
static NSData *copy_params(const float *p, size_t n) { return n >= PARAMS ? [NSData dataWithBytes:p length:n * sizeof(float)] : nil; }

// kind 0: main preview, only the newest matters. kind 1: thumbnails.
// For a preview, w x h > 0 shows that window of the full-size photo centred on (cx, cy), in 0...1.
uint32_t lab_render(int32_t kind, const uint8_t *path, size_t pn, const float *p, size_t n, uint32_t edge, uint32_t w, uint32_t h, float cx, float cy) {
    uint32_t s = new_job();
    NSString *file = str(path, pn);
    NSData *params = copy_params(p, n);
    uint32_t gen = kind == 0 ? ++preview_gen : 0;
    dispatch_async(kind == 0 ? preview_q : thumb_q, ^{
        @autoreleasepool {
            if (!wanted(s) || (kind == 0 && gen != preview_gen)) { finish_job(s, -2, nil, 0, 0); return; }
            BOOL zoom = w > 0 && kind == 0;
            id<MTLTexture> t = load(file, zoom ? 0 : edge);
            CGRect crop = CGRectZero;
            if (t && zoom) {
                double cw = MIN(w, t.width), ch = MIN(h, t.height);
                crop = CGRectMake(floor(MIN(MAX(cx * t.width - cw / 2, 0), t.width - cw)), floor(MIN(MAX(cy * t.height - ch / 2, 0), t.height - ch)), cw, ch);
            }
            if (t && kind == 1 && w && h) { // thumbnails fill a w:h shape
                double cw = MIN(t.width, (double)t.height * w / h), ch = MIN(t.height, (double)t.width * h / w);
                crop = CGRectMake(floor((t.width - cw) / 2), floor((t.height - ch) / 2), floor(cw), floor(ch));
            }
            NSData *d = t ? render(t, params.bytes, crop, &TO_SRGB) : nil;
            finish_job(s, d ? 1 : -1, d, [objc_getAssociatedObject(d, "w") unsignedIntValue], [objc_getAssociatedObject(d, "h") unsignedIntValue]);
        }
    });
    return s;
}
int32_t lab_state(uint32_t id) {
    [lock lock]; Job *j = &jobs[id % SLOTS]; int s = j->id == id ? j->state : -2; [lock unlock];
    return s;
}
int32_t lab_wait(uint32_t id) { int s; while ((s = lab_state(id)) == 0) usleep(20000); return s; }
uint64_t lab_take(uint32_t s, uint8_t *out, size_t cap) { // width << 32 | height
    [lock lock];
    Job *j = &jobs[s % SLOTS];
    NSData *d = j->id == s && j->state == 1 ? j->pixels : nil;
    uint64_t r = (uint64_t)j->w << 32 | j->h;
    if (d) j->pixels = nil;
    [lock unlock];
    if (!d || d.length > cap) return 0;
    memcpy(out, d.bytes, d.length);
    return r;
}

uint32_t lab_export(const uint8_t *path, size_t pn, const uint8_t *dest, size_t dn, const uint8_t *film, size_t fn, const float *p, size_t n) {
    uint32_t s = new_job();
    NSString *file = str(path, pn), *to = str(dest, dn), *name = str(film, fn);
    NSData *params = copy_params(p, n);
    dispatch_async(export_q, ^{
        @autoreleasepool {
            id<MTLTexture> t = params ? load(file, 0) : nil;
            NSData *d = t ? render(t, params.bytes, CGRectZero, &TO_P3) : nil;
            [cache removeAllObjects]; // full-size textures are large and the batch won't revisit them
            BOOL ok = NO;
            if (d) {
                size_t w = t.width, h = t.height;
                CGDataProviderRef pr = CGDataProviderCreateWithCFData((__bridge CFDataRef)d);
                CGImageRef im = CGImageCreate(w, h, 8, 32, w * 4, p3, (CGBitmapInfo)kCGImageAlphaNoneSkipLast, pr, NULL, false, kCGRenderingIntentDefault);
                CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:file], NULL);
                NSDictionary *old = src ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL)) : @{};
                NSMutableDictionary *meta = [NSMutableDictionary new]; // keep when, where and how it was shot
                for (NSString *k in @[ (id)kCGImagePropertyExifDictionary, (id)kCGImagePropertyGPSDictionary, (id)kCGImagePropertyTIFFDictionary, (id)kCGImagePropertyExifAuxDictionary ])
                    if (old[k]) meta[k] = [old[k] mutableCopy];
                NSMutableDictionary *tiff = meta[(id)kCGImagePropertyTIFFDictionary] ?: [NSMutableDictionary new];
                tiff[(id)kCGImagePropertyTIFFOrientation] = @1;
                tiff[(id)kCGImagePropertyTIFFSoftware] = [@"GR Transfer Film Lab: " stringByAppendingString:name];
                meta[(id)kCGImagePropertyTIFFDictionary] = tiff;
                NSMutableDictionary *exif = meta[(id)kCGImagePropertyExifDictionary];
                exif[(id)kCGImagePropertyExifPixelXDimension] = @(w); exif[(id)kCGImagePropertyExifPixelYDimension] = @(h);
                [exif removeObjectForKey:(id)kCGImagePropertyExifMakerNote];
                meta[(id)kCGImagePropertyOrientation] = @1;
                meta[(id)kCGImageDestinationLossyCompressionQuality] = @0.95;
                NSURL *tmp = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"gr-lab-%d-%u.jpg", getpid(), s]]];
                CGImageDestinationRef out = CGImageDestinationCreateWithURL((__bridge CFURLRef)tmp, CFSTR("public.jpeg"), 1, NULL);
                if (out && im) { CGImageDestinationAddImage(out, im, (__bridge CFDictionaryRef)meta); ok = CGImageDestinationFinalize(out) && publish_new(tmp, to); }
                if (out) CFRelease(out);
                if (src) CFRelease(src);
                CGImageRelease(im); CGDataProviderRelease(pr);
            }
            finish_job(s, ok ? 1 : -1, nil, 0, 0);
        }
    });
    return s;
}

uint64_t lab_pick_folder(uint8_t *out, size_t cap) {
    NSOpenPanel *o = [NSOpenPanel openPanel];
    o.canChooseDirectories = YES; o.canChooseFiles = NO; o.prompt = @"Add"; o.message = @"Choose a folder of photos for the Film Lab";
    if ([o runModal] != NSModalResponseOK) return 0;
    const char *u = o.URL.path.UTF8String; size_t n = strlen(u);
    if (n > cap) return 0;
    memcpy(out, u, n); return n;
}
