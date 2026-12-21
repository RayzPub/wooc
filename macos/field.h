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

static BOOL chromium(NSString *bundle) {
    return bundle && [@[@"com.google.Chrome", @"com.google.Chrome.beta", @"com.google.Chrome.canary",
        @"org.chromium.Chromium", @"com.microsoft.edgemac", @"com.brave.Browser",
        @"com.vivaldi.Vivaldi", @"com.operasoftware.Opera"] containsObject:bundle];
}

// Chrome debounces this request for two seconds. Repeating it resets the timer.
static inline void requestWebTree(NSRunningApplication *app) {
    static NSMutableSet<NSRunningApplication *> *requested;
    if (!requested) requested = [NSMutableSet set];
    for (NSRunningApplication *old in requested.allObjects)
        if (old.terminated) [requested removeObject:old];
    if ([requested containsObject:app]) return;
    AXUIElementRef root = AXUIElementCreateApplication(app.processIdentifier);
    if (!root) return;
    AXUIElementSetMessagingTimeout(root, 0.35);
    if (AXUIElementSetAttributeValue(root, CFSTR("AXEnhancedUserInterface"), kCFBooleanTrue) == kAXErrorSuccess)
        [requested addObject:app];
    CFRelease(root);
}

static BOOL inWebArea(AXUIElementRef field) {
    id parent = attribute(field, kAXParentAttribute);
    for (int i=0; parent && i<32; i++) {
        if (CFGetTypeID((__bridge CFTypeRef)parent) != AXUIElementGetTypeID()) return NO;
        AXUIElementRef node = (__bridge AXUIElementRef)parent;
        if ([attribute(node, kAXRoleAttribute) isEqual:@"AXWebArea"]) return YES;
        parent = attribute(node, kAXParentAttribute);
    }
    return NO;
}

static BOOL canTypeInWebField(AXUIElementRef field) {
    if (![attribute(field, kAXFocusedAttribute) isEqual:@YES] ||
        [attribute(field, CFSTR("AXReadOnly")) isEqual:@YES] ||
        !settable(field, kAXSelectedTextRangeAttribute)) return NO;
    id role = attribute(field, kAXRoleAttribute);
    if ([role isEqual:@"AXGroup"]) {
        id editable = attribute(field, CFSTR("AXEditableAncestor"));
        return editable && CFEqual((__bridge CFTypeRef)editable, field);
    }
    return ([role isEqual:@"AXTextField"] || [role isEqual:@"AXTextArea"] ||
            [role isEqual:@"AXComboBox"]) && settable(field, kAXValueAttribute);
}

static id focusedFrom(AXUIElementRef root) {
    if (!root) return nil;
    id field = attribute(root, kAXFocusedUIElementAttribute);
    CFRelease(root);
    if (!field || CFGetTypeID((__bridge CFTypeRef)field) != AXUIElementGetTypeID()) return nil;
    return field;
}

static id focused(pid_t expectedPID) {
    NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
    pid_t pid = app.processIdentifier;
    if (pid <= 0 || pid == getpid() || (expectedPID && pid != expectedPID)) return nil;
    if (supportsScopedControl() || chromium(app.bundleIdentifier) || [app.bundleIdentifier isEqual:@"com.apple.Safari"])
        return focusedFrom(AXUIElementCreateApplication(pid));
    return focusedFrom(AXUIElementCreateSystemWide());
}

// Wait only for a missing web tree. Never wait for a rejected input (e.g.
// a password field or an existing selection) to become a different input.
static inline BOOL webTreePending(pid_t pid) {
    id active = focused(pid);
    if (!active) return YES;
    AXUIElementRef element = (__bridge AXUIElementRef)active;
    id role = attribute(element, kAXRoleAttribute);
    if ([attribute(element, kAXSubroleAttribute) isEqual:@"AXSecureTextField"] ||
        attribute(element, kAXSelectedTextRangeAttribute)) return NO;
    return !role || [@[@"AXWebArea", @"AXGroup", @"AXWindow", @"AXScrollArea",
                        @"AXApplication", @"AXUnknown"] containsObject:role];
}

// All ranges are UTF-16 offsets. The original field value stays on this Mac.
@interface Field : NSObject
@property(strong) id target;
@property(copy) NSString *expected;
@property NSRange owned;
@property pid_t pid;
@property BOOL browser, typeText;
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
    BOOL chrome = chromium(app.bundleIdentifier);
    _browser = chrome || [app.bundleIdentifier isEqual:@"com.apple.Safari"];
    id role = attribute(field, kAXRoleAttribute);
    if (!role || [attribute(field, kAXSubroleAttribute) isEqual:@"AXSecureTextField"] ||
        [attribute(field, CFSTR("AXReadOnly")) isEqual:@YES] ||
        !settable(field, kAXSelectedTextRangeAttribute)) return nil;
    BOOL group = [role isEqual:@"AXGroup"];
    if (!group && ![@[@"AXTextField", @"AXTextArea", @"AXComboBox"] containsObject:role]) return nil;
    // Safari also advertises AXSelectedText on readonly inputs. Even writable
    // web fields can acknowledge that setter without applying the change.
    _typeText = _browser && inWebArea(field);
    if (_typeText) {
        if (!canTypeInWebField(field)) return nil;
    } else if (group || !settable(field, kAXSelectedTextAttribute)) return nil;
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

