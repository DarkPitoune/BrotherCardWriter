#import "BrotherUSBDriver.h"
#import <IOUSBHost/IOUSBHost.h>
#import <IOKit/IOKitLib.h>

static uint16_t const kVendorID      = 0x04F9;
static uint16_t const kProductIDs[4] = {0x2100, 0x2101, 0x2102, 0x2103};
static uint8_t  const kEPIn          = 0x82;   // bulk IN
static uint8_t  const kEPOut         = 0x01;   // bulk OUT
static NSUInteger const kChunkSize   = 12954;

// Commit byte locations in the card binary
static NSUInteger const kCommit1Off  = 0x018e; // 3-byte secondary commit
static NSUInteger const kCommit1Len  = 3;
static NSUInteger const kCommit2Off  = 0x0100; // 1-byte primary commit ('b')
static NSUInteger const kCommit2Len  = 1;

@interface BrotherUSBDriver ()
@property (nonatomic, strong) IOUSBHostDevice    *device;
@property (nonatomic, strong) IOUSBHostInterface *usbInterface;
@property (nonatomic, strong) IOUSBHostPipe      *pipeIn;
@property (nonatomic, strong) IOUSBHostPipe      *pipeOut;

- (BOOL)tryOpenPID:(uint16_t)pid error:(NSError **)error;
- (NSData *)vendorIn:(uint8_t)req length:(int)len wValue:(uint16_t)wV wIndex:(uint16_t)wI timeout:(NSTimeInterval)t error:(NSError **)err;
- (BOOL)vendorOut:(uint8_t)req data:(NSData *)data error:(NSError **)err;
- (void)clearPipeIn;
- (void)clearPipeOut;
- (NSData *)bulkRead:(int)len timeout:(NSTimeInterval)t error:(NSError **)err;
- (BOOL)bulkWriteData:(NSData *)data error:(NSError **)err;
- (void)challengeFromHash:(const uint8_t *)h wV:(uint16_t *)wV wI:(uint16_t *)wI;
- (BOOL)initProtocolWithError:(NSError **)err;
- (NSData *)readRegionData:(int)off len:(int)len error:(NSError **)err;
- (BOOL)readRegionOff:(int)off len:(int)len error:(NSError **)err;
- (BOOL)writeChunk:(NSData *)chunk atOffset:(NSUInteger)offset error:(NSError **)err;
@end

@implementation BrotherUSBDriver

// MARK: - Device detection (no open required)

+ (BOOL)isDevicePresent {
    for (int i = 0; i < 4; i++) {
        CFMutableDictionaryRef matching = [IOUSBHostDevice
            createMatchingDictionaryWithVendorID:@(kVendorID)
                                       productID:@(kProductIDs[i])
                                       bcdDevice:nil deviceClass:nil
                                  deviceSubclass:nil deviceProtocol:nil
                                           speed:nil productIDArray:nil];
        io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, matching);
        if (service != IO_OBJECT_NULL) {
            IOObjectRelease(service);
            return YES;
        }
    }
    return NO;
}

// MARK: - Open / Close

- (BOOL)openWithError:(NSError **)error {
    for (int i = 0; i < 4; i++) {
        NSError *e = nil;
        if ([self tryOpenPID:kProductIDs[i] error:&e]) return YES;
    }
    if (error) {
        *error = [NSError errorWithDomain:@"BrotherUSB" code:1
                                userInfo:@{NSLocalizedDescriptionKey:
                                    @"Dispositif USB non trouvé (VID 04f9:21xx).\n"
                                     "Vérifiez la connexion et que la carte est insérée."}];
    }
    return NO;
}

