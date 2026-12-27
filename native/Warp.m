#import "Switcher.h"
#import "Pasteboard.h"

// Warp's custom host view returns (0,0) for selectedRange. Its Edit menu
// enables Cut only in editor contexts. Never invoke Cut: with no active
// selection it can delete a character. Never read AXValue (scrollback).
static id menuValue(id element, CFStringRef attribute) {
    if (!element) return nil;
    CFTypeRef value = NULL;
    AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element, attribute, &value);
    return CFBridgingRelease(value);
}

static NSArray *children(id node) {
    id items = menuValue(node, kAXChildrenAttribute);
    return [items isKindOfClass:NSArray.class] ? items : nil;
}

static id named(NSArray *items, NSString *name) {
    for (id item in items) {
        id title = menuValue(item, kAXTitleAttribute);
        if ([title isKindOfClass:NSString.class] &&
            [title caseInsensitiveCompare:name] == NSOrderedSame) return item;
    }
    return nil;
}

static NSArray *submenu(NSArray *menus, NSString *name) {
    return children(children(named(menus, name)).firstObject);
}

// Require both an active editor and no selected output block. Unknown
// versions or incomplete menu metadata must fail closed, before Copy.
static NSArray *editorActions(pid_t pid, int *issue) {
    *issue = -4;
    id app = CFBridgingRelease(AXUIElementCreateApplication(pid));
    if (!app) return nil;
    AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)app, 0.1);
    NSArray *menus = children(menuValue(app, kAXMenuBarAttribute));
    NSArray *edit = submenu(menus, @"Edit");
    id cut = named(edit, @"Cut");
    id copy = named(edit, @"Copy");
    id paste = named(edit, @"Paste");
    if (!cut || !copy || !paste) return nil;
    *issue = -2;
    if (![menuValue(cut, kAXEnabledAttribute) isEqual:@YES] ||
        ![menuValue(copy, kAXEnabledAttribute) isEqual:@YES]) return nil;
    NSArray *blocks = submenu(menus, @"Blocks");
    id output = named(blocks, @"Copy command output");
    if (![menuValue(output, kAXEnabledAttribute) isEqual:@NO]) {
        if (!output) *issue = -5;
        return nil;
    }
    return @[copy, paste];
}

static BOOL pressItem(id item) {
    return AXUIElementPerformAction((__bridge AXUIElementRef)item, kAXPressAction) == kAXErrorSuccess;
}

static uint64_t activity(void) {
    return (uint64_t)CGEventSourceCounterForEventType(kCGEventSourceStateCombinedSessionState, kCGEventKeyDown)
        + CGEventSourceCounterForEventType(kCGEventSourceStateCombinedSessionState, kCGEventLeftMouseDown)
        + CGEventSourceCounterForEventType(kCGEventSourceStateCombinedSessionState, kCGEventRightMouseDown)
        + CGEventSourceCounterForEventType(kCGEventSourceStateCombinedSessionState, kCGEventLeftMouseDragged);
}

static BOOL current(pid_t pid, NSArray *context, uint64_t initial) {
    return rs_terminal_active(pid) && [context isEqual:rs_terminal_focus(pid, NO)] &&
        initial == activity();
}

// Warp leaves the caret after the pasted phrase. Select by visible characters,
// not UTF-16 units. Copy below must confirm an exact match before another paste.
static BOOL selectPrevious(pid_t pid, NSArray *context, NSString *phrase) {
    CGEventRef down = CGEventCreateKeyboardEvent(NULL, kVK_LeftArrow, true);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL, kVK_LeftArrow, false);
    @try {
        if (!down || !up) return NO;
        for (int i = 0; i < 2; ++i) {
            CGEventRef event = i ? up : down;
            CGEventSetFlags(event, kCGEventFlagMaskShift | kCGEventFlagMaskNumericPad |
                                   kCGEventFlagMaskSecondaryFn);
            CGEventSetIntegerValueField(event, kCGEventSourceUserData, ReplayTag);
        }
        NSUInteger steps = 0;
        for (NSUInteger pos = 0; pos < phrase.length;) {
            if (!rs_terminal_active(pid)) return NO;
            if (steps && steps % 32 == 0) {
                usleep(3000);
                if (![context isEqual:rs_terminal_focus(pid, NO)]) return NO;
            }
            CGEventPostToPid(pid, down);
            CGEventPostToPid(pid, up);
            ++steps;
            pos = NSMaxRange([phrase rangeOfComposedCharacterSequenceAtIndex:pos]);
        }
        usleep(30000);
        return YES;
    } @finally {
        if (down) CFRelease(down);
        if (up) CFRelease(up);
    }
}

@implementation RSWarpSelection {
    NSString *_expected;
    NSString *_alternate;
    int _nextLayout;
}

- (int)correctIn:(pid_t)pid context:(NSArray *)context switchLayout:(BOOL)change {
    uint64_t initial = activity();
    int issue;
    NSArray *actions = editorActions(pid, &issue);
    if (!actions) return issue;
    if (!current(pid, context, initial)) return -2;
    RSPasteboard *clip = [RSPasteboard backup:NSPasteboard.generalPasteboard];
    if (!clip || !current(pid, context, initial) || !clip.unchanged) return -1;
    if (_expected) {
        if (!selectPrevious(pid, context, _expected)) return -1;
        initial = activity();
        actions = editorActions(pid, &issue);
        if (!actions || !current(pid, context, initial) || !clip.unchanged) return -2;
    }
    unichar buffer[4096];
    @try {
        BOOL copied = pressItem(actions.firstObject);
        NSString *text = nil;
        for (int attempt = 0; attempt < 30; ++attempt) {
            text = [clip takeWarpCopy];
            if (text) break;
            usleep(5000);
        }
        if (!copied || !text.length) return -6;
        int target = _nextLayout;
        NSString *replacement = _alternate;
        if (_expected) {
            if (![text isEqualToString:_expected]) return -7;
        } else {
            if (text.length > 4096) return -3;
            [text getCharacters:buffer range:NSMakeRange(0, text.length)];
            target = rust_warp_selection(buffer, text.length, rs_is_russian());
            if (target <= 0) return target < 0 ? -3 : 0;
            replacement = [NSString stringWithCharacters:buffer length:text.length];
        }
        actions = editorActions(pid, &issue);
        if (!actions || ![menuValue(actions.lastObject, kAXEnabledAttribute) isEqual:@YES] ||
            !current(pid, context, initial) || ![clip put:replacement]) return -2;
        if (!current(pid, context, initial) || !clip.unchanged || !pressItem(actions.lastObject)) return -1;
        // Allow Warp's dispatcher to consume the paste before restoring.
        usleep(150000);
        if (!current(pid, context, initial)) return -1;
        _expected = [replacement copy];
        _alternate = [text copy];
        _nextLayout = target == 2 ? 1 : 2;
        if (change && rs_is_russian() != (target == 2) && !rs_switch_layout(target == 2)) return 2;
        return 3;
    } @finally {
        memset_s(buffer, sizeof buffer, 0, sizeof buffer);
        [clip restore];
    }
}
@end
