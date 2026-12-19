#import <AVFoundation/AVFoundation.h>
#import <Security/Security.h>
#import "field.h"
#import "audio.h"

extern bool dv_valid(const char *, const char *, const char *);
extern void *dv_begin(const char *, const char *, const char *, bool, int, int, int);
extern void dv_control(void *, bool);
extern void dv_release(void *);

static NSDictionary *keyQuery(void) {
    return @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
             (__bridge id)kSecAttrService: @"org.wooc.DesktopVoice",
             (__bridge id)kSecAttrAccount: @"openai-live-key"};
}

static NSString *readKey(void) {
    NSMutableDictionary *query = keyQuery().mutableCopy;
    query[(__bridge id)kSecReturnData] = @YES;
    CFTypeRef data = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &data)) return nil;
    return [[NSString alloc] initWithData:CFBridgingRelease(data) encoding:NSUTF8StringEncoding];
}

static BOOL saveKey(NSString *key) {
    NSDictionary *values = @{(__bridge id)kSecValueData: [key dataUsingEncoding:NSUTF8StringEncoding]};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)keyQuery(), (__bridge CFDictionaryRef)values);
    if (status != errSecItemNotFound) return status == errSecSuccess;
    NSMutableDictionary *query = keyQuery().mutableCopy;
    [query addEntriesFromDictionary:values];
    return SecItemAdd((__bridge CFDictionaryRef)query, NULL) == errSecSuccess;
}

typedef NS_ENUM(NSInteger, Phase) { Idle, Connecting, Listening, Finishing, Cancelling };

@interface Voice : NSView <NSApplicationDelegate>
@property(strong) NSStatusItem *item;
@property(strong) NSPanel *panel, *hint;
@property(strong) Field *field;
@property(strong) NSTimer *hideTimer;
@property Phase phase;
@property void *handle;
@property NSPoint down, origin;
@property BOOL dragged;
@property int level;
- (void)show:(NSString *)message;
@end

static Voice *voice;

static NSInteger replyPercent(NSUserDefaults *prefs) {
    return [prefs objectForKey:@"replyPercent"] ? [prefs integerForKey:@"replyPercent"] :
        50 * [prefs integerForKey:@"speechEagerness"];
}

// The worker waits for the main queue, never the other way around.
bool dv_current(void) {
    __block bool ok = false;
    dispatch_sync(dispatch_get_main_queue(), ^{
        Field *field = voice.field;
        ok = voice.phase != Cancelling && field &&
            [field matches:NSMakeRange(NSMaxRange(field.owned), 0)];
    });
    return ok;
}

bool dv_replace(const char *text) {
    __block bool ok = false;
    dispatch_sync(dispatch_get_main_queue(), ^{
        if (voice.phase == Listening || voice.phase == Finishing)
            ok = [voice.field replace:[NSString stringWithUTF8String:text]];
    });
    return ok;
}

void dv_event(int kind, int level, const char *text) {
    @autoreleasepool {
        NSString *message = [NSString stringWithUTF8String:text];
        dispatch_async(dispatch_get_main_queue(), ^{
            switch (kind) {
                case 1:
                    if (voice.phase == Connecting) {
                        voice.phase = Listening;
                        [voice show:@"可以说话了"];
                    }
                    break;
                case 2: voice.level = level; break;
                case 3: if (voice.phase != Cancelling) [voice show:message]; break;
                case 4:
                    dv_release(voice.handle);
                    voice.handle = NULL;
                    voice.field = nil;
                    [voice show:voice.phase == Cancelling ? @"已取消" : message];
                    voice.phase = Idle;
                    voice.level = 0;
                    break;
            }
            voice.needsDisplay = YES;
        });
    }
}

static NSPanel *floating(NSRect frame) {
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    panel.level = NSFloatingWindowLevel;
    panel.hidesOnDeactivate = NO;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                               NSWindowCollectionBehaviorFullScreenAuxiliary;
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    return panel;
}