- (BOOL)tryOpenPID:(uint16_t)pid error:(NSError **)error {
    // 1. Find device service
    CFMutableDictionaryRef devMatching = [IOUSBHostDevice
        createMatchingDictionaryWithVendorID:@(kVendorID)
                                   productID:@(pid)
                                   bcdDevice:nil deviceClass:nil
                              deviceSubclass:nil deviceProtocol:nil
                                       speed:nil productIDArray:nil];

    io_service_t devService = IOServiceGetMatchingService(kIOMainPortDefault, devMatching);
    if (devService == IO_OBJECT_NULL) return NO;

    // 2. Open device
    NSError *e = nil;
    self.device = [[IOUSBHostDevice alloc]
        initWithIOService:devService
                  options:IOUSBHostObjectInitOptionsNone
                    queue:nil
                    error:&e
          interestHandler:nil];
    IOObjectRelease(devService);

    if (!self.device) {
        if (error) *error = e;
        return NO;
    }

    // 3. Set configuration 1 (registers interfaces for matching)
    [self.device configureWithValue:1 matchInterfaces:YES error:nil];

    // 4. Find interface 0 (retry up to 500ms for registration)
    CFMutableDictionaryRef ifaceMatching = [IOUSBHostInterface
        createMatchingDictionaryWithVendorID:@(kVendorID)
                                   productID:@(pid)
                                   bcdDevice:nil
                             interfaceNumber:@(0)
                          configurationValue:@(1)
                              interfaceClass:nil
                           interfaceSubclass:nil
                           interfaceProtocol:nil
                                       speed:nil
                                productIDArray:nil];

    io_service_t ifaceService = IO_OBJECT_NULL;
    for (int retry = 0; retry < 5; retry++) {
        CFRetain(ifaceMatching);
        ifaceService = IOServiceGetMatchingService(kIOMainPortDefault, ifaceMatching);
        if (ifaceService != IO_OBJECT_NULL) break;
        usleep(100000);
    }
    CFRelease(ifaceMatching);

    if (ifaceService == IO_OBJECT_NULL) {
        [self.device destroy]; self.device = nil;
        if (error) *error = [NSError errorWithDomain:@"BrotherUSB" code:2
                                           userInfo:@{NSLocalizedDescriptionKey:@"Interface USB introuvable"}];
        return NO;
    }

    // 5. Open interface
    self.usbInterface = [[IOUSBHostInterface alloc]
        initWithIOService:ifaceService
                  options:IOUSBHostObjectInitOptionsNone
                    queue:nil
                    error:&e
          interestHandler:nil];
    IOObjectRelease(ifaceService);

    if (!self.usbInterface) {
        [self.device destroy]; self.device = nil;
        if (error) *error = e;
        return NO;
    }

    // 6. Get bulk pipes
    self.pipeIn  = [self.usbInterface copyPipeWithAddress:kEPIn  error:nil];
    self.pipeOut = [self.usbInterface copyPipeWithAddress:kEPOut error:nil];

    if (!self.pipeIn || !self.pipeOut) {
        [self close];
        if (error) *error = [NSError errorWithDomain:@"BrotherUSB" code:3
                                           userInfo:@{NSLocalizedDescriptionKey:@"Endpoints bulk introuvables"}];
        return NO;
    }
    return YES;
}

- (void)close {
    self.pipeIn  = nil;
    self.pipeOut = nil;
    if (self.usbInterface) { [self.usbInterface destroy]; self.usbInterface = nil; }
    if (self.device)       { [self.device       destroy]; self.device       = nil; }
}

// MARK: - Write Card (5-phase protocol)

