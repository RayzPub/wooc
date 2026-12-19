#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>

static id attribute(AXUIElementRef element, CFStringRef name) {
    CFTypeRef value = NULL;
    if (!element || AXUIElementCopyAttributeValue(element, name, &value) != kAXErrorSuccess)
        return nil;
    return CFBridgingRelease(value);
}

static BOOL settable(AXUIElementRef element, CFStringRef name) {
    Boolean ok = false;
    return AXUIElementIsAttributeSettable(element, name, &ok) == kAXErrorSuccess && ok;
}

static BOOL supportsScopedControl(void) {
    return [NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion){27,3,0}];
}

static id focused(pid_t expectedPID) {
    // With per-app grants, address only the foreground application.
    AXUIElementRef root;
    if (supportsScopedControl()) {
        pid_t pid = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
        if (pid <= 0 || pid == getpid() || (expectedPID && pid != expectedPID)) return nil;
        root = AXUIElementCreateApplication(pid);
    } else {
        root = AXUIElementCreateSystemWide();
    }
    if (!root) return nil;
    id field = attribute(root, kAXFocusedUIElementAttribute);
    CFRelease(root);
    if (!field || CFGetTypeID((__bridge CFTypeRef)field) != AXUIElementGetTypeID()) return nil;
    return field;
}

// All ranges are UTF-16 offsets. The original field value stays on this Mac.
@interface Field : NSObject
@property(strong) id target;
@property(copy) NSString *expected;
@property NSRange owned;
@property pid_t pid;
- (BOOL)matches:(NSRange)selection;
- (BOOL)beginNextRound;
- (BOOL)replace:(NSString *)text;
@end

@implementation Field
#ifdef DV_FIELD_TEST
- (instancetype)initWithSnapshot:(NSString *)value caret:(NSUInteger)location {
    if (!(self = [super init])) return nil;
    _expected = [value copy];
    _owned = NSMakeRange(location, 0);
    return self;
}
#endif

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _target = focused(0);
    AXUIElementRef field = (__bridge AXUIElementRef)_target;
    if (!field || AXUIElementGetPid(field, &_pid) != kAXErrorSuccess) return nil;
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:_pid];
    if (!app.bundleIdentifier || _pid == getpid() ||
        [@[@"com.apple.Terminal", @"com.googlecode.iterm2", @"com.mitchellh.ghostty",
           @"dev.warp.Warp-Stable", @"org.alacritty"] containsObject:app.bundleIdentifier]) return nil;
    AXUIElementSetMessagingTimeout(field, 0.35);
    id role = attribute(field, kAXRoleAttribute);
    if (!role || ![@[@"AXTextField", @"AXTextArea", @"AXComboBox"] containsObject:role] ||
        [attribute(field, kAXSubroleAttribute) isEqual:@"AXSecureTextField"] ||
        !settable(field, kAXSelectedTextAttribute) ||
        !settable(field, kAXSelectedTextRangeAttribute)) return nil;
    id value = attribute(field, kAXValueAttribute);
    if (![value isKindOfClass:NSString.class] || [value length] > 200000) return nil;
    _expected = [value copy];
    if (![self selection:&_owned] || _owned.length || ![self matches:_owned]) return nil;
    return self;
}

- (BOOL)selection:(NSRange *)range {
    id raw = attribute((__bridge AXUIElementRef)_target, kAXSelectedTextRangeAttribute);
    CFRange r;
    if (!raw || CFGetTypeID((__bridge CFTypeRef)raw) != AXValueGetTypeID() ||
        !AXValueGetValue((__bridge AXValueRef)raw, kAXValueCFRangeType, &r) ||
        r.location < 0 || r.length < 0) return NO;
    *range = NSMakeRange(r.location, r.length);
    return YES;
}

- (BOOL)matches:(NSRange)selection {
    AXUIElementRef field = (__bridge AXUIElementRef)_target;
    NSRange actual;
    id active = focused(_pid);
    if (!active || !CFEqual(field, (__bridge CFTypeRef)active)) return NO;
    id value = attribute(field, kAXValueAttribute);
    return [value isKindOfClass:NSString.class] &&
        NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == _pid &&
        [attribute(field, kAXEnabledAttribute) isEqual:@YES] &&
        ![attribute(field, kAXSubroleAttribute) isEqual:@"AXSecureTextField"] &&
        NSMaxRange(selection) <= _expected.length &&
        [self selection:&actual] && NSEqualRanges(actual, selection) &&
        [_expected isEqualToString:value];
}

- (BOOL)beginNextRound {
    NSRange caret = NSMakeRange(NSMaxRange(_owned), 0);
    if (![self matches:caret]) return NO;
    _owned = caret;
    return YES;
}

- (BOOL)selectOwned {
    CFRange r = CFRangeMake(_owned.location, _owned.length);
    AXValueRef selection = AXValueCreate(kAXValueCFRangeType, &r);
    if (!selection) return NO;
    AXError error = AXUIElementSetAttributeValue((__bridge AXUIElementRef)_target,
                                                kAXSelectedTextRangeAttribute, selection);
    CFRelease(selection);
    return error == kAXErrorSuccess;
}

- (BOOL)insert:(NSString *)text {
    return AXUIElementSetAttributeValue((__bridge AXUIElementRef)_target, kAXSelectedTextAttribute,
                                        (__bridge CFStringRef)text) == kAXErrorSuccess;
}

- (BOOL)replace:(NSString *)text {
    if (![self matches:NSMakeRange(NSMaxRange(_owned), 0)]) return NO;
    if (_owned.length && (![self selectOwned] || ![self matches:_owned])) return NO;
    if (![self insert:text]) return NO;
    _expected = [_expected stringByReplacingCharactersInRange:_owned withString:text];
    _owned.length = text.length;
    return [self matches:NSMakeRange(NSMaxRange(_owned), 0)];
}
@end
