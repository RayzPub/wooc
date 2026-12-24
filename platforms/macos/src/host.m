#import <AVFoundation/AVFoundation.h>
#import <Security/Security.h>
#import "field.h"
#import "audio.h"

extern bool dv_valid(const char *, const char *, const char *);
extern void *dv_begin(const char *, const char *, const char *, bool, int, int, int, const char *);
extern void *dv_memory_begin(const char *, const char *, const char *, bool, int, int);
extern char *dv_memory_display_filtered(const char *);
extern char *dv_memory_count(void);
extern void dv_rust_str_free(char *);
extern void dv_control(void *, bool);
extern void dv_release(void *);

static NSDictionary *keyQuery(void) {
    return @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
             (__bridge id)kSecAttrService: @"org.wooc.macos",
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

typedef NS_ENUM(NSInteger, Phase) { Idle, Connecting, Listening, Stopping, Finishing, Cancelling };

static BOOL canCheckInput(void) {
    // A global trust flag cannot establish access to a particular target.
    return (supportsScopedControl() || AXIsProcessTrusted()) &&
        [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] == AVAuthorizationStatusAuthorized;
}

@interface Voice : NSView <NSApplicationDelegate, NSMenuItemValidation, NSWindowDelegate> {
    int levels[7];
}
@property(strong) NSStatusItem *item;
@property(strong) NSPanel *panel, *hint;
@property(strong) Field *field;
@property(strong) NSTimer *hideTimer;
@property(strong) NSTimer *webTimer;
@property Phase phase;
@property void *handle;
@property(strong) NSWindow *memWindow;
@property(strong) NSTextField *memStatus;
@property(strong) NSTextField *memCount;
@property(strong) NSSegmentedControl *memFilter;
@property(strong) NSTextView *memText;
@property(strong) NSButton *memButton;
@property(strong) NSProgressIndicator *memLevel;
@property Phase memPhase;
@property void *memHandle;
@property NSPoint down, origin;
@property BOOL dragged, restart, requesting, promptedAX;
@property CGFloat anchor, expansion;
@property NSTimeInterval lastTick;
- (void)show:(NSString *)message;
- (void)toggle;
- (void)closeSession:(NSString *)message;
- (void)recordLevel:(int)level;
- (void)animateBall;
- (void)permissions:(id)sender;
- (void)memory:(id)sender;
- (void)loadMemoryFromDisk;
- (void)refreshMemoryDisplay:(NSString *)display count:(NSString *)count;
- (void)updateMemoryUI;
- (void)closeMemorySession:(NSString *)message;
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
                case 2: [voice recordLevel:level]; break;
                case 3: if (voice.phase == Listening) [voice show:message]; break;
                case 4: [voice closeSession:message]; break;
                case 5:
                    if (voice.phase == Listening || voice.phase == Stopping) {
                        voice.phase = Finishing;
                        if (!voice.restart) [voice show:@"处理最后一句，点击预约下一轮"];
                    }
                    break;
            }
            voice.needsDisplay = YES;
        });
    }
}

char *dv_clipboard(void) {
    __block char *copy = NULL;
    dispatch_sync(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            NSString *str = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
            if (str.length) {
                copy = strdup(str.UTF8String);
            }
        }
    });
    return copy;
}

void dv_free_str(char *ptr) {
    free(ptr);
}