- (BOOL)writeCard:(NSData *)cardData
         logBlock:(nullable void(^)(NSString *))log
       phaseBlock:(nullable void(^)(NSString *, double))phase
            error:(NSError **)outError {

#define LOG(fmt, ...) if (log) log([NSString stringWithFormat:(fmt), ##__VA_ARGS__])
#define PHASE(name, p) if (phase) phase((name), (p))

    // ── PHASE 1: OPEN ─────────────────────────────────────────────────────────
    LOG(@"[1] Ouverture...");
    PHASE(@"Ouverture du dispositif", 0.02);
    if (![self initProtocolWithError:outError]) return NO;
    LOG(@"  INIT OK");

    // ── PHASE 2: LECTURE CARTE EXISTANTE (×2) ─────────────────────────────────
    LOG(@"[2] Lecture de la carte existante...");
    PHASE(@"Lecture de la carte", 0.05);

    int regions[4][2] = {{0x0000, 768}, {0x0800, 255}, {0x0a00, 16}, {0x1000, 16}};
    for (int pass = 0; pass < 2; pass++) {
        for (int r = 0; r < 4; r++) {
            if (![self readRegionOff:regions[r][0] len:regions[r][1] error:outError]) return NO;
        }
        LOG(@"  Lecture %d/2 OK", pass + 1);
    }

    // ── PHASE 3: EFFACEMENT (~3.5s) ───────────────────────────────────────────
    LOG(@"[3] Effacement de la carte (~3.5 s)...");
    PHASE(@"Effacement de la carte…", 0.15);

    NSData *eraseResult = [self vendorIn:0x02 length:1 wValue:0 wIndex:0 timeout:15.0 error:outError];
    if (!eraseResult) return NO;
    LOG(@"  Effacement terminé OK");

    // ── PHASE 4: ÉCRITURE ─────────────────────────────────────────────────────
    NSMutableData *buf = [cardData mutableCopy];
    NSRange r1 = NSMakeRange(kCommit1Off, kCommit1Len);
    NSRange r2 = NSMakeRange(kCommit2Off, kCommit2Len);
    NSData *commit1 = [buf subdataWithRange:r1];
    NSData *commit2 = [buf subdataWithRange:r2];
    uint8_t ff = 0xFF;
    for (NSUInteger i = 0; i < kCommit1Len; i++) [buf replaceBytesInRange:NSMakeRange(kCommit1Off+i,1) withBytes:&ff];
    for (NSUInteger i = 0; i < kCommit2Len; i++) [buf replaceBytesInRange:NSMakeRange(kCommit2Off+i,1) withBytes:&ff];

    // The 103,642-byte template has 4 trailing metadata bytes that are never written to flash.
    // For larger buffers (PEC extends beyond template), all bytes are PEC data and must be written.
    static NSUInteger const kTemplateSize = 103642;
    NSUInteger total = (buf.length <= kTemplateSize) ? buf.length - 4 : buf.length;
    NSUInteger totalChunks = (total + kChunkSize - 1) / kChunkSize;
    NSUInteger offset = 0, chunkNum = 0;
    LOG(@"[4] Écriture de %lu octets (%lu blocs)...", (unsigned long)total, (unsigned long)totalChunks);
    PHASE(@"Écriture…", 0.20);

    while (offset < total) {
        NSUInteger len = MIN(kChunkSize, total - offset);
        NSData *chunk = [buf subdataWithRange:NSMakeRange(offset, len)];
        if (![self writeChunk:chunk atOffset:offset error:outError]) return NO;
        offset += len;
        chunkNum++;
        double p = 0.20 + 0.70 * ((double)offset / total);
        LOG(@"  Bloc %2lu: 0x%05lx  %.0f%%", (unsigned long)chunkNum, (unsigned long)(offset-len), (double)offset/total*100);
        PHASE(@"Écriture…", p);
    }
    LOG(@"  Écriture terminée");

    // ── PHASE 5: VALIDATION ───────────────────────────────────────────────────
    LOG(@"[5] Validation...");
    PHASE(@"Validation…", 0.92);

    if (![self writeChunk:commit1 atOffset:kCommit1Off error:outError]) return NO;
    LOG(@"  Commit secondaire 0x018e : OK");
    if (![self writeChunk:commit2 atOffset:kCommit2Off error:outError]) return NO;
    LOG(@"  Commit primaire 0x0100  : OK");

    LOG(@"\n✓ Terminé. Insérez la carte dans la PE-190D.");
    PHASE(@"Terminé ✓", 1.0);

#undef LOG
#undef PHASE
    return YES;
}

// MARK: - Protocol helpers

