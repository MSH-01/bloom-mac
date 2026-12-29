// OS transports for GR Transfer: CoreBluetooth, CoreWLAN, NSURLSession, ImageIO.
// Everything here is asynchronous and polled; the app logic lives in Blood.
#import <AppKit/AppKit.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <CoreLocation/CoreLocation.h>
#import <CoreWLAN/CoreWLAN.h>
#import <ImageCaptureCore/ImageCaptureCore.h>
#import <ImageIO/ImageIO.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <stdatomic.h>

#define MAX_REQ 4096
static NSString *str(const uint8_t *p, size_t n) {
    return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @"";
}

// ---------------------------------------------------------------- Bluetooth
enum { BLE_IDLE, BLE_SCAN, BLE_CONNECT, BLE_PAIR, BLE_READY, BLE_FAILED = -1 };

@interface GRBle : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate>
@end

static NSString *const kModel = @"2A24", *const kFirmware = @"2A26";
static NSString *const kPower = @"B58CE84C-0666-4DE9-BEC8-2D27B27B3211";
static NSString *const kBattery = @"875FC41D-4980-434C-A653-FD4A4D4410C4";
static NSString *const kNetwork = @"9111CDD0-9F01-45C4-A2D4-E09E8FB0424D";
static NSString *const kSsid = @"90638E5A-E77D-409D-B550-78F7E1CA5AB4";
static NSString *const kPass = @"0F38279C-FE9E-461B-8596-81287E8C9A81";

