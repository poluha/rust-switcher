#import "Switcher.h"

enum { WordLimit = 64 };
static const double IdleLimit = 12;

typedef struct {
    CGKeyCode code;
    unichar replacement;
    BOOL shift;
} Letter;

// Read focus metadata only. In particular never request AXValue, AXSelectedText
// or a terminal's scrollback. Custom renderers can omit the focused element.
static id metadata(AXUIElementRef node, CFStringRef key, BOOL *ok) {
    CFTypeRef value = NULL;
    AXError error = AXUIElementCopyAttributeValue(node, key, &value);
    if (error != kAXErrorSuccess && error != kAXErrorNoValue &&
        error != kAXErrorAttributeUnsupported && error != kAXErrorNotImplemented) *ok = NO;
    return CFBridgingRelease(value);
}

NSArray *rs_terminal_focus(pid_t pid, BOOL checkSelection) {
    pid_t owner = rs_focus_pid(rs_system_focus());
    if (owner && owner != pid) return nil;
    BOOL ok = YES;
    id app = CFBridgingRelease(AXUIElementCreateApplication(pid));
    if (!app) return nil;
    AXUIElementRef application = (__bridge AXUIElementRef)app;
    AXUIElementSetMessagingTimeout(application, 0.06);
    id window = metadata(application, kAXFocusedWindowAttribute, &ok);
    id element = metadata(application, kAXFocusedUIElementAttribute, &ok);
    if (!ok) return nil;
    if (element) {
        AXUIElementRef node = (__bridge AXUIElementRef)element;
        if (CFGetTypeID(node) != AXUIElementGetTypeID()) return nil;
        AXUIElementSetMessagingTimeout(node, 0.06);
        if ([metadata(node, kAXSubroleAttribute, &ok) isEqual:(__bridge id)kAXSecureTextFieldSubrole] ||
            [metadata(node, CFSTR("AXProtectedContent"), &ok) isEqual:@YES]) return nil;
        if (checkSelection) {
            id selection = metadata(node, kAXSelectedTextRangeAttribute, &ok);
            if (selection) {
                AXValueRef value = (__bridge AXValueRef)selection;
                CFRange range;
                if (CFGetTypeID(value) != AXValueGetTypeID() ||
                    !AXValueGetValue(value, kAXValueCFRangeType, &range) || range.length != 0) return nil;
            }
        }
    }
    return ok ? @[window ?: NSNull.null, element ?: NSNull.null] : nil;
}

bool rs_terminal_active(pid_t pid) {
    return pid > 0 && !IsSecureEventInputEnabled() && AXIsProcessTrusted() &&
        NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == pid;
}

static CGEventRef keyEvent(CGKeyCode code, BOOL down, unichar character, BOOL shift) {
    CGEventRef event = CGEventCreateKeyboardEvent(NULL, code, down);
    if (event) {
        CGEventSetFlags(event, shift ? kCGEventFlagMaskShift : 0);
        CGEventSetIntegerValueField(event, kCGEventSourceUserData, ReplayTag);
        if (character) CGEventKeyboardSetUnicodeString(event, 1, &character);
    }
    return event;
}

@implementation RSTerminal {
    Letter _word[WordLimit];
    NSUInteger _count;
    BOOL _overflow;
    RSWarpSelection *_warpSelection;
    double _last;
    pid_t _pid;
    NSArray *_focus;
    NSTimer *_expiry;
}

+ (BOOL)supports:(NSString *)identifier {
    return [identifier isEqual:@"com.apple.Terminal"] || [identifier isEqual:@"com.googlecode.iterm2"] ||
           [identifier isEqual:@"dev.warp.Warp-Stable"];
}

- (void)reset {
    [_expiry invalidate];
    _expiry = nil;
    memset_s(_word, sizeof _word, 0, sizeof _word);
    _count = 0;
    _overflow = NO;
    _warpSelection = nil;
    _pid = 0;
    _focus = nil;
    _last = 0;
}