@implementation Voice
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSMenu *main = [NSMenu new];
    NSMenu *edit = [[NSMenu alloc] initWithTitle:@"编辑"];
    [main addItemWithTitle:@"编辑" action:NULL keyEquivalent:@""].submenu = edit;
    [edit addItemWithTitle:@"剪切" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"复制" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"粘贴" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"];
    NSApp.mainMenu = main;
    [NSUserDefaults.standardUserDefaults registerDefaults:
        @{@"model": @"gpt-live-1.2", @"editor": @"gpt-6-luna", @"playReplies": @YES,
          @"idleSecs": @12, @"limitSecs": @120}];
    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    _item.button.title = @"wooc";
    self.menu = [NSMenu new];
    for (NSArray *entry in @[@[@"设置…", @"settings:"], @[@"恢复悬浮球位置", @"reset:"],
                              @[@"退出 wooc", @"quit:"]]) {
        NSMenuItem *item = [self.menu addItemWithTitle:entry[0]
            action:NSSelectorFromString(entry[1]) keyEquivalent:@""];
        item.target = self;
    }
    _item.menu = self.menu;
    _panel = floating(self.frame);
    _panel.contentView = self;
    [self reset:nil];
    [_panel setFrameUsingName:@"wooc.ball"];
    [_panel orderFrontRegardless];
    _hint = floating(NSMakeRect(0, 0, 280, 70));
    _hint.ignoresMouseEvents = YES;
}

- (void)reset:(id)sender {
    NSRect screen = NSScreen.mainScreen.visibleFrame;
    [_panel setFrameOrigin:NSMakePoint(NSMaxX(screen)-90, NSMinY(screen)+100)];
    if (sender) [_panel saveFrameUsingName:@"wooc.ball"];
}

- (void)quit:(id)sender {
    if (_handle) dv_control(_handle, false);
    [NSApp terminate:nil];
}

- (void)show:(NSString *)message {
    [_hideTimer invalidate];
    [_hint orderOut:nil];
    if (!message.length) return;
    NSTextField *label = [NSTextField wrappingLabelWithString:message];
    label.textColor = NSColor.whiteColor;
    label.font = [NSFont systemFontOfSize:14];
    CGFloat width = MIN(280, MAX(95, label.intrinsicContentSize.width + 26));
    CGFloat height = [label.cell cellSizeForBounds:NSMakeRect(0, 0, width-24, 500)].height + 20;
    NSRect b = _panel.frame, screen = _panel.screen.visibleFrame;
    CGFloat x = MIN(NSMaxX(screen)-width, MAX(NSMinX(screen), NSMidX(b)-width/2));
    CGFloat y = NSMaxY(b)+5;
    if (y+height > NSMaxY(screen)) y = NSMinY(b)-height-5;
    [_hint setFrame:NSMakeRect(x,y,width,height) display:NO];
    NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0,0,width,height)];
    box.wantsLayer = YES;
    box.layer.cornerRadius = 12;
    box.layer.backgroundColor = [NSColor colorWithWhite:0.12 alpha:0.96].CGColor;
    label.frame = NSInsetRect(box.bounds, 12, 10);
    [box addSubview:label];
    _hint.contentView = box;
    [_hint orderFrontRegardless];
    _hideTimer = [NSTimer scheduledTimerWithTimeInterval:6 repeats:NO block:^(NSTimer *timer) {
        [voice.hint orderOut:nil];
    }];
}

- (void)sliderChanged:(NSSlider *)slider {
    NSTextField *label = (NSTextField *)[slider.superview viewWithTag:slider.tag + 10];
    int n = slider.intValue;
    if (slider.tag == 1) {
        NSString *intent = n <= 33 ? @"听写优先" : n <= 66 ? @"结合上下文" : @"更快接话";
        label.stringValue = [NSString stringWithFormat:@"接话积极性：%d%% · %@", n, intent];
    } else {
        label.stringValue = [NSString stringWithFormat:@"%@ %d 秒", slider.tag == 2 ? @"停顿后自动结束：约" : @"每轮强制结束：", n];
    }
}

