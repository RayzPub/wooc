#define DV_FIELD_TEST
#import "field.h"
#include <assert.h>

// Exercise the real replacement sequence without AX access, user input or a key.
@interface FakeField : Field
@property(copy) NSString *value;
@property NSRange caret;
@property BOOL movedDuringSelection;
@property BOOL autoformat;
@property int writes;
@end

@implementation FakeField
- (BOOL)matches:(NSRange)selection {
    return NSEqualRanges(_caret, selection) && [_value isEqualToString:self.expected];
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
    }
}