void dv_memory_event(int kind, int level, const char *text, const char *display, const char *count) {
    (void)display;
    (void)count;
    @autoreleasepool {
        NSString *message = [NSString stringWithUTF8String:text ?: ""];
        dispatch_async(dispatch_get_main_queue(), ^{
            switch (kind) {
                case 1:
                    if (voice.memPhase == Connecting) {
                        voice.memPhase = Listening;
                        voice.memStatus.stringValue = @"请说话：新增、修改或删除词条与常用信息";
                        [voice updateMemoryUI];
                    }
                    break;
                case 2:
                    voice.memLevel.doubleValue = MIN(100.0, MAX(0.0, (double)level));
                    break;
                case 3:
                    if (message.length) voice.memStatus.stringValue = message;
                    break;
                case 4:
                    [voice closeMemorySession:message];
                    break;
                case 5:
                    if (voice.memPhase == Listening || voice.memPhase == Stopping) {
                        voice.memPhase = Finishing;
                        voice.memLevel.doubleValue = 0;
                        [voice updateMemoryUI];
                    }
                    break;
                case 6:
                    [voice loadMemoryFromDisk];
                    break;
            }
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
    _item.button.image = [NSImage imageWithSystemSymbolName:@"eyes" accessibilityDescription:@"wooc"];
    if (!_item.button.image) _item.button.title = @"wooc";
    _item.button.toolTip = @"wooc · 设置与退出";
    self.menu = [NSMenu new];
    for (NSArray *entry in @[@[@"设置…", @"settings:"], @[@"词库与常用信息…", @"memory:"],
                              @[@"检查权限…", @"permissions:"],
                              @[@"立即断开本轮", @"disconnect:"], @[@"恢复悬浮球位置", @"reset:"],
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
    [_panel setContentSize:NSMakeSize(50,50)];
    _anchor = NSMidX(_panel.frame);
    [_panel orderFrontRegardless];
    _hint = floating(NSMakeRect(0, 0, 280, 70));
    _hint.ignoresMouseEvents = YES;
    _lastTick = NSProcessInfo.processInfo.systemUptime;
    [NSTimer scheduledTimerWithTimeInterval:1.0/30 repeats:YES block:^(NSTimer *timer) {
        [voice animateBall];
    }];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(disconnect:))
        return (_handle || _memHandle || _webTimer) && _phase != Cancelling && _memPhase != Cancelling;
    if (item.action == @selector(settings:) || item.action == @selector(memory:) ||
        item.action == @selector(permissions:))
        return !_handle && !_memHandle && !_webTimer && !_requesting;
    return YES;
}

- (void)disconnect:(id)sender {
    if (_memHandle && _memPhase != Cancelling) {
        _memPhase = Cancelling;
        dv_control(_memHandle, false);
        _memStatus.stringValue = @"正在断开…";
        [self updateMemoryUI];
        return;
    }
    if (_webTimer) {
        [_webTimer invalidate];
        _webTimer = nil;
        _phase = Idle;
        [self show:@"已取消"];
        return;
    }
    if (!_handle || _phase == Cancelling) return;
    _restart = NO;
    _phase = Cancelling;
    dv_control(_handle, false);
    [self show:@"正在断开"];
}

- (void)reset:(id)sender {
    NSRect screen = NSScreen.mainScreen.visibleFrame;
    [_panel setFrameOrigin:NSMakePoint(NSMaxX(screen)-90, NSMinY(screen)+100)];
    _anchor = NSMidX(_panel.frame);
    if (sender) [_panel saveFrameUsingName:@"wooc.ball"];
}

- (void)quit:(id)sender {
    if (_handle) dv_control(_handle, false);
    if (_memHandle) dv_control(_memHandle, false);
    [NSApp terminate:nil];
}

- (void)loadMemoryFromDisk {
    NSInteger seg = _memFilter ? _memFilter.selectedSegment : 0;
    const char *filter = seg == 1 ? "terms" : seg == 2 ? "snippets" : "all";
    char *disp = dv_memory_display_filtered(filter);
    char *cnt = dv_memory_count();
    NSString *display = [NSString stringWithUTF8String:disp ?: ""];
    NSString *count = [NSString stringWithUTF8String:cnt ?: ""];
    dv_rust_str_free(disp);
    dv_rust_str_free(cnt);
    [self refreshMemoryDisplay:display count:count];
}

- (void)memoryFilterChanged:(id)sender {
    [self loadMemoryFromDisk];
}

- (void)refreshMemoryDisplay:(NSString *)display count:(NSString *)count {
    _memCount.stringValue = count ?: @"";
    _memText.string = display ?: @"";
}

- (void)updateMemoryUI {
    switch (_memPhase) {
        case Idle:
            _memButton.title = @"点击开始语音管理";
            _memLevel.doubleValue = 0;
            break;
        case Connecting:
            _memButton.title = @"连接中 · 点击取消";
            _memLevel.doubleValue = 0;
            break;
        case Listening:
            _memButton.title = @"聆听中 · 点击结束";
            break;
        case Stopping:
        case Finishing:
        case Cancelling:
            _memButton.title = @"处理中 · 点击取消";
            _memLevel.doubleValue = 0;
            break;
    }
}

- (void)ensureMemoryWindow {
    if (_memWindow) return;
    NSRect frame = NSMakeRect(0, 0, 440, 540);
    _memWindow = [[NSWindow alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
        backing:NSBackingStoreBuffered defer:NO];
    _memWindow.title = @"wooc · 词库与常用信息";
    _memWindow.releasedWhenClosed = NO;
    _memWindow.delegate = self;
    [_memWindow center];

    NSView *root = _memWindow.contentView;
    NSTextField *header = [NSTextField labelWithString:@"个人词库与常用信息"];
    header.font = [NSFont boldSystemFontOfSize:17];
    header.frame = NSMakeRect(20, 496, 240, 26);
    [root addSubview:header];

    _memCount = [NSTextField labelWithString:@""];
    _memCount.alignment = NSTextAlignmentRight;
    _memCount.textColor = NSColor.secondaryLabelColor;
    _memCount.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    _memCount.frame = NSMakeRect(260, 498, 160, 20);
    [root addSubview:_memCount];

    _memStatus = [NSTextField wrappingLabelWithString:@"点击下方按钮，直接语音增删改词条与常用信息"];
    _memStatus.font = [NSFont systemFontOfSize:13];
    _memStatus.textColor = NSColor.secondaryLabelColor;
    _memStatus.frame = NSMakeRect(20, 452, 400, 38);
    [root addSubview:_memStatus];

    _memFilter = [NSSegmentedControl segmentedControlWithLabels:@[@"全部", @"专名", @"常用信息"]
                                                   trackingMode:NSSegmentSwitchTrackingSelectOne
                                                         target:self
                                                         action:@selector(memoryFilterChanged:)];
    _memFilter.selectedSegment = 0;
    _memFilter.frame = NSMakeRect(20, 420, 400, 26);
    [root addSubview:_memFilter];

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 114, 400, 298)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    _memText = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 384, 294)];
    _memText.editable = NO;
    _memText.selectable = YES;
    _memText.font = [NSFont systemFontOfSize:13.5];
    _memText.textContainerInset = NSMakeSize(10, 10);
    _memText.autoresizingMask = NSViewWidthSizable;
    scroll.documentView = _memText;
    [root addSubview:scroll];

    _memLevel = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(20, 92, 400, 12)];
    _memLevel.indeterminate = NO;
    _memLevel.minValue = 0;
    _memLevel.maxValue = 100;
    _memLevel.doubleValue = 0;
    [root addSubview:_memLevel];

    _memButton = [NSButton buttonWithTitle:@"点击开始语音管理" target:self action:@selector(toggleMemoryVoice:)];
    _memButton.bezelStyle = NSBezelStyleRounded;
    _memButton.controlSize = NSControlSizeLarge;
    _memButton.frame = NSMakeRect(20, 46, 400, 38);
    [root addSubview:_memButton];

    NSTextField *foot = [NSTextField labelWithString:@"纯语音管理 · 可说「把剪贴板存为…」· 请勿保存密码或密钥"];
    foot.alignment = NSTextAlignmentCenter;
    foot.font = [NSFont systemFontOfSize:11.5];
    foot.textColor = NSColor.tertiaryLabelColor;
    foot.frame = NSMakeRect(20, 16, 400, 20);
    [root addSubview:foot];
}

- (void)memory:(id)sender {
    if (_handle || _webTimer) { [self show:@"请先结束口述"]; return; }
    [self ensureMemoryWindow];
    [self loadMemoryFromDisk];
    if (!_memHandle) {
        _memStatus.stringValue = @"点击下方按钮，直接语音增删改词条与常用信息";
        _memPhase = Idle;
        [self updateMemoryUI];
    }
    [NSApp activateIgnoringOtherApps:YES];
    [_memWindow makeKeyAndOrderFront:nil];
}

- (void)toggleMemoryVoice:(id)sender {
    if (_requesting) return;
    if (_memHandle) {
        if (_memPhase == Listening) {
            _memPhase = Stopping;
            dv_control(_memHandle, true);
            _memStatus.stringValue = @"正在整理并保存…";
            [self updateMemoryUI];
        } else if (_memPhase != Cancelling) {
            _memPhase = Cancelling;
            dv_control(_memHandle, false);
            _memStatus.stringValue = @"正在取消…";
            [self updateMemoryUI];
        }
        return;
    }
    if (_handle || _webTimer) {
        _memStatus.stringValue = @"请先结束当前口述会话";
        return;
    }
    NSString *key = readKey();
    NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
    NSString *model = [prefs stringForKey:@"model"], *editor = [prefs stringForKey:@"editor"];
    if (!key || !dv_valid(key.UTF8String, model.UTF8String, editor.UTF8String)) {
        [self settings:nil];
        return;
    }
    AVAuthorizationStatus mic = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
    if (mic != AVAuthorizationStatusAuthorized) {
        [self permissions:nil];
        return;
    }
    _memPhase = Connecting;
    _memStatus.stringValue = @"正在连接语音管家…";
    _memHandle = dv_memory_begin(key.UTF8String, model.UTF8String, editor.UTF8String,
                                 [prefs boolForKey:@"playReplies"],
                                 (int)[prefs integerForKey:@"idleSecs"],
                                 (int)[prefs integerForKey:@"limitSecs"]);
    [self updateMemoryUI];
}

- (void)closeMemorySession:(NSString *)message {
    BOOL cancelled = _memPhase == Cancelling;
    if (_memHandle) {
        dv_release(_memHandle);
        _memHandle = NULL;
    }
    _memPhase = Idle;
    [self loadMemoryFromDisk];
    _memStatus.stringValue = cancelled ? @"已取消语音管理" : (message.length ? message : @"已结束语音管理");
    [self updateMemoryUI];
}

- (void)windowWillClose:(NSNotification *)notification {
    if (notification.object == _memWindow && _memHandle && _memPhase != Cancelling) {
        _memPhase = Cancelling;
        dv_control(_memHandle, false);
    }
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
    if (_restart) return;
    _hideTimer = [NSTimer scheduledTimerWithTimeInterval:_phase == Listening ? 12 : 6 repeats:NO block:^(NSTimer *timer) {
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
    NSButton *play = [NSButton checkboxWithTitle:@"播放 Live 语音回复" target:nil action:NULL];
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
        if (!canCheckInput() || supportsScopedControl()) [self permissions:nil];
        else [self show:@"已保存，请点进输入框"];
    }
}

- (void)permissions:(id)sender {
    if (_handle || _requesting) return;
    [self show:nil];
    BOOL scoped = supportsScopedControl();
    BOOL needsGlobal = !scoped && !AXIsProcessTrusted();
    AVAuthorizationStatus mic = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
    BOOL ask = mic == AVAuthorizationStatusNotDetermined;
    BOOL restricted = mic == AVAuthorizationStatusRestricted;
    BOOL allowed = mic == AVAuthorizationStatusAuthorized;
    NSInteger major = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
    NSString *privacy = major >= 27 ? @"系统设置 → 隐私与安全" :
        major >= 13 ? @"系统设置 → 隐私与安全性" : @"系统偏好设置 → 安全性与隐私 → 隐私";
    NSString *ax = scoped ? @"系统与 App 保护覆盖" : major >= 27 ? @"设备控制和数据访问" : @"辅助功能";
    NSString *status = allowed ? @"已允许" : ask ? @"尚未请求" : restricted ? @"受限制" : @"未允许";
    NSAlert *alert = [NSAlert new];
    alert.messageText = !scoped && !needsGlobal && allowed ? @"wooc 已获得所需权限" : @"设置 wooc 的口述权限";
    NSString *steps;
    if (needsGlobal) {
        steps = [NSString stringWithFormat:@"wooc 需要读取当前输入框以校验光标，并写入本轮文字。原有正文只在本机校验。\n\n在「%@ → %@」打开 wooc。列表中没有时，点「+」添加当前 wooc.app。更新后仍无效，请移除旧条目再添加。", privacy, ax];
        [alert addButtonWithTitle:_promptedAX ? @"打开系统设置" : @"请求访问权限"];
    } else if (ask) {
        steps = @"点击下方按钮，在系统提示中允许麦克风访问。开始口述后，语音和本轮文字会发送至 OpenAI。授权不会自动开始录音。";
        [alert addButtonWithTitle:@"请求麦克风权限"];
    } else if (restricted) {
        steps = @"系统限制了麦克风访问。请检查「屏幕使用时间」中的隐私限制，或联系设备管理员。";
    } else if (!allowed) {
        steps = [NSString stringWithFormat:@"在「%@ → 麦克风」打开 wooc。如系统提示重新打开 App，请退出后重新启动。", privacy];
        [alert addButtonWithTitle:@"打开麦克风设置"];
    } else {
        steps = @"请重新点进目标输入框，取消选区，再点悬浮球开始口述。";
    }
    if (scoped) {
        steps = [steps stringByAppendingFormat:@"\n\nwooc 需要校验光标并写入本轮文字。请在「%@ → %@」点「+」添加 wooc，选「选取 App」，仅选要听写的 App（如「文本编辑」），可选「先询问」。无需选择「绕过系统保护」。", privacy, ax];
    }
    alert.informativeText = [NSString stringWithFormat:@"%@：%@　麦克风：%@\n\n%@%@", ax,
        scoped ? @"开始时按 App 检查" : needsGlobal ? @"未允许" : @"已允许", status, steps,
        needsGlobal || (!allowed && !restricted && !ask) ? @"\n\n完成后，在菜单栏小眼睛中选择「检查权限…」。" : @""];
    NSInteger appButton = NSAlertFirstButtonReturn + alert.buttons.count;
    if (scoped) [alert addButtonWithTitle:@"打开隐私设置"];
    BOOL action = alert.buttons.count > 0;
    [alert addButtonWithTitle:action ? @"稍后" : @"好"];
    [NSApp activateIgnoringOtherApps:YES];
    NSModalResponse choice = [alert runModal];
    BOOL openApps = scoped && choice == appButton;
    if (!openApps && (choice != NSAlertFirstButtonReturn || !action)) return;
    if (needsGlobal && !_promptedAX) {
        _promptedAX = YES;
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge id)kAXTrustedCheckOptionPrompt:@YES});
        [self show:@"请在系统提示中打开设置。没有提示时，可再次选择「检查权限…」。"];
        return;
    }
    if (!openApps && !needsGlobal && ask) {
        _requesting = YES;
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL ok) {
            dispatch_async(dispatch_get_main_queue(), ^{
                voice.requesting = NO;
                [voice permissions:nil];
            });
        }];
        return;
    }
    NSString *pane = openApps ? @"Privacy" : needsGlobal ? @"Privacy_Accessibility" : @"Privacy_Microphone";
    NSURL *url = [NSURL URLWithString:[@"x-apple.systempreferences:com.apple.preference.security?" stringByAppendingString:pane]];
    if (![NSWorkspace.sharedWorkspace openURL:url])
        [self show:[NSString stringWithFormat:@"请手动打开 %@ → %@", privacy, openApps || needsGlobal ? ax : @"麦克风"]];
}