- (void)touch:(double)timestamp {
    _last = timestamp;
    if (!_expiry) {
        __weak RSTerminal *owner = self;
        _expiry = [NSTimer timerWithTimeInterval:IdleLimit repeats:NO block:^(NSTimer *timer) {
            (void)timer;
            [owner reset];
        }];
        [NSRunLoop.mainRunLoop addTimer:_expiry forMode:NSRunLoopCommonModes];
    }
    _expiry.fireDate = [NSDate dateWithTimeIntervalSinceNow:
        MAX(0, IdleLimit - (NSProcessInfo.processInfo.systemUptime - timestamp))];
}

- (void)expire {
    if (!_pid) return;
    if (!rs_terminal_active(_pid) || NSProcessInfo.processInfo.systemUptime - _last >= IdleLimit ||
        ![_focus isEqual:rs_terminal_focus(_pid, NO)]) [self reset];
}

- (void)observe:(NSEvent *)event inApp:(NSRunningApplication *)front {
    pid_t pid = front.processIdentifier;
    if (![RSTerminal supports:front.bundleIdentifier] || !rs_terminal_active(pid)) {
        [self reset];
        return;
    }
    if (event.type == NSEventTypeKeyDown && event.CGEvent &&
        CGEventGetIntegerValueField(event.CGEvent, kCGEventSourceUserData) == ReplayTag) return;
    if (event.type == NSEventTypeKeyDown && rs_input_pid(event, nil, pid) != pid) {
        [self reset];
        return;
    }
    // A quick second tap can be queued while Warp is finishing the paste.
    if (_pid && (_pid != pid || event.timestamp - _last >= IdleLimit ||
                 (!_warpSelection && event.timestamp < _last)))
        [self reset];
    // Warp reports an empty AX range even for a selection. Remember only a
    // selection gesture, never the command itself. Check editability on tap.
    if ([front.bundleIdentifier isEqual:@"dev.warp.Warp-Stable"]) {
        BOOL shift = (event.modifierFlags & NSEventModifierFlagShift) != 0;
        BOOL selecting = event.type == NSEventTypeLeftMouseDragged ||
            (event.type == NSEventTypeLeftMouseDown && (event.clickCount >= 2 || shift));
        if (event.type == NSEventTypeKeyDown) {
            CGKeyCode code = event.keyCode;
            selecting = (code == kVK_ANSI_A && (event.modifierFlags & NSEventModifierFlagCommand) &&
                !(event.modifierFlags & (NSEventModifierFlagControl | NSEventModifierFlagOption |
                                          NSEventModifierFlagShift))) ||
                (shift && ((code >= kVK_LeftArrow && code <= kVK_UpArrow) ||
                           code == kVK_Home || code == kVK_End));
        }
        if (selecting) {
            if (event.type == NSEventTypeLeftMouseDragged && _warpSelection && _pid == pid) {
                [self touch:event.timestamp];
                return;
            }
            [self reset];
            _focus = rs_terminal_focus(pid, NO);
            if (_focus && _focus.firstObject != NSNull.null) {
                _warpSelection = [RSWarpSelection new];
                _pid = pid;
                [self touch:event.timestamp];
            }
            return;
        }
        if (_warpSelection && event.type == NSEventTypeFlagsChanged) return;
        if (_warpSelection) [self reset];
    }
    NSEventModifierFlags blocked = NSEventModifierFlagCommand | NSEventModifierFlagControl |
        NSEventModifierFlagFunction;
    if (event.modifierFlags & blocked) { [self reset]; return; }
    if (event.type == NSEventTypeFlagsChanged) return;
    if (event.type != NSEventTypeKeyDown || (event.modifierFlags & NSEventModifierFlagOption)) {
        [self reset];
        return;
    }
    CGKeyCode code = event.keyCode;
    if (code > kVK_Delete || code == kVK_Return || code == kVK_Tab || code == kVK_Space ||
        code == kVK_ISO_Section) { [self reset]; return; }
    NSArray *current = rs_terminal_focus(pid, NO);
    if (!current || !rs_terminal_active(pid)) { [self reset]; return; }
    if (_pid && ![_focus isEqual:current]) [self reset];
    if (code == kVK_Delete) {
        if (_count && !(event.modifierFlags & NSEventModifierFlagShift)) {
            _word[--_count] = (Letter){0};
            if (_count) [self touch:event.timestamp];
            else [self reset];
        } else if (!_overflow) [self reset];
        return;
    }
    NSString *characters = event.characters;
    unichar replacement = characters.length == 1 ? rust_terminal_key([characters characterAtIndex:0]) : 0;
    if (!replacement) { [self reset]; return; }
    if (_count == WordLimit) {
        [self reset];
        _overflow = YES;
    }
    _pid = pid;
    _focus = current;
    [self touch:event.timestamp];
    if (!_overflow) _word[_count++] = (Letter){code, replacement,
        (event.modifierFlags & NSEventModifierFlagShift) != 0};
}

