#!/usr/bin/env python3
p = "/home/boss/Music/VNC_For_Android/VNC_For_IOS/Our_version/Source_code/ios/Sources/Core/VGLink.m"
s = open(p).read()

old = "@property (nonatomic, assign) BOOL helloSent;"
new = "@property (nonatomic, strong) NSLock *sendLock;\n@property (nonatomic, assign) BOOL helloSent;"
assert s.count(old) == 1
s = s.replace(old, new)

old = '        _session = @"";'
new = '        _session = @"";\n        _sendLock = [NSLock new];'
assert s.count(old) == 1
s = s.replace(old, new)

old = """    if (self.secureKey) {
        NSData *sealed = [self sealFrame:kVGTJSON payload:data];
        if (sealed == nil) return NO;
        [self.transport sendType:kVGTENC payload:sealed];
    } else {
        [self.transport sendType:kVGTJSON payload:data];
    }
    return YES;"""
new = """    // Sealing and sending must be atomic: the GCM nonce is a counter, so
    // two threads sealing at once would reuse a nonce, and out-of-order
    // sends would break the receiver's counter check.
    [self.sendLock lock];
    if (self.secureKey) {
        NSData *sealed = [self sealFrame:kVGTJSON payload:data];
        if (sealed == nil) { [self.sendLock unlock]; return NO; }
        [self.transport sendType:kVGTENC payload:sealed];
    } else {
        [self.transport sendType:kVGTJSON payload:data];
    }
    [self.sendLock unlock];
    return YES;"""
assert s.count(old) == 1
s = s.replace(old, new)

old = """    if (self.secureKey) {
        NSData *sealed = [self sealFrame:type payload:payload];
        if (sealed == nil) return NO;
        [self.transport sendType:kVGTENC payload:sealed];
    } else {
        [self.transport sendType:type payload:payload];
    }
    return YES;"""
new = """    [self.sendLock lock];
    if (self.secureKey) {
        NSData *sealed = [self sealFrame:type payload:payload];
        if (sealed == nil) { [self.sendLock unlock]; return NO; }
        [self.transport sendType:kVGTENC payload:sealed];
    } else {
        [self.transport sendType:type payload:payload];
    }
    [self.sendLock unlock];
    return YES;"""
assert s.count(old) == 1
s = s.replace(old, new)

open(p, "w").write(s)
print("send lock added")
