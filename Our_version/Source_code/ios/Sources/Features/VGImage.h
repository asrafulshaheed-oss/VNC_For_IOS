#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@class UIImage;

/** Shared CMSampleBuffer/CGImage -> JPEG conversion with downscaling. */
@interface VGImage : NSObject

+ (nullable NSData *)jpegFromSampleBuffer:(CMSampleBufferRef)sampleBuffer
                                 maxWidth:(NSInteger)maxWidth
                                  quality:(NSInteger)quality
                                 outWidth:(NSInteger *)outWidth
                                outHeight:(NSInteger *)outHeight;

+ (nullable NSData *)jpegFromImage:(CGImageRef)image
                          maxWidth:(NSInteger)maxWidth
                           quality:(NSInteger)quality
                          outWidth:(NSInteger *)outWidth
                         outHeight:(NSInteger *)outHeight;

+ (nullable NSData *)jpegFromUIImage:(UIImage *)image
                            maxWidth:(NSInteger)maxWidth
                             quality:(NSInteger)quality
                            outWidth:(NSInteger *)outWidth
                           outHeight:(NSInteger *)outHeight;

@end

NS_ASSUME_NONNULL_END