@implementation GRBle {
@public
    dispatch_queue_t q;
    CBCentralManager *central;
    CBPeripheral *cam;
    NSMutableDictionary<NSString *, CBCharacteristic *> *chars;
    NSMutableDictionary<NSString *, NSString *> *text; // guarded by @synchronized(text)
    NSString *pass;
    _Atomic int state, ap, battery;
    BOOL want, wantAP;
    int pendingServices, gen, stalled;
}
- (instancetype)init {
    self = [super init];
    q = dispatch_queue_create("gr.ble", DISPATCH_QUEUE_SERIAL);
    chars = [NSMutableDictionary new];
    text = [NSMutableDictionary new];
    battery = -1;
    return self;
}
- (void)set:(NSString *)k to:(NSString *)v { @synchronized(text) { text[k] = v; } }
- (NSString *)get:(NSString *)k { @synchronized(text) { return text[k] ?: @""; } }
- (void)fail:(NSString *)why {
    [self set:@"error" to:why];
    want = NO; gen++;
    state = BLE_FAILED;
    [central stopScan];
    if (cam) [central cancelPeripheralConnection:cam];
}
- (void)start {
    dispatch_async(q, ^{
        self->want = YES; self->wantAP = NO; self->ap = 0;
        self->state = BLE_SCAN;
        int g = ++self->gen; self->stalled = 0;
        [self set:@"error" to:@""];
        if (!self->central) self->central = [[CBCentralManager alloc] initWithDelegate:self queue:self->q];
        else [self scan];
        [self watch:g until:90];
    });
}
// Gives up after `secs`, not counting time spent waiting on the macOS permission prompt.
- (void)watch:(int)g until:(int)secs {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), q, ^{
        if (self->gen != g || self->state == BLE_READY || self->state == BLE_FAILED) return;
        BOOL asking = CBCentralManager.authorization == CBManagerAuthorizationNotDetermined;
        // macOS retries a refused link silently and forever, so notice it here.
        self->stalled = self->state == BLE_CONNECT ? self->stalled + 1 : 0;
        if (self->stalled >= 15) {
            [self fail:@"The camera won't reconnect to a Mac it already knows. Delete this Mac in the camera's Paired Devices, forget the camera in System Settings > Bluetooth, restart the camera, then pair again."];
            return;
        }
        if (secs > 0) { [self watch:g until:asking ? secs : secs - 1]; return; }
        [self fail:self->state == BLE_SCAN ? @"Camera not found. Turn it on, and check Bluetooth is enabled in its menu."
                                          : @"Pairing timed out. Start pairing on the camera and try again."];
    });
}
- (void)scan {
    if (!want) return;
    switch (central.state) {
        case CBManagerStatePoweredOn: break;
        case CBManagerStateUnauthorized: [self fail:@"Bluetooth access is off. Allow GR Transfer in System Settings > Privacy & Security > Bluetooth."]; return;
        case CBManagerStatePoweredOff: [self fail:@"Bluetooth is off on this Mac."]; return;
        case CBManagerStateUnsupported: [self fail:@"This Mac has no Bluetooth LE."]; return;
        default: return;
    }
    state = BLE_SCAN;
    [central scanForPeripheralsWithServices:nil options:nil];
}
- (void)centralManagerDidUpdateState:(CBCentralManager *)c {
    NSLog(@"gr: bluetooth state=%ld auth=%ld", (long)c.state, (long)CBCentralManager.authorization);
    [self scan];
}
- (void)centralManager:(CBCentralManager *)c didDiscoverPeripheral:(CBPeripheral *)p
     advertisementData:(NSDictionary *)ad RSSI:(NSNumber *)rssi {
    NSString *name = [(ad[CBAdvertisementDataLocalNameKey] ?: p.name ?: @"") uppercaseString];
    if (!want || !([name hasPrefix:@"GR_"] || [name hasPrefix:@"RICOH GR"])) return;
    NSLog(@"gr: found %@", name);
    [c stopScan];
    cam = p; cam.delegate = self;
    state = BLE_CONNECT;
    [c connectPeripheral:p options:nil];
}
- (void)centralManager:(CBCentralManager *)c didConnectPeripheral:(CBPeripheral *)p {
    NSLog(@"gr: link up");
    [chars removeAllObjects];
    [p discoverServices:nil];
}
- (void)retryScan {
    if (!want) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), q, ^{ [self scan]; });
}
- (void)centralManager:(CBCentralManager *)c didFailToConnectPeripheral:(CBPeripheral *)p error:(NSError *)e {
    NSLog(@"gr: connect failed: %@", e);
    [self retryScan];
}
- (void)centralManager:(CBCentralManager *)c didDisconnectPeripheral:(CBPeripheral *)p error:(NSError *)e {
    NSLog(@"gr: link down: %@", e);
    [chars removeAllObjects];
    // Pairing drops the link a few times before it sticks, so keep going until the deadline.
    if (want && state != BLE_READY) [self retryScan];
    else if (want) state = BLE_IDLE;
}
- (void)peripheral:(CBPeripheral *)p didDiscoverServices:(NSError *)e {
    NSLog(@"gr: %lu services %@", (unsigned long)p.services.count, e ?: @"");
    pendingServices = (int)p.services.count;
    for (CBService *s in p.services) [p discoverCharacteristics:nil forService:s];
}
- (void)peripheral:(CBPeripheral *)p didDiscoverCharacteristicsForService:(CBService *)s error:(NSError *)e {
    for (CBCharacteristic *c in s.characteristics) chars[c.UUID.UUIDString] = c;
    if (--pendingServices > 0) return;
    if (!chars[kNetwork] || !chars[kPower]) { [self fail:@"This camera doesn't support wireless transfer."]; return; }
    state = BLE_PAIR;
    NSLog(@"gr: connected");
    if (chars[kModel]) [p readValueForCharacteristic:chars[kModel]];
    if (chars[kFirmware]) [p readValueForCharacteristic:chars[kFirmware]];
    [p readValueForCharacteristic:chars[kPower]]; // first protected read: triggers pairing
}
- (void)peripheral:(CBPeripheral *)p didUpdateValueForCharacteristic:(CBCharacteristic *)c error:(NSError *)e {
    NSString *id = c.UUID.UUIDString;
    if (e) {
        NSLog(@"gr: read %@: %@", [id substringToIndex:4], e.localizedDescription);
        if ([id isEqual:kPower] && state == BLE_PAIR) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), q, ^{
                if (self->want && self->state == BLE_PAIR && p.state == CBPeripheralStateConnected && self->chars[kPower])
                    [p readValueForCharacteristic:self->chars[kPower]];
            });
        }
        return;
    }
    const uint8_t *b = c.value.bytes; NSUInteger n = c.value.length;
    NSString *s = [[NSString alloc] initWithBytes:b length:strnlen((const char *)b, n) encoding:NSUTF8StringEncoding] ?: @"";
    if ([id isEqual:kModel]) [self set:@"model" to:s];
    else if ([id isEqual:kFirmware]) [self set:@"firmware" to:s];
    else if ([id isEqual:kBattery] && n) battery = b[0];
    else if ([id isEqual:kPower] && n && state == BLE_PAIR) {
        if (b[0] != 1) { // asleep or off: wake it, then look again
            uint8_t on = 1;
            [p writeValue:[NSData dataWithBytes:&on length:1] forCharacteristic:c type:CBCharacteristicWriteWithResponse];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), q, ^{
                if (self->want && self->chars[kPower]) [p readValueForCharacteristic:self->chars[kPower]];
            });
            return;
        }
        if (chars[kBattery]) [p readValueForCharacteristic:chars[kBattery]];
        state = BLE_READY;
    } else if ([id isEqual:kNetwork] && n) {
        if (wantAP && b[0] == 1) {
            [p readValueForCharacteristic:chars[kSsid]];
            [p readValueForCharacteristic:chars[kPass]];
        } else if (wantAP) [self pollNetwork];
        else if (b[0] == 0) ap = 0;
    } else if ([id isEqual:kSsid]) [self set:@"ssid" to:s];
    else if ([id isEqual:kPass]) { pass = s; if (wantAP) ap = 1; }
}
- (void)pollNetwork {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), q, ^{
        if (self->chars[kNetwork]) [self->cam readValueForCharacteristic:self->chars[kNetwork]];
    });
}
- (void)setAP:(BOOL)on {
    dispatch_async(q, ^{
        self->wantAP = on;
        if (!self->chars[kNetwork]) { if (!on) self->ap = 0; return; }
        uint8_t v = on;
        [self->cam writeValue:[NSData dataWithBytes:&v length:1] forCharacteristic:self->chars[kNetwork] type:CBCharacteristicWriteWithResponse];
        [self pollNetwork];
    });
}
- (void)stop {
    dispatch_async(q, ^{
        self->want = NO; self->gen++;
        [self->central stopScan];
        if (self->cam) [self->central cancelPeripheralConnection:self->cam];
        self->pass = nil;
        self->state = BLE_IDLE;
    });
}
@end