- (BOOL)initProtocolWithError:(NSError **)err {
    NSData *status = [self vendorIn:0x01 length:1 wValue:0 wIndex:0 timeout:5.0 error:err];
    if (!status) return NO;
    if (((const uint8_t *)status.bytes)[0] != 0x01) {
        if (err) *err = [NSError errorWithDomain:@"BrotherUSB" code:10
            userInfo:@{NSLocalizedDescriptionKey: @"Statut inattendu (attendu 01)"}];
        return NO;
    }
    NSData *ver = [self vendorIn:0x03 length:2 wValue:0 wIndex:0 timeout:5.0 error:err];
    if (!ver) return NO;
    if (((const uint8_t *)ver.bytes)[0] == 0xFF) {
        if (err) *err = [NSError errorWithDomain:@"BrotherUSB" code:11
            userInfo:@{NSLocalizedDescriptionKey:
                @"Aucune carte insérée dans le lecteur.\nInsérez une carte puis relancez."}];
        return NO;
    }
    [self clearPipeIn];
    NSData *initPayload = [NSData dataWithBytes:"\x00\x00\x00\x00\x80\x00\x00\x00" length:8];
    if (![self vendorOut:0x0A data:initPayload error:err]) return NO;
    while (YES) {
        NSMutableData *buf = [NSMutableData dataWithLength:64];
        NSUInteger transferred = 0;
        [self.pipeIn sendIORequestWithData:buf bytesTransferred:&transferred
                         completionTimeout:0.6 error:nil];
        if (transferred == 0) break;
    }
    return YES;
}

- (NSData *)readRegionData:(int)off len:(int)len error:(NSError **)err {
    [self vendorIn:0x06 length:4 wValue:0 wIndex:0 timeout:5.0 error:nil];
    [self vendorIn:0x0E length:1 wValue:0 wIndex:0 timeout:5.0 error:nil];
    [self vendorIn:0x03 length:2 wValue:0 wIndex:0 timeout:5.0 error:nil];

    NSData *hash = [self vendorIn:0x05 length:4 wValue:0 wIndex:0 timeout:5.0 error:nil];
    uint16_t wV = 0, wI = 0;
    if (hash && hash.length >= 4) [self challengeFromHash:(const uint8_t *)hash.bytes wV:&wV wI:&wI];
    [self vendorIn:0x07 length:1 wValue:wV wIndex:wI timeout:5.0 error:nil];

    [self clearPipeIn];

    uint32_t addrLE = CFSwapInt32HostToLittle((uint32_t)off);
    uint32_t lenLE  = CFSwapInt32HostToLittle((uint32_t)len);
    uint8_t addr[8]; memcpy(addr, &addrLE, 4); memcpy(addr+4, &lenLE, 4);
    if (![self vendorOut:0x08 data:[NSData dataWithBytes:addr length:8] error:err]) return nil;

    NSMutableData *result = [NSMutableData dataWithCapacity:len];
    int remaining = len;
    int zeroStreak = 0;
    while (remaining > 0) {
        NSData *chunk = [self bulkRead:MIN(64, remaining) timeout:5.0 error:err];
        if (!chunk) return nil;
        if (chunk.length == 0) {
            // ZLP — device returned no data. Two in a row = device gave up; bail.
            if (++zeroStreak >= 2) {
                if (err) *err = [NSError errorWithDomain:@"BrotherUSB" code:20
                    userInfo:@{NSLocalizedDescriptionKey:
                        [NSString stringWithFormat:@"Lecture flash interrompue (%d/%d octets)",
                            len - remaining, len]}];
                return nil;
            }
            continue;
        }
        zeroStreak = 0;
        [result appendData:chunk];
        remaining -= (int)chunk.length;
    }
    return result;
}

- (BOOL)readRegionOff:(int)off len:(int)len error:(NSError **)err {
    return [self readRegionData:off len:len error:err] != nil;
}

// MARK: - Public card read

- (nullable NSData *)readCardPECWithError:(NSError **)error {
    if (![self initProtocolWithError:error]) return nil;
    // The device returns garbled bytes when a READ_FLASH command starts at an
    // unaligned offset like 0x19390. The full-flash chunked path (reads of 8 KB
    // starting at 0, 0x2000, 0x4000, ...) returns correct data at every offset.
    // Read the entire 128 KB and slice out the PEC region — costs ~1 s extra
    // but is the only access pattern empirically known to round-trip correctly.
    NSData *full = [self readFullFlashWithError:error];
    if (!full) return nil;
    return [full subdataWithRange:NSMakeRange(0x019390, 27760)];
}