- (void)connectField:(Field *)field key:(NSString *)key {
    NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    NSString *appHint = [NSString stringWithFormat:@"%@ %@",
        front.bundleIdentifier ?: @"", front.localizedName ?: @""];
    _field = field;
    memset(levels, 0, sizeof levels);
    _phase = Connecting;
    _handle = dv_begin(key.UTF8String, [prefs stringForKey:@"model"].UTF8String,
                       [prefs stringForKey:@"editor"].UTF8String, [prefs boolForKey:@"playReplies"],
                       (int)replyPercent(prefs), (int)[prefs integerForKey:@"idleSecs"],
                       (int)[prefs integerForKey:@"limitSecs"], appHint.UTF8String);
    [self show:@"连接中，再点取消"];
    self.needsDisplay = YES;
}

- (void)waitForBrowser:(NSRunningApplication *)app key:(NSString *)key {
    AXUIElementRef root = AXUIElementCreateApplication(app.processIdentifier);
    if (!root) { [self show:@"无法确认浏览器窗口"]; return; }
    id browser = CFBridgingRelease(root);
    id window = attribute(root, kAXFocusedWindowAttribute);
    BOOL chrome = chromium(app.bundleIdentifier);
    if (chrome) requestWebTree(app);
    _phase = Connecting;
    [self show:@"正在识别网页输入框，再点取消"];
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + (chrome ? 2.6 : 0.5);
    _webTimer = [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
        BOOL same = !app.terminated && [app isEqual:NSWorkspace.sharedWorkspace.frontmostApplication];
        if (same && window)
            same = [window isEqual:attribute((__bridge AXUIElementRef)browser, kAXFocusedWindowAttribute)];
        Field *field = same ? [Field new] : nil;
        if (same && !field && NSProcessInfo.processInfo.systemUptime < deadline &&
            webTreePending(app.processIdentifier)) return;
        [timer invalidate];
        voice.webTimer = nil;
        voice.phase = Idle;
        if (field && field.pid == app.processIdentifier && canCheckInput())
            [voice connectField:field key:key];
        else [voice show:same ? @"无法确认网页输入框。请检查浏览器授权、只读状态和选区。" : @"前台应用已变化，已取消"];
    }];
}

