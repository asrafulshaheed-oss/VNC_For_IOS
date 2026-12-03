#import "VGImage.h"
#import <UIKit/UIKit.h>
#import <CoreVideo/CoreVideo.h>
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>

@implementation VGImage

+ (CIContext *)context {
    static CIContext *ctx = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ctx = [CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer: @NO}];
    });
    return ctx;
}

+ (NSData *)jpegFromSampleBuffer:(CMSampleBufferRef)sampleBuffer
                        maxWidth:(NSInteger)maxWidth
                         quality:(NSInteger)quality
                        outWidth:(NSInteger *)outWidth
                       outHeight:(NSInteger *)outHeight {
    if (sampleBuffer == NULL || !CMSampleBufferIsValid(sampleBuffer)) return nil;
    CVImageBufferRef buffer = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (buffer == NULL) return nil;
    CIImage *image = [CIImage imageWithCVPixelBuffer:buffer];
    if (image == nil) return nil;
    CGImageRef cg = [[self context] createCGImage:image fromRect:image.extent];
    if (cg == NULL) return nil;
    NSData *data = [self jpegFromImage:cg maxWidth:maxWidth quality:quality
                              outWidth:outWidth outHeight:outHeight];
    CGImageRelease(cg);
    return data;
}

+ (NSData *)jpegFromUIImage:(UIImage *)image
                   maxWidth:(NSInteger)maxWidth
                    quality:(NSInteger)quality
                   outWidth:(NSInteger *)outWidth
                  outHeight:(NSInteger *)outHeight {
    if (image == nil) return nil;
    // UIImage.CGImage carries the raw sensor buffer and drops EXIF
    // orientation. Redraw once so portrait photos stay upright.
    if (image.imageOrientation != UIImageOrientationUp) {
        UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
        fmt.scale = 1.0;
        UIGraphicsImageRenderer *renderer =
            [[UIGraphicsImageRenderer alloc] initWithSize:image.size format:fmt];
        image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [image drawInRect:CGRectMake(0, 0, image.size.width, image.size.height)];
        }];
    }
    if (image.CGImage == NULL) return nil;
    return [self jpegFromImage:image.CGImage maxWidth:maxWidth quality:quality
                      outWidth:outWidth outHeight:outHeight];
}

+ (NSData *)jpegFromImage:(CGImageRef)image
                 maxWidth:(NSInteger)maxWidth
                  quality:(NSInteger)quality
                 outWidth:(NSInteger *)outWidth
                outHeight:(NSInteger *)outHeight {
    if (image == NULL) return nil;
    size_t sw = CGImageGetWidth(image);
    size_t sh = CGImageGetHeight(image);
    if (sw == 0 || sh == 0) return nil;

    double scale = 1.0;
    if (maxWidth > 0 && sw > (size_t)maxWidth) scale = (double)maxWidth / (double)sw;
    NSInteger w = MAX(2, (NSInteger)lround(sw * scale));
    NSInteger h = MAX(2, (NSInteger)lround(sh * scale));

    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)w, (size_t)h, 8, 0, space,
                                             kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    if (ctx == NULL) return nil;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), image);
    CGImageRef scaled = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (scaled == NULL) return nil;

    NSMutableData *out = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out,
                                                                  CFSTR("public.jpeg"), 1, NULL);
    if (dest == NULL) { CGImageRelease(scaled); return nil; }
    double q = MAX(0.2, MIN(0.95, (quality <= 0 ? 60 : quality) / 100.0));
    NSDictionary *opts = @{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @(q)};
    CGImageDestinationAddImage(dest, scaled, (__bridge CFDictionaryRef)opts);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(scaled);
    if (!ok) return nil;
    if (outWidth) *outWidth = w;
    if (outHeight) *outHeight = h;
    return out;
}

@end