// ---------------------------------------------------------------- State
typedef struct { _Atomic int state; _Atomic int64_t got; BOOL usb; } Req; // 0 pending, 1 done, -1 failed
static GRBle *ble;
static CLLocationManager *loc;
static dispatch_queue_t wifiq;
static _Atomic int wifi_state; // 0 idle, 1 joining, 2 joined, 3 leaving, -1 failed
static NSURLSession *session;
static NSString *base = @"http://192.168.0.1";
static Req reqs[MAX_REQ];
static uint32_t next_req;

// ---------------------------------------------------------------- Downloads
BOOL gr_publish(NSURL *from, NSString *dest_path);
@interface GRNet : NSObject <NSURLSessionDownloadDelegate>
@end
static NSMutableDictionary<NSNumber *, NSArray *> *dests; // task id -> [slot, dest, wantsJSON]
@implementation GRNet
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didWriteData:(int64_t)w
 totalBytesWritten:(int64_t)got totalBytesExpectedToWrite:(int64_t)total {
    NSArray *d; @synchronized(dests) { d = dests[@(t.taskIdentifier)]; }
    if (d) reqs[[d[0] unsignedIntValue]].got = got;
}
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didFinishDownloadingToURL:(NSURL *)tmp {
    NSArray *d; @synchronized(dests) { d = dests[@(t.taskIdentifier)]; }
    if (!d) return;
    Req *r = &reqs[[d[0] unsignedIntValue]];
    NSHTTPURLResponse *resp = (NSHTTPURLResponse *)t.response;
    int64_t size = [[NSFileManager.defaultManager attributesOfItemAtPath:tmp.path error:nil][NSFileSize] longLongValue];
    // The camera can answer 200 with a JSON error, and a dropped link can cut a file short.
    BOOL json = [resp.MIMEType containsString:@"json"];
    BOOL ok = resp.statusCode == 200 && size > 0 && json == [d[2] boolValue] &&
              (resp.expectedContentLength <= 0 || resp.expectedContentLength == size);
    if (ok) {
        ok = gr_publish(tmp, d[1]);
    }
    r->got = size;
    r->state = ok ? 1 : -1;
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e {
    NSArray *d; @synchronized(dests) { d = dests[@(t.taskIdentifier)]; [dests removeObjectForKey:@(t.taskIdentifier)]; }
    if (d && e) reqs[[d[0] unsignedIntValue]].state = -1;
}
@end

// ---------------------------------------------------------------- USB
// Over USB the camera is a PTP device, which ImageCaptureCore drives. Requests use the same
// "/v1/photos/..." paths and slots as Wi-Fi, so the app logic doesn't care which one is in use.
enum { USB_NONE, USB_OPENING, USB_READY, USB_FAILED = -1 };
BOOL gr_publish(NSURL *from, NSString *dest_path) { // move into place atomically
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *dest = [NSURL fileURLWithPath:dest_path], *part = [dest URLByAppendingPathExtension:@"part"];
    [fm createDirectoryAtURL:dest.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [fm removeItemAtURL:part error:nil];
    [fm setAttributes:@{ NSFilePosixPermissions : @0644 } ofItemAtPath:from.path error:nil];
    return [fm moveItemAtURL:from toURL:part error:nil] && rename(part.fileSystemRepresentation, dest.fileSystemRepresentation) == 0;
}

@interface GRUsb : NSObject <ICDeviceBrowserDelegate, ICCameraDeviceDelegate, ICCameraDeviceDownloadDelegate>
@end
@implementation GRUsb {
@public
    ICDeviceBrowser *browser;
    ICCameraDevice *cam;
    NSMutableDictionary<NSString *, ICCameraFile *> *files; // "in/100RICOH/R0000001.JPG"
    NSMutableSet<NSString *> *internal;                     // "R0000001.JPG/size" held in internal memory
    _Atomic int state;
    uint32_t transaction;
}
- (void)start {
    browser = [ICDeviceBrowser new];
    browser.delegate = self;
    browser.browsedDeviceTypeMask = (ICDeviceTypeMask)((NSUInteger)ICDeviceTypeMaskCamera | (NSUInteger)ICDeviceLocationTypeMaskLocal);
    [browser start];
}
- (void)deviceBrowser:(ICDeviceBrowser *)b didAddDevice:(ICDevice *)d moreComing:(BOOL)more {
    if (cam || d.usbVendorID != 0x25fb || ![d isKindOfClass:ICCameraDevice.class]) return; // Ricoh Imaging
    NSLog(@"gr: usb camera %@", d.name);
    cam = (ICCameraDevice *)d;
    cam.delegate = self;
    [ble set:@"model" to:d.name ?: @"RICOH GR"];
    state = USB_OPENING;
    [cam requestOpenSession];
}
- (void)gone {
    cam = nil; files = nil; internal = nil;
    state = USB_NONE;
    for (int i = 0; i < MAX_REQ; i++) if (reqs[i].usb && reqs[i].state == 0) reqs[i].state = -1;
}
- (void)deviceBrowser:(ICDeviceBrowser *)b didRemoveDevice:(ICDevice *)d moreGoing:(BOOL)more { if (d == cam) [self gone]; }
- (void)didRemoveDevice:(ICDevice *)d { if (d == cam) [self gone]; }
- (void)device:(ICDevice *)d didOpenSessionWithError:(NSError *)e {
    if (!e) return;
    NSLog(@"gr: usb session: %@", e);
    [ble set:@"error" to:[NSString stringWithFormat:@"Couldn't open the camera over USB. Close other photo apps and plug it in again. (%@)", e.localizedDescription]];
    state = USB_FAILED;
}
- (void)device:(ICDevice *)d didCloseSessionWithError:(NSError *)e {}

- (void)ptp:(uint16_t)code params:(NSArray<NSNumber *> *)params then:(void (^)(NSData *))then {
    NSMutableData *c = [NSMutableData new];
    uint32_t len = 12 + 4 * (uint32_t)params.count, tid = ++transaction;
    uint16_t kind = 1;
    [c appendBytes:&len length:4]; [c appendBytes:&kind length:2]; [c appendBytes:&code length:2]; [c appendBytes:&tid length:4];
    for (NSNumber *n in params) { uint32_t v = n.unsignedIntValue; [c appendBytes:&v length:4]; }
    [cam requestSendPTPCommand:c outData:nil completion:^(NSData *data, NSData *resp, NSError *e) {
        dispatch_async(dispatch_get_main_queue(), ^{ then(data ?: NSData.data); });
    }];
}
static uint32_t u32(NSData *d, NSUInteger at) { uint32_t v = 0; if (at + 4 <= d.length) [d getBytes:&v range:NSMakeRange(at, 4)]; return v; }
static uint16_t u16(NSData *d, NSUInteger at) { uint16_t v = 0; if (at + 2 <= d.length) [d getBytes:&v range:NSMakeRange(at, 2)]; return v; }

// ImageCaptureCore hides which storage a file is on, so ask the camera what its fixed (internal) storage holds.
- (void)deviceDidBecomeReadyWithCompleteContentCatalog:(ICCameraDevice *)d {
    internal = [NSMutableSet new];
    [self ptp:0x1004 params:@[] then:^(NSData *ids) { // GetStorageIDs
        dispatch_group_t g = dispatch_group_create();
        for (uint32_t i = 0; i < u32(ids, 0) && i < 8; i++) {
            NSNumber *sid = @(u32(ids, 4 + 4 * i));
            dispatch_group_enter(g);
            [self ptp:0x1005 params:@[ sid ] then:^(NSData *info) { // GetStorageInfo
                uint16_t type = u16(info, 0);
                if (type != 1 && type != 3) { dispatch_group_leave(g); return; } // removable: the card
                [self ptp:0x1007 params:@[ sid, @0, @0 ] then:^(NSData *handles) { // GetObjectHandles
                    for (uint32_t k = 0; k < u32(handles, 0) && 8 + 4 * k <= handles.length; k++) {
                        dispatch_group_enter(g);
                        [self ptp:0x1008 params:@[ @(u32(handles, 4 + 4 * k)) ] then:^(NSData *o) { // GetObjectInfo
                            const uint8_t *b = o.bytes;
                            if (o.length > 53 && 53 + 2 * (NSUInteger)b[52] <= o.length && b[52] > 1) {
                                NSString *name = [[NSString alloc] initWithBytes:b + 53 length:2 * (b[52] - 1) encoding:NSUTF16LittleEndianStringEncoding];
                                [self->internal addObject:[NSString stringWithFormat:@"%@/%u", name, u32(o, 8)]];
                            }
                            dispatch_group_leave(g);
                        }];
                    }
                    dispatch_group_leave(g);
                }];
            }];
        }
        dispatch_group_notify(g, dispatch_get_main_queue(), ^{ if (self->cam == d) [self index]; });
    }];
}
- (void)index {
    files = [NSMutableDictionary new];
    for (ICCameraItem *it in cam.mediaFiles) {
        if (![it isKindOfClass:ICCameraFile.class] || !it.name) continue;
        ICCameraFile *f = (ICCameraFile *)it;
        BOOL in = [internal containsObject:[NSString stringWithFormat:@"%@/%u", f.name, (uint32_t)f.fileSize]];
        files[[NSString stringWithFormat:@"%@/%@/%@", in ? @"in" : @"sd1", f.parentFolder.name ?: @"DCIM", f.name]] = f;
    }
    NSLog(@"gr: usb ready, %lu files, %lu internal", (unsigned long)files.count, (unsigned long)internal.count);
    state = USB_READY;
}

// Main thread only, like everything above.
- (void)get:(NSString *)path to:(NSString *)dest slot:(uint32_t)slot {
    Req *r = &reqs[slot];
    NSURLComponents *u = [NSURLComponents componentsWithString:path];
    NSString *storage = @"sd1"; BOOL thumb = NO;
    for (NSURLQueryItem *q in u.queryItems) {
        if ([q.name isEqual:@"storage"]) storage = q.value;
        if ([q.name isEqual:@"size"]) thumb = YES;
    }
    if (state != USB_READY) { r->state = -1; return; }
    NSURL *tmp = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"gr-usb-%d-%u", getpid(), slot]]];
    if ([u.path isEqual:@"/v1/photos"]) {
        NSMutableDictionary<NSString *, NSMutableArray *> *dirs = [NSMutableDictionary new];
        for (NSString *k in [files.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSArray *p = [k componentsSeparatedByString:@"/"];
            if (![p[0] isEqual:storage]) continue;
            if (!dirs[p[1]]) dirs[p[1]] = [NSMutableArray new];
            [dirs[p[1]] addObject:p[2]];
        }
        NSMutableArray *list = [NSMutableArray new];
        for (NSString *d in [dirs.allKeys sortedArrayUsingSelector:@selector(compare:)]) [list addObject:@{ @"name" : d, @"files" : dirs[d] }];
        [[NSJSONSerialization dataWithJSONObject:@{ @"dirs" : list } options:0 error:nil] writeToURL:tmp atomically:NO];
        r->state = gr_publish(tmp, dest) ? 1 : -1;
        return;
    }
    ICCameraFile *f = files[[NSString stringWithFormat:@"%@/%@", storage, [u.path substringFromIndex:11]]]; // after "/v1/photos/"
    if (!f) { r->state = -1; return; }
    if (thumb) {
        [f requestThumbnailDataWithOptions:nil completion:^(NSData *data, NSError *e) { // already upright
            r->state = data.length && [data writeToURL:tmp atomically:NO] && gr_publish(tmp, dest) ? 1 : -1;
        }];
        return;
    }
    [NSFileManager.defaultManager createDirectoryAtURL:tmp withIntermediateDirectories:YES attributes:nil error:nil];
    [cam requestDownloadFile:f options:@{ ICDownloadsDirectoryURL : tmp, ICOverwrite : @YES }
            downloadDelegate:self didDownloadSelector:@selector(didDownloadFile:error:options:contextInfo:)
                 contextInfo:(void *)CFBridgingRetain(@[ @(slot), dest, tmp ])];
}
- (void)didDownloadFile:(ICCameraFile *)f error:(NSError *)e options:(NSDictionary *)o contextInfo:(void *)ctx {
    NSArray *c = CFBridgingRelease(ctx);
    Req *r = &reqs[[c[0] unsignedIntValue]];
    NSURL *got = [c[2] URLByAppendingPathComponent:o[ICSavedFilename] ?: f.name];
    int64_t size = [[NSFileManager.defaultManager attributesOfItemAtPath:got.path error:nil][NSFileSize] longLongValue];
    if (e) NSLog(@"gr: usb copy: %@", e);
    BOOL ok = !e && size > 0 && size == f.fileSize && gr_publish(got, c[1]);
    [NSFileManager.defaultManager removeItemAtURL:c[2] error:nil];
    r->got = size;
    r->state = ok ? 1 : -1;
}
- (void)cameraDevice:(ICCameraDevice *)c didAddItems:(NSArray *)i {}
- (void)cameraDevice:(ICCameraDevice *)c didRemoveItems:(NSArray *)i {}
- (void)cameraDevice:(ICCameraDevice *)c didRenameItems:(NSArray *)i {}
- (void)cameraDevice:(ICCameraDevice *)c didReceiveThumbnail:(CGImageRef)t forItem:(ICCameraItem *)i error:(NSError *)e {}
- (void)cameraDevice:(ICCameraDevice *)c didReceiveMetadata:(NSDictionary *)m forItem:(ICCameraItem *)i error:(NSError *)e {}
- (void)cameraDevice:(ICCameraDevice *)c didReceivePTPEvent:(NSData *)d {}
- (void)cameraDeviceDidChangeCapability:(ICCameraDevice *)c {}
- (void)cameraDeviceDidRemoveAccessRestriction:(ICDevice *)d {}
- (void)cameraDeviceDidEnableAccessRestriction:(ICDevice *)d {}
@end
static GRUsb *usb;
static BOOL use_usb;