- (BOOL)stillFocused {
    AXUIElementRef field = (__bridge AXUIElementRef)_target;
    id active = focused(_pid);
    return active && CFEqual(field, (__bridge CFTypeRef)active) &&
        NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == _pid &&
        [attribute(field, kAXEnabledAttribute) isEqual:@YES] &&
        ![attribute(field, kAXSubroleAttribute) isEqual:@"AXSecureTextField"] &&
        (!_typeText || canTypeInWebField(field));
}

- (BOOL)matches:(NSRange)selection {
    if (![self stillFocused]) return NO;
    NSRange actual;
    id value = attribute((__bridge AXUIElementRef)_target, kAXValueAttribute);
    return [value isKindOfClass:NSString.class] &&
        NSMaxRange(selection) <= _expected.length &&
        [self selection:&actual] && NSEqualRanges(actual, selection) &&
        [_expected isEqualToString:value];
}

// Renderer updates can arrive after the AX call returns. Retry reads only.
- (BOOL)confirm:(NSRange)selection alternative:(NSString *)alternative {
    NSTimeInterval until = NSProcessInfo.processInfo.systemUptime + 0.35;
    while (![self matches:selection]) {
        if (!_browser || NSProcessInfo.processInfo.systemUptime >= until || ![self stillFocused]) return NO;
        if (alternative) {
            NSString *primary = _expected;
            _expected = alternative;
            if ([self matches:selection]) return YES;
            _expected = primary;
        }
        [NSThread sleepForTimeInterval:0.012];
    }
    return YES;
}

- (BOOL)confirm:(NSRange)selection {
    return [self confirm:selection alternative:nil];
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

- (BOOL)typeChunk:(NSString *)text {
    if (text.length > 20 || (!text.length && !_owned.length)) return NO;
    if (CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState) &
        (kCGEventFlagMaskCommand | kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskShift))
        return NO;
    CGKeyCode code = text.length ? 0 : 51; // Delete only a verified, nonempty selection.
    CGEventRef down = CGEventCreateKeyboardEvent(NULL, code, true);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL, code, false);
    if (!down || !up) {
        if (down) CFRelease(down);
        if (up) CFRelease(up);
        return NO;
    }
    CGEventSetFlags(down, 0);
    CGEventSetFlags(up, 0);
    if (text.length) {
        UniChar chars[20];
        [text getCharacters:chars range:NSMakeRange(0,text.length)];
        CGEventKeyboardSetUnicodeString(down, text.length, chars);
        CGEventKeyboardSetUnicodeString(up, text.length, chars);
    }
    BOOL ok = [self matches:_owned];
    if (ok) {
        CGEventPostToPid(_pid, down);
        CGEventPostToPid(_pid, up);
    }
    CFRelease(down);
    CFRelease(up);
    return ok;
}

- (BOOL)typeReplacement:(NSString *)text {
    // Match editor.rs: Foundation's controlCharacterSet also contains the
    // zero-width joiner in composed emoji and other Unicode format characters.
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c < 0x20 || (c >= 0x7f && c <= 0x9f) || c == 0x2028 || c == 0x2029) return NO;
    }
    NSUInteger base = _owned.location, offset = 0;
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 1.5;
    do {
        if (NSProcessInfo.processInfo.systemUptime > deadline) return NO;
        NSUInteger end = offset;
        while (end < text.length) {
            NSUInteger next = NSMaxRange([text rangeOfComposedCharacterSequenceAtIndex:end]);
            if (next-offset > 20) break;
            end = next;
        }
        if (end == offset && offset < text.length) return NO;
        NSString *chunk = [text substringWithRange:NSMakeRange(offset,end-offset)];
        BOOL emptyLine = [_expected isEqualToString:@"\n"] && !_owned.location && !_owned.length;
        if (![self typeChunk:chunk]) return NO;
        _expected = [_expected stringByReplacingCharactersInRange:_owned withString:chunk];
        _owned = NSMakeRange(base+end,0);
        // WebKit can expose the <br> of a cleared contenteditable as one LF.
        // Only accept this transition at the empty caret, after our own edit.
        // Keep the exact raw snapshot; never select or delete the placeholder.
        NSString *alternative = emptyLine ? chunk : !_expected.length ? @"\n" : nil;
        if (![self confirm:_owned alternative:alternative]) return NO;
        offset = end;
    } while (offset < text.length);
    _owned = NSMakeRange(base,text.length);
    return YES;
}

- (BOOL)replace:(NSString *)text {
    if (![self matches:NSMakeRange(NSMaxRange(_owned), 0)]) return NO;
    if (_typeText && _owned.length) {
        NSString *old = [_expected substringWithRange:_owned];
        if ([text isEqualToString:old]) return YES;
        if (text.length > old.length && [[text substringToIndex:old.length] isEqualToString:old]) {
            NSUInteger base = _owned.location;
            _owned = NSMakeRange(NSMaxRange(_owned), 0);
            if (![self typeReplacement:[text substringFromIndex:old.length]]) return NO;
            _owned = NSMakeRange(base,text.length);
            return YES;
        }
    }
    if (_owned.length && (![self selectOwned] || ![self confirm:_owned])) return NO;
    if (_typeText) return [self typeReplacement:text];
    if (![self insert:text]) return NO;
    _expected = [_expected stringByReplacingCharactersInRange:_owned withString:text];
    _owned.length = text.length;
    return [self confirm:NSMakeRange(NSMaxRange(_owned), 0)];
}
@end
