#!/usr/bin/env python3
base = "/home/boss/Music/VNC_For_Android/VNC_For_IOS/Our_version/Source_code/ios/Sources/Features/"

p = base + "VGCamera.m"
s = open(p).read()
old = """        [out setSampleBufferDelegate:self queue:self.videoQueue];
        if (![session canAddOutput:out]) return;
        [session addOutput:out];"""
new = """        [out setSampleBufferDelegate:self queue:self.videoQueue];
        if (![session canAddOutput:out]) return;
        [session addOutput:out];
        AVCaptureConnection *conn = [out connectionWithMediaType:AVMediaTypeVideo];
        if (@available(iOS 17.0, *)) {
            if ([conn isVideoRotationAngleSupported:90]) conn.videoRotationAngle = 90;
        } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            if (conn.isVideoOrientationSupported) conn.videoOrientation = AVCaptureVideoOrientationPortrait;
#pragma clang diagnostic pop
        }"""
assert s.count(old) == 1
s = s.replace(old, new)
open(p, "w").write(s)

p = base + "VGImage.m"
s = open(p).read()
old = """+ (NSData *)jpegFromUIImage:(UIImage *)image
                   maxWidth:(NSInteger)maxWidth
                    quality:(NSInteger)quality
                   outWidth:(NSInteger *)outWidth
                  outHeight:(NSInteger *)outHeight {
    if (image == nil || image.CGImage == NULL) return nil;
    return [self jpegFromImage:image.CGImage maxWidth:maxWidth quality:quality
                      outWidth:outWidth outHeight:outHeight];
}"""
new = """+ (NSData *)jpegFromUIImage:(UIImage *)image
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
}"""
assert s.count(old) == 1
s = s.replace(old, new)
open(p, "w").write(s)
print("orientation handling added")