// ---------------------------------------------------------------- C API
int32_t gr_usb_state(void) { return usb->state; }
void gr_use_usb(int32_t on) { use_usb = on != 0; }
void gr_init(void) {
    ble = [GRBle new];
    wifiq = dispatch_queue_create("gr.wifi", DISPATCH_QUEUE_SERIAL);
    dests = [NSMutableDictionary new];
    NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    c.connectionProxyDictionary = @{};
    c.timeoutIntervalForRequest = 20;
    c.HTTPMaximumConnectionsPerHost = 3;
    session = [NSURLSession sessionWithConfiguration:c delegate:[GRNet new] delegateQueue:nil];
    const char *fake = getenv("GR_FAKE");
    usb = [GRUsb new];
    if (!fake) [usb start];
    if (fake) base = [NSString stringWithFormat:@"http://%s", fake];
}
int32_t gr_is_fake(void) { return getenv("GR_FAKE") != NULL; }
int32_t gr_is_autotest(void) { return getenv("GR_AUTOTEST") != NULL; }
int32_t gr_is_small(void) { return getenv("GR_SMALL") != NULL; }
int32_t gr_is_labtest(void) { return getenv("GR_LABTEST") != NULL; }
void gr_log(const uint8_t *p, size_t n) { NSLog(@"gr: %@", str(p, n)); }

