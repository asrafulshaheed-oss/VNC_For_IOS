#!/usr/bin/env python3
p = "/home/boss/Music/VNC_For_Android/VNC_For_IOS/Our_version/Source_code/ios/Sources/Features/VGScreen.m"
s = open(p).read()

def rep(old, new):
    global s
    assert s.count(old) == 1, (s.count(old), old[:80])
    s = s.replace(old, new)

rep("""- (VGSubscriber *)subscriberForLink:(VGLink *)link {
    for (VGSubscriber *s in self.subscribers) {
        if (s.link == link) return s;
    }
    return nil;
}""",
"""- (VGSubscriber *)subscriberForLink:(VGLink *)link {
    @synchronized (self) {
        for (VGSubscriber *s in self.subscribers) {
            if (s.link == link) return s;
        }
    }
    return nil;
}""")

rep("""        sub = [VGSubscriber new];
        sub.link = link;
        sub.credit = kVGScreenWindow;
        [self.subscribers addObject:sub];""",
"""        sub = [VGSubscriber new];
        sub.link = link;
        sub.credit = kVGScreenWindow;
        @synchronized (self) { [self.subscribers addObject:sub]; }""")

rep("""    if (link) {
        VGSubscriber *sub = [self subscriberForLink:link];
        if (sub) [self.subscribers removeObject:sub];
    }
    if (self.subscribers.count == 0) [self stopAll];""",
"""    if (link) {
        VGSubscriber *sub = [self subscriberForLink:link];
        @synchronized (self) { if (sub) [self.subscribers removeObject:sub]; }
    }
    BOOL empty = NO;
    @synchronized (self) { empty = (self.subscribers.count == 0); }
    if (empty) [self stopAll];""")

rep("""- (void)stopAll {
    [self.subscribers removeAllObjects];""",
"""- (void)stopAll {
    @synchronized (self) { [self.subscribers removeAllObjects]; }""")

rep("""- (void)dropAllSubscribers {
    [self.subscribers removeAllObjects];""",
"""- (void)dropAllSubscribers {
    @synchronized (self) { [self.subscribers removeAllObjects]; }""")

rep("""    NSMutableArray *links = [NSMutableArray array];
    for (VGSubscriber *s in self.subscribers) {
        [links addObject:@{@"credit": @(s.credit), @"link": s.link.server.sid ?: @""}];
    }""",
"""    NSMutableArray *links = [NSMutableArray array];
    NSArray<VGSubscriber *> *subs;
    @synchronized (self) { subs = [self.subscribers copy]; }
    for (VGSubscriber *s in subs) {
        [links addObject:@{@"credit": @(s.credit), @"link": s.link.server.sid ?: @""}];
    }""")

open(p, "w").write(s)
print("screen locking added")