- (void)settings:(id)sender {
    if (_handle) { [self show:@"请先结束口述"]; return; }
    NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"wooc · 语音输入";
    alert.informativeText = @"音频和本轮文字将直接发送至 OpenAI，按量计费。";
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];
    [alert addButtonWithTitle:@"删除密钥"];
    NSView *form = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 360, 360)];
    NSInteger values[] = {replyPercent(prefs), [prefs integerForKey:@"idleSecs"], [prefs integerForKey:@"limitSecs"]};
    int mins[] = {0,5,30}, maxes[] = {100,60,180};
    for (int i = 0; i < 3; i++) {
        NSTextField *label = [NSTextField labelWithString:@""];
        label.tag = i+11;
        label.frame = NSMakeRect(0, 135-i*55, 360, 20);
        [form addSubview:label];
        NSSlider *slider = [NSSlider sliderWithValue:values[i] minValue:mins[i] maxValue:maxes[i]
                                              target:self action:@selector(sliderChanged:)];
        slider.frame = NSMakeRect(0, 110-i*55, 360, 24);
        slider.tag = i+1;
        slider.continuous = YES;
        [form addSubview:slider];
        [self sliderChanged:slider];
    }
    NSButton *play = [NSButton checkboxWithTitle:@"播放语音回复" target:nil action:NULL];
    play.state = [prefs boolForKey:@"playReplies"] ? NSControlStateValueOn : NSControlStateValueOff;
    play.frame = NSMakeRect(0, 165, 350, 25);
    [form addSubview:play];
    NSSecureTextField *key = [NSSecureTextField new];
    key.placeholderString = @"sk-…（留空保留钥匙串中的密钥）";
    NSTextField *model = [NSTextField textFieldWithString:[prefs stringForKey:@"model"]];
    NSTextField *editor = [NSTextField textFieldWithString:[prefs stringForKey:@"editor"]];
    NSArray *fields = @[key,model,editor];
    for (int i = 0; i < 3; i++) {
        NSTextField *label = [NSTextField labelWithString:@[@"OpenAI API Key", @"GPT Live 模型", @"编辑模型"][i]];
        label.frame = NSMakeRect(0, 340-i*55, 350, 20);
        NSTextField *field = fields[i];
        field.frame = NSMakeRect(0, 312-i*55, 360, 25);
        [form addSubview:label];
        [form addSubview:field];
    }
    alert.accessoryView = form;
    [NSApp activateIgnoringOtherApps:YES];
    NSModalResponse choice = [alert runModal];
    if (choice == NSAlertThirdButtonReturn) {
        OSStatus result = SecItemDelete((__bridge CFDictionaryRef)keyQuery());
        [self show:result && result != errSecItemNotFound ? @"无法删除密钥" : @"已删除密钥"];
    } else if (choice == NSAlertFirstButtonReturn) {
        NSString *fresh = [key.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *secret = fresh.length ? fresh : readKey();
        if (!secret || !dv_valid(secret.UTF8String, model.stringValue.UTF8String, editor.stringValue.UTF8String)) {
            [self show:@"密钥或模型 ID 无效"]; return;
        }
        if (fresh.length && !saveKey(fresh)) { [self show:@"无法写入钥匙串"]; return; }
        [prefs setObject:model.stringValue forKey:@"model"];
        [prefs setObject:editor.stringValue forKey:@"editor"];
        [prefs setBool:play.state == NSControlStateValueOn forKey:@"playReplies"];
        [prefs setInteger:((NSSlider *)[form viewWithTag:1]).intValue forKey:@"replyPercent"];
        [prefs setInteger:((NSSlider *)[form viewWithTag:2]).intValue forKey:@"idleSecs"];
        [prefs setInteger:((NSSlider *)[form viewWithTag:3]).intValue forKey:@"limitSecs"];
        [self show:@"已保存，请点进输入框"];
    }
}