void gr_ble_start(void) {
    if (!loc) loc = [CLLocationManager new];
    if (loc.authorizationStatus == kCLAuthorizationStatusNotDetermined) [loc requestWhenInUseAuthorization];
    [ble start];
}
int32_t gr_ble_state(void) { return ble->state; }
int32_t gr_ble_battery(void) { return ble->battery; }
void gr_ble_set_ap(int32_t on) { [ble setAP:on != 0]; }
int32_t gr_ble_ap(void) { return ble->ap; }
void gr_ble_stop(void) { [ble stop]; }

uint64_t gr_text(int32_t which, uint8_t *out, size_t cap) {
    NSString *s = [ble get:@[ @"model", @"firmware", @"ssid", @"error" ][which & 3]];
    const char *u = s.UTF8String; size_t n = strlen(u);
    if (n > cap) n = cap;
    memcpy(out, u, n);
    return n;
}

static uint32_t wifi_ip(void) { // IPv4 of the Wi-Fi interface, host order, 0 if none
    const char *name = CWWiFiClient.sharedWiFiClient.interface.interfaceName.UTF8String;
    struct ifaddrs *all, *i; uint32_t ip = 0;
    if (!name || getifaddrs(&all)) return 0;
    for (i = all; i; i = i->ifa_next)
        if (i->ifa_addr && i->ifa_addr->sa_family == AF_INET && !strcmp(i->ifa_name, name))
            ip = ntohl(((struct sockaddr_in *)i->ifa_addr)->sin_addr.s_addr);
    freeifaddrs(all);
    return ip;
}
static BOOL on_camera_net(uint32_t ip) { return (ip >> 8) == 0xC0A800; }

