#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>

NS_ASSUME_NONNULL_BEGIN
@interface ASMediaSamples : NSObject
- (nullable CMSampleBufferRef)video:(NSData *)bytes at:(CMTime)time CF_RETURNS_RETAINED;
- (nullable CMSampleBufferRef)audio:(NSData *)bytes codec:(uint8_t)codec at:(CMTime)time CF_RETURNS_RETAINED;
@end
NS_ASSUME_NONNULL_END
