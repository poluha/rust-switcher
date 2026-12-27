// Exercise selection, direct edits and paste fallback with delayed callbacks.
// No events are posted to an app, and the pasteboard is private to this test.
#import "../native/Switcher.h"
#import "../native/Pasteboard.h"
#include <assert.h>

static NSRange selection, pending;
static NSUInteger readsBeforeReady, pastes, writes, readsBeforeWrite;
static NSString *pendingText;
static bool focused;
typedef enum { Direct, Delayed, Refuse, Ignore, Move, Changed, Timeout, Blur } Response;
static Response response;
static NSString *draft;
static NSPasteboard *privateBoard;

@interface TestBoard : NSObject
@end
@implementation TestBoard
+ (NSPasteboard *)generalPasteboard { return privateBoard; }
@end

static AXError setAttribute(AXUIElementRef element, CFStringRef name, CFTypeRef value) {
    (void)element;
    if (CFEqual(name, kAXSelectedTextAttribute)) {
        ++writes;
        switch (response) {
            case Direct:
                draft = [draft stringByReplacingCharactersInRange:selection withString:(__bridge NSString *)value];
                selection = NSMakeRange(NSMaxRange(selection), 0);
                return kAXErrorSuccess;
            case Delayed:
                pendingText = (__bridge NSString *)value;
                readsBeforeWrite = 3;
                return kAXErrorSuccess;
            case Ignore: return kAXErrorSuccess;
            case Move: selection = NSMakeRange(0, 0); break;
            case Changed: draft = @"тест другое"; break;
            case Timeout: return kAXErrorCannotComplete;
            case Blur: focused = false; break;
            case Refuse: break;
        }
        return kAXErrorAttributeUnsupported;
    }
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
+ (instancetype)testFieldWithSetter:(bool)available {
    RSField *field = [self new];
    field->_canSetText = available;
    field->_canSelect = true;
    field->_pid = getpid();
    return field;
}
@end

@interface Chat : RSField
@end
@implementation Chat
- (bool)isCurrent { return focused; }
- (bool)selection:(NSRange *)range {
    if (readsBeforeReady && --readsBeforeReady == 0) selection = pending;
    *range = selection;
    return true;
}
- (NSString *)read:(NSRange)range {
    if (readsBeforeWrite && --readsBeforeWrite == 0) {
        draft = [draft stringByReplacingCharactersInRange:selection withString:pendingText];
        selection = NSMakeRange(NSMaxRange(selection), 0);
    }
    return [draft substringWithRange:range];
}
@end

int main(void) {
    @autoreleasepool {
        privateBoard = [NSPasteboard pasteboardWithUniqueName];
        [privateBoard clearContents];
        [privateBoard setString:@"prior value" forType:NSPasteboardTypeString];
        focused = true;
        Chat *editor = [Chat testFieldWithSetter:false];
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
        draft = @"тест Руддщ цщкдв ещё";
        selection = NSMakeRange(5, 11);
        assert([[editor readForEdit:selection] isEqual:@"Руддщ цщкдв"]);
        assert([editor replace:@"Hello world"]);
        assert([draft isEqual:@"тест Hello world ещё"]);
        assert(pastes == 2);
        assert([[privateBoard stringForType:NSPasteboardTypeString] isEqual:@"prior value"]);
        assert(writes == 0);
        editor = [Chat testFieldWithSetter:true];
        for (Response mode = Direct; mode <= Blur; ++mode) {
            response = mode;
            focused = true;
            writes = pastes = 0;
            draft = @"тест Ghbdtn";
            selection = word;
            NSInteger before = privateBoard.changeCount;
            assert([[editor readForEdit:word] isEqual:@"Ghbdtn"]);
            bool applied = [editor replace:@"Привет"];
            bool viaPaste = mode == Ignore || mode == Refuse;
            assert(applied == (mode == Direct || mode == Delayed || viaPaste));
            assert(writes == 1 && pastes == (viaPaste ? 1 : 0));
            if (applied) assert([draft isEqual:@"тест Привет"]);
            if (!viaPaste) assert(privateBoard.changeCount == before);
            assert([[privateBoard stringForType:NSPasteboardTypeString] isEqual:@"prior value"]);
        }
        [privateBoard releaseGlobally];
        puts("Web editor adapter tests passed");
    }
}