static BOOL wait_camera_ip(void) {
    for (int k = 0; k < 40 && !on_camera_net(wifi_ip()); k++) usleep(250000);
    return on_camera_net(wifi_ip());
}
static BOOL networksetup(NSArray<NSString *> *args) { // exits 0 even on failure, but then prints why
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/networksetup"];
    t.arguments = args;
    NSPipe *out = [NSPipe pipe];
    t.standardOutput = out; t.standardError = out;
    if (![t launchAndReturnError:nil]) return NO;
    NSData *d = [out.fileHandleForReading readDataToEndOfFile];
    [t waitUntilExit];
    NSLog(@"gr: networksetup %@: %d %@", args[0], t.terminationStatus, [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]);
    return t.terminationStatus == 0 && d.length == 0;
}
static NSString *remembered; // set when networksetup saved the camera's network, so leave() can forget it

static void join(NSString *ssid, NSString *pass, int tries) {
    CWInterface *w = CWWiFiClient.sharedWiFiClient.interface;
    NSError *e = nil;
    if (!w.powerOn) { [ble set:@"error" to:@"Wi-Fi is off on this Mac."]; wifi_state = -1; return; }
    if (on_camera_net(wifi_ip())) { wifi_state = 2; return; }
    // A scan takes seconds, and asking again too soon answers "Resource busy".
    for (int i = 0; i < tries && wifi_state == 1; i++) {
        if (i) sleep(3);
        e = nil;
        CWNetwork *n = [w scanForNetworksWithName:ssid error:&e].anyObject;
        NSLog(@"gr: wifi try %d found=%d %@", i, n != nil, e.localizedDescription ?: @"");
        if (n) {
            if ([w associateToNetwork:n password:pass error:&e] && wait_camera_ip()) { wifi_state = 2; return; }
            NSLog(@"gr: wifi join: %@", e);
        }
        if (i >= 1) { // CoreWLAN can't see it (often no Location permission): let macOS's own tool join
            remembered = ssid;
            if (networksetup(@[ @"-setairportnetwork", w.interfaceName, ssid, pass ]) && wait_camera_ip()) { wifi_state = 2; return; }
        }
    }
    if (wifi_state != 1) return;
    [ble set:@"error" to:[NSString stringWithFormat:@"Couldn't join %@. %@", ssid, e.localizedDescription ?: @"Its Wi-Fi didn't appear."]];
    wifi_state = -1;
}
void gr_wifi_join(void) {
    wifi_state = 1;
    __block NSString *ssid, *pass;
    dispatch_sync(ble->q, ^{ ssid = [ble get:@"ssid"]; pass = ble->pass; });
    dispatch_async(wifiq, ^{ join(ssid, pass, 6); });
}
int32_t gr_wifi_state(void) { return wifi_state; }