- (void)startWithPrevious:(Field *)previous {
    NSString *key = readKey();
    NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
    NSString *model = [prefs stringForKey:@"model"], *editor = [prefs stringForKey:@"editor"];
    if (!key || !dv_valid(key.UTF8String, model.UTF8String, editor.UTF8String)) {
        [self settings:nil]; return;
    }
    if (!canCheckInput()) { [self permissions:nil]; return; }
    if (previous) {
        if (![previous beginNextRound]) { [self show:@"输入位置已变化，未重新开启"]; return; }
        _field = previous;
    } else {
        NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
        _field = [Field new];
        if (!_field && (chromium(app.bundleIdentifier) || [app.bundleIdentifier isEqual:@"com.apple.Safari"]) &&
            [app isEqual:NSWorkspace.sharedWorkspace.frontmostApplication] &&
            webTreePending(app.processIdentifier)) {
            [self waitForBrowser:app key:key];
            return;
        }
    }
    if (!_field) {
        [self show:supportsScopedControl() ?
            @"无法确认输入位置。请在「检查权限…」确认目标 App 已获授权，再点进可写输入框并取消选区。" :
            @"请点进支持的可写输入框，取消选区"];
        return;
    }
    [self connectField:_field key:key];
}

- (void)closeSession:(NSString *)message {
    BOOL cancelled = _phase == Cancelling;
    Field *previous = _restart && !cancelled && !message.length ? _field : nil;
    dv_release(_handle);
    _handle = NULL;
    _field = nil;
    _restart = NO;
    _phase = Idle;
    if (previous) [self startWithPrevious:previous];
    else [self show:cancelled ? @"已断开" : message];
}

