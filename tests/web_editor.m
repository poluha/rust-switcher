// Exercise the Chromium adapter with delayed selection and paste callbacks.
// No events are posted to an app, and the pasteboard is private to this test.
#import "../native/Switcher.h"
#import "../native/Pasteboard.h"
#include <assert.h>

static NSRange selection, pending;
static NSUInteger readsBeforeReady, pastes;
static NSString *draft;
static NSPasteboard *privateBoard;

@interface TestBoard : NSObject
@end
@implementation TestBoard
+ (NSPasteboard *)generalPasteboard { return privateBoard; }
@end

static AXError setAttribute(AXUIElementRef element, CFStringRef name, CFTypeRef value) {
    (void)element;
    assert(CFEqual(name, kAXSelectedTextRangeAttribute));
    CFRange range;
    assert(AXValueGetValue(value, kAXValueCFRangeType, &range));
    pending = NSMakeRange(range.location, range.length);
    readsBeforeReady = 3;
    return kAXErrorSuccess;
}

static void receive(pid_t pid, CGEventRef event) {
    assert(pid == getpid());
    assert(CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode) == kVK_ANSI_V);
    assert(CGEventGetFlags(event) == kCGEventFlagMaskCommand);
    if (CGEventGetType(event) == kCGEventKeyDown) {
        ++pastes;
        NSString *pasted = [privateBoard stringForType:NSPasteboardTypeString];
        draft = [draft stringByReplacingCharactersInRange:selection withString:pasted];
        selection = NSMakeRange(selection.location + pasted.length, 0);
    }
}

#define AXUIElementSetAttributeValue setAttribute
#define CGEventPostToPid receive
#define NSPasteboard TestBoard
#import "../native/Field.m"
#undef AXUIElementSetAttributeValue
#undef CGEventPostToPid
#undef NSPasteboard

@implementation RSField (Fixture)
+ (instancetype)testField {
    RSField *field = [self new];
    field->_webEditor = true;
    field->_canSelect = true;
    field->_pid = getpid();
    return field;
}
@end

@interface Chat : RSField
@end
@implementation Chat
- (bool)isCurrent { return true; }
- (bool)selection:(NSRange *)range {
    if (readsBeforeReady && --readsBeforeReady == 0) selection = pending;
    *range = selection;
    return true;
}
- (NSString *)read:(NSRange)range { return [draft substringWithRange:range]; }
@end

int main(void) {
    @autoreleasepool {
        privateBoard = [NSPasteboard pasteboardWithUniqueName];
        [privateBoard clearContents];
        [privateBoard setString:@"prior value" forType:NSPasteboardTypeString];
        Chat *editor = [Chat testField];
        draft = @"тест Ghbdtn";
        selection = NSMakeRange(draft.length, 0);
        NSRange word = NSMakeRange(5, 6);
        assert([editor select:word]);
        assert(NSEqualRanges(selection, word));
        assert([[editor readForEdit:word] isEqual:@"Ghbdtn"]);
        assert([editor replace:@"Привет"]);
        assert([draft isEqual:@"тест Привет"]);
        assert(pastes == 1);
        assert([[privateBoard stringForType:NSPasteboardTypeString] isEqual:@"prior value"]);
        assert([editor select:word]);
        assert([[editor readForEdit:word] isEqual:@"Привет"]);
        draft = @"тест другое";
        assert(![editor replace:@"Ghbdtn"]);
        assert(pastes == 1);
        [privateBoard releaseGlobally];
        puts("Web editor adapter tests passed");
    }
}
