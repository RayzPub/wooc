#define DV_FIELD_TEST
#import "../src/field.h"
#include <assert.h>

// Exercise the real replacement sequence without AX access, user input or a key.
@interface FakeField : Field
@property(copy) NSString *value;
@property NSRange caret;
@property BOOL movedDuringSelection;
@property BOOL autoformat;
@property int writes;
@property int staleReads;
@property BOOL lostFocus;
@end

@implementation FakeField
- (BOOL)matches:(NSRange)selection {
    if (_lostFocus) return NO;
    if (_staleReads > 0) { _staleReads--; return NO; }
    return NSEqualRanges(_caret, selection) && [_value isEqualToString:self.expected];
}
- (BOOL)stillFocused { return !_lostFocus; }
- (BOOL)typeChunk:(NSString *)text {
    if (![self matches:self.owned]) return NO;
    _staleReads = 1;
    return [self insert:text];
}
- (BOOL)selectOwned {
    _caret = _movedDuringSelection ? NSMakeRange(0, 0) : self.owned;
    return YES;
}
- (BOOL)insert:(NSString *)text {
    _writes++;
    self.value = [_value stringByReplacingCharactersInRange:_caret withString:text];
    if (_autoformat) self.value = [_value stringByAppendingString:@"!"];
    _caret = NSMakeRange(_caret.location + text.length, 0);
    return YES;
}
@end

int main(void) {
    @autoreleasepool {
        // Skip Field's production initializer, which binds the foreground app.
        FakeField *f = [[FakeField alloc] initWithSnapshot:@"前📝后" caret:3];
        f.value = f.expected;
        f.caret = f.owned;
        assert([f replace:@"周三👩‍💻"]);
        assert([f.value isEqualToString:@"前📝周三👩‍💻后"]);
        assert([f replace:@"周五"]);
        assert([f.value isEqualToString:@"前📝周五后"]);
        assert([f replace:@""]);
        assert([f.value isEqualToString:@"前📝后"]);
        assert([f replace:@"测试"]);
        f.caret = NSMakeRange(0, 0);
        assert(![f replace:@"错"]);
        f.caret = NSMakeRange(5, 0);
        f.movedDuringSelection = YES;
        assert(![f replace:@"错"]);
        assert(f.writes == 4);
        f.movedDuringSelection = NO;
        f.caret = NSMakeRange(5, 0);
        f.autoformat = YES;
        assert(![f replace:@"新"]);
        assert(f.writes == 5);

        FakeField *next = [[FakeField alloc] initWithSnapshot:@"前📝后" caret:3];
        next.value = next.expected;
        next.caret = next.owned;
        assert([next replace:@"周五"]);
        next.caret = NSMakeRange(3, 0);
        assert(![next beginNextRound]);
        next.caret = NSMakeRange(5, 0);
        next.value = @"前📝周六后";
        assert(![next beginNextRound]);
        next.value = next.expected;
        assert([next beginNextRound]);
        assert([next replace:@"上午"]);
        assert([next replace:@"下午"]);
        assert([next.value isEqualToString:@"前📝周五下午后"]);

        assert(chromium(@"com.google.Chrome") && chromium(@"com.microsoft.edgemac"));
        assert(!chromium(@"com.example.Chrome"));
        FakeField *web = [[FakeField alloc] initWithSnapshot:@"前后" caret:1];
        web.browser = YES;
        web.typeText = YES;
        web.value = web.expected;
        web.caret = web.owned;
        assert([web replace:@"1234567890123456789👩‍💻周三"]);
        assert(web.writes == 2);
        assert([web replace:@"1234567890123456789👩‍💻周三下午"]);
        assert(web.writes == 3);
        assert([web replace:@"周五"]);
        assert([web.value isEqualToString:@"前周五后"]);
        assert([web replace:@""]);
        assert([web.value isEqualToString:@"前后"]);
        assert(![web replace:@"不能\n发送"]);
        assert(![web replace:@"不能\u2028换行"]);
        assert(![web replace:@"不能\t跳转"]);
        web.lostFocus = YES;
        assert(![web replace:@"错"]);
        assert(web.writes == 5);
        web.lostFocus = NO;
        web.autoformat = YES;
        assert(![web replace:@"不要重试"]);
        assert(web.writes == 6);
    }
}