- (void)toggle {
    if (_requesting || _memHandle) return;
    switch (_phase) {
        case Idle: [self startWithPrevious:nil]; break;
        case Connecting: [self disconnect:nil]; break;
        case Listening:
            _phase = Stopping;
            dv_control(_handle, true);
            [self show:@"正在停止录音"];
            break;
        case Stopping: case Finishing:
            _restart = !_restart;
            [self show:_restart ? @"处理后开启，点击取消预约" : @"已取消预约"];
            break;
        case Cancelling: break;
    }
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
    _anchor = NSMidX(self.window.frame);
}
- (void)mouseUp:(NSEvent *)event {
    if (_dragged) [self.window saveFrameUsingName:@"wooc.ball"];
    else [self toggle];
}
- (void)recordLevel:(int)level {
    memmove(levels, levels+1, sizeof levels - sizeof levels[0]);
    levels[6] = level;
}

- (void)animateBall {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    BOOL open = _phase == Listening || _phase == Stopping;
    CGFloat step = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? 1 : (now-_lastTick)/0.22;
    double cycle = fmod(now,6);
    BOOL resting = (cycle < 1.5 || (cycle > 4.1 && cycle < 4.45) || cycle > 4.85);
    BOOL skip = _phase == Idle && _expansion == 0 && resting && now-_lastTick < 0.25;
    if (skip) return;
    _lastTick = now;
    _expansion = fmin(1, fmax(0, _expansion + (open ? step : -step)));
    CGFloat width = 50 + round(94*_expansion*_expansion*(3-2*_expansion));
    NSRect frame = _panel.frame;
    if (width != frame.size.width) {
        NSRect screen = (_panel.screen ?: NSScreen.mainScreen).visibleFrame;
        frame.size.width = width;
        frame.origin.x = fmin(NSMaxX(screen)-width, fmax(NSMinX(screen),_anchor-width/2));
        [_panel setFrame:frame display:NO];
    }
    self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)rect {
    NSRectFillUsingOperation(self.bounds, NSCompositingOperationClear);
    CGFloat w = NSWidth(self.bounds), cx = w/2;
    BOOL open = _phase == Listening || _phase == Stopping;
    double t = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? 0 : fmod(_lastTick,600);
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,2,2) xRadius:23 yRadius:23];
    [(open ? [NSColor colorWithSRGBRed:0.937 green:0.949 blue:0.969 alpha:1] :
             [NSColor colorWithSRGBRed:0.145 green:0.157 blue:0.192 alpha:1]) setFill];
    [body fill];
    [[NSColor colorWithWhite:0.58 alpha:0.6] setStroke];
    [body stroke];
    if (!open) {
        if (_phase != Idle) {
            NSBezierPath *ring = [NSBezierPath bezierPath];
            [ring appendBezierPathWithArcWithCenter:NSMakePoint(cx,25) radius:23
                startAngle:-300*t endAngle:235-300*t];
            ring.lineWidth = 3;
            ring.lineCapStyle = NSLineCapStyleRound;
            [(_phase == Connecting ? NSColor.lightGrayColor : NSColor.systemTealColor) setStroke];
            [ring stroke];
        }
        CGFloat glance = _phase == Idle ? pow(fmax(0,cos((fmod(t,6)-2.8)*1.3)),4) : 0;
        CGFloat dx = glance*(fmod(t,12)<6 ? 3.5 : -3.5);
        CGFloat h = _phase == Idle ? fmin(13, 2+85*fabs(fmod(t,6)-4.65)) : 13;
        [NSColor.whiteColor setFill];
        for (int i=-1;i<=1;i+=2)
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx+dx+i*6-3,25-h/2,h<6 ? 7 : 6,h)
                                              xRadius:3 yRadius:3] fill];
        return;
    }
    CGFloat sum = 0;
    for (int i=0;i<7;i++) sum += levels[i];
    CGFloat intensity = sqrt(fmax(0,(sum/7-2)/98));
    for (int layer=0;layer<3;layer++) {
        NSBezierPath *wave = [NSBezierPath bezierPath];
        for (int x=0;x<=120;x++) {
            double u=x/120.0, pos=u*6;
            int i=MIN(5,(int)pos);
            double level=levels[i]+(levels[i+1]-levels[i])*(pos-i);
            double v=sqrt(fmax(0,(level-2)/98));
            double phase=2*M_PI*(u*(2.1+layer*0.32)-t*(0.55+layer*0.15))+layer*2;
            double y=pow(sin(M_PI*u),2)*((5+sin(M_PI*t/2)+v*9)*sin(phase)+v*3*sin(phase*2.7));
            NSPoint p=NSMakePoint(11+(w-22)*u,25-y);
            if (x) [wave lineToPoint:p]; else [wave moveToPoint:p];
        }
        wave.lineWidth=1.6+intensity;
        [[NSColor colorWithHue:0.75-layer*0.13 saturation:0.54+0.4*intensity brightness:0.84 alpha:0.8] setStroke];
        [wave stroke];
    }
}
@end

void dv_run(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        voice = [[Voice alloc] initWithFrame:NSMakeRect(0, 0, 50, 50)];
        NSApp.delegate = voice;
        [NSApp run];
    }
}
