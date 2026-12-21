// Opt-in integration test. Only ever edit a control on our local fixture.
#import "../src/field.h"

static BOOL fixture(AXUIElementRef field, NSString *path) {
    id ancestor = (__bridge id)field;
    for (int i = 0; ancestor && i < 40; i++) {
        AXUIElementRef node = (__bridge AXUIElementRef)ancestor;
        if (CFGetTypeID((__bridge CFTypeRef)ancestor) != AXUIElementGetTypeID()) return NO;
        if ([attribute(node,kAXRoleAttribute) isEqual:@"AXWebArea"]) {
            id url = attribute(node,kAXURLAttribute);
            if ([url isKindOfClass:NSString.class]) url = [NSURL URLWithString:url];
            return [url isKindOfClass:NSURL.class] && [url isFileURL] &&
                [[[url path] stringByResolvingSymlinksInPath] isEqual:path];
        }
        ancestor = attribute(node,kAXParentAttribute);
    }
    return NO;
}

static int run(NSString *path, NSString *name) {
    NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (![app.bundleIdentifier isEqual:@"com.apple.Safari"] && !chromium(app.bundleIdentifier)) return 2;
    for (int i=0;i<2;i++) {
        AXUIElementRef root = i ? AXUIElementCreateApplication(app.processIdentifier) : AXUIElementCreateSystemWide();
        CFTypeRef raw = NULL;
        AXError err = AXUIElementCopyAttributeValue(root,kAXFocusedUIElementAttribute,&raw);
        printf("%s error=%d\n",i ? "app" : "system",err);
        if (raw) CFRelease(raw);
        CFRelease(root);
    }
    id active = focused(0);
    AXUIElementRef field = (__bridge AXUIElementRef)active;
    if (!field) { puts("NO FOCUS"); return 3; }
    pid_t pid = 0;
    AXUIElementGetPid(field,&pid);
    printf("browser=%s pidMatch=%d role=%s web=%d\n",app.bundleIdentifier.UTF8String,
           pid == app.processIdentifier, [attribute(field,kAXRoleAttribute) UTF8String], inWebArea(field));
    if (!fixture(field,path)) { puts("NOT FIXTURE"); return 4; }
    NSString *label = [@"wooc-test-" stringByAppendingString:name];
    if (![attribute(field,kAXDescriptionAttribute) isEqual:label] &&
        ![attribute(field,kAXTitleAttribute) isEqual:label] &&
        ![attribute(field,CFSTR("AXDOMIdentifier")) isEqual:name]) {
        puts("UNEXPECTED CONTROL");
        return 5;
    }
    printf("enabled=%d focused=%d editable=%d readonly=%d secure=%d\n",
        [attribute(field,kAXEnabledAttribute) isEqual:@YES], [attribute(field,kAXFocusedAttribute) isEqual:@YES],
        !!attribute(field,CFSTR("AXEditableAncestor")), [attribute(field,CFSTR("AXReadOnly")) isEqual:@YES],
        [attribute(field,kAXSubroleAttribute) isEqual:@"AXSecureTextField"]);
    Field *test = [Field new];
    printf("writable: selected=%d range=%d value=%d bound=%d\n",
           settable(field,kAXSelectedTextAttribute),settable(field,kAXSelectedTextRangeAttribute),
           settable(field,kAXValueAttribute),test != nil);
    if ([name isEqual:@"secret"] || [name isEqual:@"locked"]) return test ? 6 : 0;
    if (!test || ![test.target isEqual:active]) return 7;
    BOOL existing = [name isEqual:@"existing"];
    NSString *initial = existing ? @"前后" : @"";
    printf("initial=%lu caret=%lu type=%d\n",test.expected.length,test.owned.location,test.typeText);
    BOOL rich = [name isEqual:@"rich"];
    if (rich && [test.expected isEqual:@"\n"]) initial = @"\n";
    if (![test.expected isEqual:initial] || test.owned.location != (existing ? 1 : 0)) return 8;
    for (NSString *text in @[@"周三", @"周三👩‍💻下午", @"周五", @"", @"这是一次超过二十个字符的测试，用于验证分段写入后的位置。", @""]) {
        printf("step=%lu\n",text.length);
        if (!fixture(field,path) || ![test replace:text]) {
            NSRange current = {NSNotFound,0};
            [test selection:&current];
            printf("FAILED replacementLength=%lu caret=%lu selection=%lu actualLength=%lu focus=%d\n",
                   text.length,current.location,current.length, [attribute(field,kAXValueAttribute) length], [test stillFocused]);
            return 9;
        }
        NSString *expected = existing ? [NSString stringWithFormat:@"前%@后",text] : text;
        id raw = attribute(field,kAXValueAttribute);
        if (!([raw isEqual:expected] || (rich && !text.length && [raw isEqual:@"\n"]))) return 10;
    }
    return 0;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc == 2 && !strcmp(argv[1],"--permission")) {
            return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{
                (__bridge id)kAXTrustedCheckOptionPrompt:@YES}) ? 0 : 1;
        }
        if (argc != 3) return 64;
        NSString *path = [[NSString stringWithUTF8String:argv[1]] stringByResolvingSymlinksInPath];
        NSString *name = [NSString stringWithUTF8String:argv[2]];
        if (![path.lastPathComponent isEqual:@"browser.html"] ||
            ![@[@"plain",@"multi",@"rich",@"existing",@"secret",@"locked"] containsObject:name]) return 64;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            printf("AX=%d test=%s\n",AXIsProcessTrusted(),name.UTF8String);
            int result = run(path,name);
            printf("result=%d\n",result);
            exit(result);
        });
        [NSApp run];
        return 1;
    }
}