// If Bluetooth just turned the camera's Wi-Fi off, macOS normally rejoins the usual network itself.
static void leave(void) {
    int patience = ble->state == BLE_READY ? 10 : 0; // without Bluetooth the camera's Wi-Fi stays on
    if (remembered) {
        networksetup(@[ @"-removepreferredwirelessnetwork", CWWiFiClient.sharedWiFiClient.interface.interfaceName, remembered ]);
        remembered = nil;
    }
    for (int i = 0; i < 24; i++) {
        uint32_t ip = wifi_ip();
        if (ip && !on_camera_net(ip)) { wifi_state = 0; return; }
        if (i == patience) { // it didn't: cycle Wi-Fi so it auto-joins
            CWInterface *w = CWWiFiClient.sharedWiFiClient.interface;
            [w disassociate];
            [w setPower:NO error:nil]; sleep(1); [w setPower:YES error:nil];
        }
        usleep(500000);
    }
    wifi_state = 0;
}
void gr_wifi_leave(void) { wifi_state = 3; dispatch_async(wifiq, ^{ leave(); }); }

// On quit: never leave the Mac stranded on the camera's network.
void gr_shutdown(void) {
    if (usb->cam) [usb->cam requestCloseSession];
    if (wifi_state == 0 && ble->ap == 0) { [ble stop]; return; }
    [ble setAP:NO];
    for (int i = 0; i < 20 && ble->ap; i++) usleep(200000);
    wifi_state = 3;
    dispatch_sync(wifiq, ^{ leave(); });
    [ble stop];
    dispatch_sync(ble->q, ^{});
}

