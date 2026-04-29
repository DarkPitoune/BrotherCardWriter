#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Wraps the Brother PE-190D card writer USB protocol (IOUSBHost).
@interface BrotherUSBDriver : NSObject

/// Returns YES if any PE-190D card writer (VID 04f9:21xx) is currently connected.
+ (BOOL)isDevicePresent;

/// Find the USB device (VID 04f9, PIDs 2100-2103) and open it.
/// Returns NO and sets error if not found or cannot be opened.
- (BOOL)openWithError:(NSError **)error;

/// Release all USB resources.
- (void)close;

/// Open device, initialise protocol, read the PEC stitch region (0x019390, up to 8 KB), close.
/// Returns raw bytes; caller should trim at FF 00 before decoding.
- (nullable NSData *)readCardPECWithError:(NSError **)error;

/// Read an arbitrary flash region. Caller is responsible for opening the device first.
/// Does NOT call initProtocol — assumes device is already initialised.
- (nullable NSData *)readFlashAt:(uint32_t)offset length:(uint32_t)length error:(NSError **)error;

/// Read the full 128KB flash, chunked. Requires device opened + initProtocol called.
- (nullable NSData *)readFullFlashWithError:(NSError **)error;

/// Initialise protocol on an already-opened device.
- (BOOL)initProtocolWithError:(NSError **)error;

/// Re-read the card and byte-compare against the source binary that was just written.
/// Honours the template `-4` rule: for sources ≤ 103,642 B, the last 4 bytes are
/// expected to be 0xFF on the card (PE-Design's intentional skip). Bytes beyond the
/// source length must all be 0xFF.
/// Returns YES on byte-exact match. On mismatch, returns NO and sets a localized error
/// describing the count and first divergent offset.
- (BOOL)verifyCardAgainst:(NSData *)source error:(NSError **)error
    NS_SWIFT_NAME(verifyCard(against:));

/// Write a 103642-byte card binary to the flash card.
/// Calls logBlock on each protocol step and phaseBlock with (description, 0-1 progress).
/// Both blocks are called on the calling thread — dispatch to main if needed.
- (BOOL)writeCard:(NSData *)cardData
         logBlock:(nullable void(^)(NSString *message))logBlock
       phaseBlock:(nullable void(^)(NSString *phase, double progress))phaseBlock
            error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