- (nullable NSData *)readFlashAt:(uint32_t)offset length:(uint32_t)length error:(NSError **)error {
    return [self readRegionData:(int)offset len:(int)length error:error];
}

- (nullable NSData *)readFullFlashWithError:(NSError **)error {
    static uint32_t const kFlashSize = 131072;
    static uint32_t const kReadChunk = 8192;
    NSMutableData *result = [NSMutableData dataWithCapacity:kFlashSize];
    uint32_t offset = 0;
    while (offset < kFlashSize) {
        uint32_t len = MIN(kReadChunk, kFlashSize - offset);
        NSData *chunk = [self readRegionData:(int)offset len:(int)len error:error];
        if (!chunk) return nil;
        if (chunk.length != (NSUInteger)len) {
            if (error) *error = [NSError errorWithDomain:@"BrotherUSB" code:31
                userInfo:@{NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:@"Lecture incomplète à 0x%x: %lu/%u",
                        offset, (unsigned long)chunk.length, len]}];
            return nil;
        }
        [result appendData:chunk];
        offset += len;
    }
    return result;
}

- (BOOL)verifyCardAgainst:(NSData *)source error:(NSError **)outError {
    // writeCard leaves the device open but in an undefined post-commit state;
    // re-init the protocol so reads are clean.
    if (![self initProtocolWithError:outError]) return NO;
    NSData *card = [self readFullFlashWithError:outError];
    if (!card) return NO;

    static NSUInteger const kTemplateSize = 103642;
    NSUInteger writtenLen = (source.length <= kTemplateSize) ? source.length - 4 : source.length;

    const uint8_t *src = source.bytes;
    const uint8_t *got = card.bytes;

    NSUInteger compareLen = MIN(writtenLen, card.length);
    NSUInteger firstMismatch = NSUIntegerMax;
    NSUInteger mismatchCount = 0;
    for (NSUInteger i = 0; i < compareLen; i++) {
        if (src[i] != got[i]) {
            if (firstMismatch == NSUIntegerMax) firstMismatch = i;
            mismatchCount++;
        }
    }

    NSUInteger nonFFBeyond = 0;
    NSUInteger firstNonFF = NSUIntegerMax;
    for (NSUInteger i = writtenLen; i < card.length; i++) {
        if (got[i] != 0xFF) {
            if (firstNonFF == NSUIntegerMax) firstNonFF = i;
            nonFFBeyond++;
        }
    }

    if (mismatchCount == 0 && nonFFBeyond == 0) return YES;

    if (outError) {
        NSMutableString *msg = [NSMutableString stringWithString:@"Vérification échouée :"];
        if (mismatchCount > 0) {
            [msg appendFormat:@" %lu octet(s) divergent (premier à 0x%lx)",
                (unsigned long)mismatchCount, (unsigned long)firstMismatch];
        }
        if (nonFFBeyond > 0) {
            [msg appendFormat:@"%@ %lu octet(s) non-FF inattendu(s) (premier à 0x%lx)",
                mismatchCount > 0 ? @";" : @"",
                (unsigned long)nonFFBeyond, (unsigned long)firstNonFF];
        }
        *outError = [NSError errorWithDomain:@"BrotherUSB" code:40
            userInfo:@{NSLocalizedDescriptionKey: msg}];
    }
    return NO;
}

