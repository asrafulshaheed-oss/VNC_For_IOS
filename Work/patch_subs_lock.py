#!/usr/bin/env python3
base = "/home/boss/Music/VNC_For_Android/VNC_For_IOS/Our_version/Source_code/ios/Sources/Features/"

# ---------------- VGCamera ----------------
p = base + "VGCamera.m"
s = open(p).read()

old = """- (VGCameraSubscriber *)subscriberForLink:(VGLink *)link {
    for (VGCameraSubscriber *s in self.subscribers) if (s.link == link) return s;
    return nil;
}"""
new = """- (VGCameraSubscriber *)subscriberForLink:(VGLink *)link {
    @synchronized (self) {
        for (VGCameraSubscriber *s in self.subscribers) if (s.link == link) return s;
    }
    return nil;
}"""
assert s.count(old) == 1
s = s.replace(old, new)

old = """    VGCameraSubscriber *sub = [self subscriberForLink:link];
    if (sub == nil) {
        sub = [VGCameraSubscriber new];
        sub.link = link;
        sub.credit = kVGPhotoWindow;
        [self.subscribers addObject:sub];
    }"""
new = """    VGCameraSubscriber *sub = [self subscriberForLink:link];
    if (sub == nil) {
        sub = [VGCameraSubscriber new];
        sub.link = link;
        sub.credit = kVGPhotoWindow;
        @synchronized (self) { [self.subscribers addObject:sub]; }
    }"""
assert s.count(old) == 1
s = s.replace(old, new)

old = """    if (link) {
        VGCameraSubscriber *sub = [self subscriberForLink:link];
        if (sub) [self.subscribers removeObject:sub];
    }
    if (self.subscribers.count == 0) [self stopAll];"""
new = """    if (link) {
        VGCameraSubscriber *sub = [self subscriberForLink:link];
        @synchronized (self) { if (sub) [self.subscribers removeObject:sub]; }
    }
    BOOL empty = NO;
    @synchronized (self) { empty = (self.subscribers.count == 0); }
    if (empty) [self stopAll];"""
assert s.count(old) == 1
s = s.replace(old, new)

old = """- (void)stopAll {
    [self.subscribers removeAllObjects];"""
new = """- (void)stopAll {
    @synchronized (self) { [self.subscribers removeAllObjects]; }"""
assert s.count(old) == 1
s = s.replace(old, new)

old = """- (NSDictionary *)info {
    NSMutableArray *links = [NSMutableArray array];
    for (VGCameraSubscriber *s in self.subscribers) {
        [links addObject:@{@"credit": @(s.credit), @"link": s.link.server.sid ?: @""}];
    }"""
new = """- (NSDictionary *)info {
    NSMutableArray *links = [NSMutableArray array];
    NSArray<VGCameraSubscriber *> *subs;
    @synchronized (self) { subs = [self.subscribers copy]; }
    for (VGCameraSubscriber *s in subs) {
        [links addObject:@{@"credit": @(s.credit), @"link": s.link.server.sid ?: @""}];
    }"""
assert s.count(old) == 1
s = s.replace(old, new)

old = """- (void)captureOutput:(AVCaptureOutput *)output didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
       fromConnection:(AVCaptureConnection *)connection {
    if (!self.running || self.subscribers.count == 0) return;"""
new = """- (void)captureOutput:(AVCaptureOutput *)output didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
       fromConnection:(AVCaptureConnection *)connection {
    if (!self.running) return;
    @synchronized (self) { if (self.subscribers.count == 0) return; }"""
assert s.count(old) == 1
s = s.replace(old, new)

old = """    for (VGCameraSubscriber *s in [self.subscribers copy]) {"""
new = """    NSArray<VGCameraSubscriber *> *subs;
    @synchronized (self) { subs = [self.subscribers copy]; }
    for (VGCameraSubscriber *s in subs) {"""
assert s.count(old) == 1
s = s.replace(old, new)

open(p, "w").write(s)

# ---------------- VGScreen ----------------
p = base + "VGScreen.m"
s = open(p).read()

old = """- (VGSubscriber *)subscriberForLink:(VGLink *)link {
    for (VGSubscriber *s in self.subscribers) {
        if (s.link == link) return s;
    }
    return nil;
}"""
new = """- (VGSubscriber *)subscriberForLink:(VGLink *)link {
    @synchronized (self) {
        for (VGSubscriber *s in self.subscribers) {
            if (s.link == link) return s;
        }
    }
    return nil;
}"""
assert s.count(old) == 1
s = s.replace(old, new)

old = """        VGSubscriber *sub = [VGSubscriber new];
        sub.link = link;
        sub.credit = kVGScreenWindow;
        [self.subscribers addObject:sub];"""
new = """        VGSubscriber *sub = [VGSubscriber new];
        sub.link = link;
        sub.credit = kVGScreenWindow;
        @synchronized (self) { [self.subscribers addObject:sub]; }"""
assert s.count(old) == 1
s = s.replace(old, new)

old = """    if (link) {
        VGSubscriber *sub = [self subscriberForLink:link];
        if (sub) [self.subscribers removeObject:sub];
    }
    if (self.subscribers.count == 0) [self stopAll];"""
new = """    if (link) {
        VGSubscriber *sub = [self subscriberForLink:link];
        @synchronized (self) { if (sub) [self.subscribers removeObject:sub]; }
    }
    BOOL empty = NO;
    @synchronized (self) { empty = (self.subscribers.count == 0); }
    if (empty) [self stopAll];"""
assert s.count(old) == 1
s = s.replace(old, new)

old = """- (void)stopAll {
    [self.subscribers removeAllObjects];"""
new = """- (void)stopAll {
    @synchronized (self) { [self.subscribers removeAllObjects]; }"""
assert s.count(old) == 1
s = s.replace(old, new)

old = """- (void)dropAllSubscribers {
    [self.subscribers removeAllObjects];"""
new = """- (void)dropAllSubscribers {
    @synchronized (self) { [self.subscribers removeAllObjects]; }"""
assert s.count(old) == 1
s = s.replace(old, new)

old = """    NSMutableArray *links = [NSMutableArray array];
    for (VGSubscriber *s in self.subscribers) {
        [links addObject:@{@"credit": @(s.credit), @"link": s.link.server.sid ?: @""}];
    }"""
new = """    NSMutableArray *links = [NSMutableArray array];
    NSArray<VGSubscriber *> *subs;
    @synchronized (self) { subs = [self.subscribers copy]; }
    for (VGSubscriber *s in subs) {
        [links addObject:@{@"credit": @(s.credit), @"link": s.link.server.sid ?: @""}];
    }"""
assert s.count(old) == 1
s = s.replace(old, new)

old = """        NSArray<VGSubscriber *> *subs = [self.subscribers copy];
        for (VGSubscriber *s in subs) {"""
new = """        NSArray<VGSubscriber *> *subs = [self.subscribers copy];
        for (VGSubscriber *s in subs) {"""
assert s.count(old) == 1  # already inside @synchronized block

open(p, "w").write(s)
print("subscriber locking added")