// Build every down/up pair before deleting anything. Never send Return, paste,
// an escape sequence, a shell command or an event to a different process.
- (int)correct:(NSRunningApplication *)front switchLayout:(BOOL)change {
    [self expire];
    if (_warpSelection && _pid == front.processIdentifier &&
        [front.bundleIdentifier isEqual:@"dev.warp.Warp-Stable"]) {
        RSWarpSelection *edit = _warpSelection;
        int result = [edit correctIn:_pid context:_focus switchLayout:change];
        if (edit == _warpSelection) {
            if (result == 3 || result == 2) [self touch:NSProcessInfo.processInfo.systemUptime];
            else [self reset];
        }
        return result;
    }
    if (!_count || _pid != front.processIdentifier || ![RSTerminal supports:front.bundleIdentifier]) {
        [self reset];
        return 0;
    }
    // Restrict both Backspace and replay to the same suffix. Discard its
    // prefix so repeated taps can only toggle the corrected characters.
    unichar original[WordLimit];
    for (NSUInteger i = 0; i < _count; ++i) original[i] = rust_terminal_key(_word[i].replacement);
    NSUInteger start = rust_suffix_start(original, _count);
    memset_s(original, sizeof original, 0, sizeof original);
    if (start >= _count) { [self reset]; return -1; }
    if (start) {
        _count -= start;
        memmove(_word, _word + start, _count * sizeof(Letter));
        memset_s(_word + _count, start * sizeof(Letter), 0, start * sizeof(Letter));
    }
    CGEventRef events[4 * WordLimit] = {0};
    NSUInteger n = 0;
    int result = -1;
    for (NSUInteger i = 0; i < _count; ++i) {
        events[n++] = keyEvent(kVK_Delete, YES, 0, NO);
        events[n++] = keyEvent(kVK_Delete, NO, 0, NO);
    }
    for (NSUInteger i = 0; i < _count; ++i) {
        Letter key = _word[i];
        events[n++] = keyEvent(key.code, YES, key.replacement, key.shift);
        events[n++] = keyEvent(key.code, NO, key.replacement, key.shift);
    }
    @try {
        for (NSUInteger i = 0; i < n; ++i) if (!events[i]) return -1;
        if (![_focus isEqual:rs_terminal_focus(_pid, YES)] || !rs_terminal_active(_pid)) return -1;
        unichar last = _word[_count - 1].replacement;
        BOOL russian = last >= 0x0400 && last <= 0x04ff;
        BOOL switched = !change || rs_is_russian() == russian || rs_switch_layout(russian);
        if (![_focus isEqual:rs_terminal_focus(_pid, YES)] || !rs_terminal_active(_pid)) return -1;
        for (NSUInteger i = 0; i < n; i += 2) {
            if (!rs_terminal_active(_pid)) return -1;
            CGEventPostToPid(_pid, events[i]);
            CGEventPostToPid(_pid, events[i+1]);
        }
        for (NSUInteger i = 0; i < _count; ++i)
            _word[i].replacement = rust_terminal_key(_word[i].replacement);
        [self touch:NSProcessInfo.processInfo.systemUptime];
        result = switched ? 1 : 2;
        return result;
    } @finally {
        for (NSUInteger i = 0; i < n; ++i) if (events[i]) CFRelease(events[i]);
        if (result < 0) [self reset];
    }
}
@end