- (BOOL)writeChunk:(NSData *)data atOffset:(NSUInteger)offset error:(NSError **)err {
    [self vendorIn:0x01 length:1 wValue:0 wIndex:0 timeout:5.0 error:nil];
    [self vendorIn:0x0E length:1 wValue:0 wIndex:0 timeout:5.0 error:nil];

    NSData *hash = [self vendorIn:0x05 length:4 wValue:0 wIndex:0 timeout:5.0 error:nil];
    uint16_t wV = 0, wI = 0;
    if (hash && hash.length >= 4) {
        [self challengeFromHash:(const uint8_t*)hash.bytes wV:&wV wI:&wI];
    }
    [self vendorIn:0x07 length:1 wValue:wV wIndex:wI timeout:5.0 error:nil];

    [self clearPipeOut];

    uint32_t offLE = CFSwapInt32HostToLittle((uint32_t)offset);
    uint32_t lenLE = CFSwapInt32HostToLittle((uint32_t)data.length);
    uint8_t addr[8]; memcpy(addr, &offLE, 4); memcpy(addr+4, &lenLE, 4);
    if (![self vendorOut:0x09 data:[NSData dataWithBytes:addr length:8] error:err]) return NO;

    const uint8_t *bytes = (const uint8_t*)data.bytes;
    NSUInteger len = data.length;
    for (NSUInteger i = 0; i < len; i += 16) {
        NSUInteger pktLen = MIN(16, len - i);
        NSData *pkt = [NSData dataWithBytesNoCopy:(void*)(bytes+i) length:pktLen freeWhenDone:NO];
        if (![self bulkWriteData:pkt error:err]) return NO;
    }
    return YES;
}

// MARK: - Challenge-response

- (void)challengeFromHash:(const uint8_t *)h wV:(uint16_t *)wV wI:(uint16_t *)wI {
    *wV = (uint16_t)((((uint16_t)h[3] + 0x84) & 0xFF) << 8) | (((uint16_t)h[1] + 0x3D) & 0xFF);
    *wI = (uint16_t)((((uint16_t)h[0] + 0x3B) & 0xFF) << 8) | (((uint16_t)h[2] + 0x41) & 0xFF);
}

// MARK: - USB primitives

- (NSData *)vendorIn:(uint8_t)req length:(int)len wValue:(uint16_t)wV wIndex:(uint16_t)wI
             timeout:(NSTimeInterval)t error:(NSError **)err {
    IOUSBDeviceRequest r;
    r.bmRequestType = 0xC0;
    r.bRequest      = req;
    r.wValue        = CFSwapInt16HostToLittle(wV);
    r.wIndex        = CFSwapInt16HostToLittle(wI);
    r.wLength       = CFSwapInt16HostToLittle((uint16_t)len);

    NSMutableData *data = [NSMutableData dataWithLength:len];
    NSUInteger transferred = 0;
    if (![self.device sendDeviceRequest:r data:data bytesTransferred:&transferred completionTimeout:t error:err]) {
        return nil;
    }
    return [data subdataWithRange:NSMakeRange(0, transferred)];
}

- (BOOL)vendorOut:(uint8_t)req data:(NSData *)data error:(NSError **)err {
    IOUSBDeviceRequest r;
    r.bmRequestType = 0x40;
    r.bRequest      = req;
    r.wValue        = 0;
    r.wIndex        = 0;
    r.wLength       = CFSwapInt16HostToLittle((uint16_t)data.length);

    NSMutableData *mData = [data mutableCopy];
    return [self.device sendDeviceRequest:r data:mData bytesTransferred:nil completionTimeout:5.0 error:err];
}

- (void)clearPipeIn  { [self.pipeIn  clearStallWithError:nil]; }
- (void)clearPipeOut { [self.pipeOut clearStallWithError:nil]; }

- (NSData *)bulkRead:(int)len timeout:(NSTimeInterval)t error:(NSError **)err {
    NSMutableData *buf = [NSMutableData dataWithLength:len];
    NSUInteger transferred = 0;
    if (![self.pipeIn sendIORequestWithData:buf bytesTransferred:&transferred completionTimeout:t error:err]) return nil;
    return [buf subdataWithRange:NSMakeRange(0, transferred)];
}

- (BOOL)bulkWriteData:(NSData *)data error:(NSError **)err {
    NSMutableData *mData = [data mutableCopy];
    NSUInteger transferred = 0;
    return [self.pipeOut sendIORequestWithData:mData bytesTransferred:&transferred completionTimeout:3.0 error:err];
}

@end