- (void)toggle {
    if (_handle) {
        BOOL finish = _phase == Listening;
        _phase = finish ? Finishing : Cancelling;
        dv_control(_handle, finish);
        [self show:finish ? @"等待最后一句，再点取消" : @"正在取消"];
        self.needsDisplay = YES;
        return;
    }
    NSString *key = readKey();
    NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
    NSString *model = [prefs stringForKey:@"model"], *editor = [prefs stringForKey:@"editor"];
    if (!key || !dv_valid(key.UTF8String, model.UTF8String, editor.UTF8String)) {
        [self settings:nil]; return;
    }
    if (!AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge id)kAXTrustedCheckOptionPrompt:@YES})) {
        [self show:@"请在系统设置 → 隐私与安全性 → 辅助功能中允许 wooc"]; return;
    }
    AVAuthorizationStatus permission = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
    if (permission == AVAuthorizationStatusNotDetermined) {
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL ok) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [voice show:ok ? @"请重新点进输入框后开始" : @"请在系统设置中允许麦克风"];
            });
        }];
        return;
    }
    if (permission != AVAuthorizationStatusAuthorized) {
        [self show:@"请在系统设置中允许麦克风"]; return;
    }
    _field = [Field new];
    if (!_field) { [self show:@"请点进支持的可写输入框，取消选区"]; return; }
    _phase = Connecting;
    _handle = dv_begin(key.UTF8String, model.UTF8String, editor.UTF8String, [prefs boolForKey:@"playReplies"],
                       (int)replyPercent(prefs), (int)[prefs integerForKey:@"idleSecs"],
                       (int)[prefs integerForKey:@"limitSecs"]);
    [self show:@"连接中，再点取消"];
    self.needsDisplay = YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)mouseDown:(NSEvent *)event {
    _down = NSEvent.mouseLocation;
    _origin = self.window.frame.origin;
    _dragged = NO;
}
- (void)mouseDragged:(NSEvent *)event {
    NSPoint p = NSEvent.mouseLocation;
    CGFloat dx = p.x-_down.x, dy = p.y-_down.y;
    if (!_dragged && hypot(dx,dy) < 4) return;
    _dragged = YES;
    [_hint orderOut:nil];
    [self.window setFrameOrigin:NSMakePoint(_origin.x+dx, _origin.y+dy)];
}
- (void)mouseUp:(NSEvent *)event {
    if (_dragged) [self.window saveFrameUsingName:@"wooc.ball"];
    else [self toggle];
}
- (void)drawRect:(NSRect)rect {
    NSBezierPath *circle = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(self.bounds, 2, 2)];
    BOOL listening = _phase == Listening;
    [(listening ? [NSColor colorWithRed:0.05 green:0.50 blue:0.32 alpha:1] :
                  [NSColor colorWithWhite:0.09 alpha:0.96]) setFill];
    [circle fill];
    [(listening ? NSColor.systemGreenColor :
      _phase == Idle ? NSColor.darkGrayColor : NSColor.systemOrangeColor) setStroke];
    circle.lineWidth = 2;
    [circle stroke];
    if (!listening) {
        NSString *name = _phase == Idle ? @"mic.slash.fill" : @"ellipsis";
        NSImage *icon = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
        NSImageSymbolConfiguration *color = [NSImageSymbolConfiguration configurationWithPaletteColors:
            @[_phase == Idle ? NSColor.whiteColor : NSColor.systemYellowColor]];
        [[icon imageWithSymbolConfiguration:color] drawInRect:NSMakeRect(15, 15, 24, 24)];
        return;
    }
    [NSColor.whiteColor setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(24.5, 44, 5, 5)] fill];
    const CGFloat heights[] = {6, 14, 22, 12, 18, 10, 6};
    for (int i = 0; i < 7; i++) {
        CGFloat h = heights[i] * (0.35 + _level/100.0);
        [[NSColor colorWithHue:0.71-i*0.047 saturation:0.46 brightness:1 alpha:1] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(10+i*5, 27-h/2, 3.5,h)
                                         xRadius:2 yRadius:2] fill];
    }
}
@end

void dv_run(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        voice = [[Voice alloc] initWithFrame:NSMakeRect(0, 0, 54, 54)];
        NSApp.delegate = voice;
        [NSApp run];
    }
}