uint32_t gr_http_get(const uint8_t *p, size_t pn, const uint8_t *d, size_t dn, int32_t wants_json) {
    uint32_t slot = next_req++ % MAX_REQ;
    reqs[slot].state = 0; reqs[slot].got = 0; reqs[slot].usb = use_usb;
    if (use_usb) { [usb get:str(p, pn) to:str(d, dn) slot:slot]; return slot; }
    NSURL *url = [NSURL URLWithString:[base stringByAppendingString:str(p, pn)]];
    if (!url) { reqs[slot].state = -1; return slot; }
    NSURLSessionDownloadTask *t = [session downloadTaskWithURL:url];
    @synchronized(dests) { dests[@(t.taskIdentifier)] = @[ @(slot), str(d, dn), @(wants_json != 0) ]; }
    [t resume];
    return slot;
}
int32_t gr_http_state(uint32_t h) { return reqs[h % MAX_REQ].state; }
uint64_t gr_http_got(uint32_t h) { return (uint64_t)reqs[h % MAX_REQ].got; }

// Decodes an image upright and centre-crops it to w x h straight RGBA.
int32_t gr_thumb(const uint8_t *p, size_t pn, uint8_t *out, size_t cap, uint32_t w, uint32_t h) {
    @autoreleasepool {
        if (cap < (size_t)w * h * 4) return 0;
        NSURL *u = [NSURL fileURLWithPath:str(p, pn)];
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)u, NULL);
        if (!src) return 0;
        NSDictionary *o = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
                             (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
                             (id)kCGImageSourceThumbnailMaxPixelSize : @(MAX(w, h) * 2) };
        CGImageRef img = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)o);
        CFRelease(src);
        if (!img) return 0;
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        memset(out, 0, (size_t)w * h * 4);
        CGContextRef c = CGBitmapContextCreate(out, w, h, 8, w * 4, cs, (uint32_t)kCGImageAlphaPremultipliedLast);
        double iw = CGImageGetWidth(img), ih = CGImageGetHeight(img), k = MAX(w / iw, h / ih);
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        CGContextDrawImage(c, CGRectMake((w - iw * k) / 2, (h - ih * k) / 2, iw * k, ih * k), img);
        CGContextRelease(c); CGColorSpaceRelease(cs); CGImageRelease(img);
        return 1;
    }
}
void gr_reveal(const uint8_t *p, size_t n) {
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:str(p, n) isDirectory:YES]];
}
