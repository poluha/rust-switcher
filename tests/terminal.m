// Feed synthetic events to the monitor. Nothing is posted to real processes.
#import "../native/Switcher.h"
#include <assert.h>
#import "../native/Pasteboard.h"

static NSRunningApplication *front;
static BOOL secure, selected, protectedField, secondWindow;
static NSMutableString *line;
static NSUInteger sent;
static NSRunningApplication *testFront(void) { return front; }
static pid_t panel;
id rs_system_focus(void) { return panel ? @(panel) : nil; }
pid_t rs_focus_pid(id element) { return [element intValue]; }
pid_t rs_input_pid(NSEvent *event, id element, pid_t pid) {
    (void)event;
    return rs_focus_pid(element) ?: pid;
}

@interface FakeWorkspace : NSObject
+ (instancetype)sharedWorkspace;
- (NSRunningApplication *)frontmostApplication;
@end
@implementation FakeWorkspace
+ (instancetype)sharedWorkspace { return [self new]; }
- (NSRunningApplication *)frontmostApplication { return testFront(); }
@end

@interface FakeTerminal : NSObject
@property(copy) NSString *bundleIdentifier;
@property pid_t processIdentifier;
@end
@implementation FakeTerminal
@end

static BOOL editorEnabled, blockSelected, noSelection, loseFocus;
static NSUInteger copies, pastes, arrows;
static NSMutableString *command;
static NSRange range;
static void selectPhrase(void) {
    command = [@"echo Ghbdtn vbh --end" mutableCopy];
    range = NSMakeRange(5, 10);
}
static NSPasteboard *board;

@interface TestBoard : NSObject
@end
@implementation TestBoard
+ (NSPasteboard *)generalPasteboard { return board; }
@end

static NSDictionary *menuEntry(NSString *name, BOOL enabled, NSArray *items) {
    return @{@"AXTitle": name, @"AXEnabled": @(enabled), @"AXChildren": items};
}

static AXError readMetadata(AXUIElementRef node, CFStringRef key, CFTypeRef *value) {
    if (CFEqual(key, kAXMenuBarAttribute)) {
        id edit = menuEntry(@"Edit", YES, @[menuEntry(@"", YES, @[
            menuEntry(@"Cut", editorEnabled, @[]), menuEntry(@"Copy", YES, @[]),
            menuEntry(@"Paste", YES, @[])])]);
        id blocks = menuEntry(@"Blocks", YES, @[menuEntry(@"", YES, @[
            menuEntry(@"Copy Command Output", blockSelected, @[])])]);
        *value = CFBridgingRetain(menuEntry(@"", YES, @[edit,blocks]));
    } else if (CFGetTypeID(node) == CFDictionaryGetTypeID()) {
        *value = CFBridgingRetain([(__bridge NSDictionary *)node objectForKey:(__bridge NSString *)key]);
    } else if (CFEqual(key, kAXFocusedWindowAttribute)) *value = CFRetain(secondWindow ? CFSTR("B") : CFSTR("A"));
    else if (CFEqual(key, kAXFocusedUIElementAttribute)) *value = CFRetain(node);
    else if (CFEqual(key, kAXSelectedTextRangeAttribute)) {
        CFRange range = CFRangeMake(0, selected);
        *value = AXValueCreate(kAXValueCFRangeType, &range);
    } else if (CFEqual(key, CFSTR("AXProtectedContent"))) *value = CFRetain(protectedField ? kCFBooleanTrue : kCFBooleanFalse);
    else { assert(CFEqual(key, kAXSubroleAttribute)); return kAXErrorAttributeUnsupported; }
    return kAXErrorSuccess;
}

static AXError pressMenu(AXUIElementRef node, CFStringRef action) {
    assert(CFEqual(action, kAXPressAction) && !blockSelected && editorEnabled);
    NSString *title = [(__bridge NSDictionary *)node objectForKey:@"AXTitle"];
    if ([title isEqual:@"Copy"]) {
        ++copies;
        if (noSelection || !range.length) return kAXErrorSuccess;
        [board declareTypes:@[NSPasteboardTypeString] owner:nil];
        [board setString:[command substringWithRange:range] forType:NSPasteboardTypeString];
        if (loseFocus) secondWindow = !secondWindow;
    } else {
        assert([title isEqual:@"Paste"]);
        assert(range.length);
        NSString *text = [board stringForType:NSPasteboardTypeString];
        [command replaceCharactersInRange:range withString:text];
        range = NSMakeRange(range.location + text.length, 0);
        ++pastes;
    }
    return kAXErrorSuccess;
}

static void receive(pid_t pid, CGEventRef event);
#define CGEventPostToPid receive
#define NSWorkspace FakeWorkspace
#define AXUIElementCopyAttributeValue readMetadata
#define IsSecureEventInputEnabled() secure
#define AXIsProcessTrusted() true
#import "../native/Terminal.m"

@implementation RSTerminal (TimingFixture)
- (void)ageBy:(double)age {
    _last -= age;
    _expiry.fireDate = [_expiry.fireDate dateByAddingTimeInterval:-age];
}
- (double)remaining { return _expiry.fireDate.timeIntervalSinceNow; }
@end

#define AXUIElementPerformAction pressMenu
#define NSPasteboard TestBoard
#define CGEventSourceCounterForEventType(state, type) 0
#import "../native/Warp.m"
#undef NSPasteboard
#undef CGEventSourceCounterForEventType

int32_t rust_convert_line(unichar *data, NSUInteger length, bool russian) {
    assert(!russian);
    assert([[NSString stringWithCharacters:data length:length] isEqual:@"Ghbdtn vbh"]);
    [@"Привет мир" getCharacters:data range:NSMakeRange(0, length)];
    return 2;
}

bool rs_switch_layout(bool russian) { (void)russian; abort(); }
bool rs_is_russian(void) { return false; }

NSUInteger rust_suffix_start(const unichar *data, NSUInteger length) {
    return length == 4 && data[0] == 'h' && data[1] == 0x044e ? 1 : 0;
}

uint16_t rust_terminal_key(uint16_t input) {
    NSString *extra = @"юкг.ru";
    for (NSUInteger i = 0; i < extra.length; ++i)
        if ([extra characterAtIndex:i] == input) return [extra characterAtIndex:(i + 3) % 6];
    NSString *keys = @"GhbdtnПривет";
    for (NSUInteger i = 0; i < keys.length; ++i)
        if ([keys characterAtIndex:i] == input) return [keys characterAtIndex:(i + 6) % 12];
    return 0;
}

static void receive(pid_t pid, CGEventRef event) {
    assert(pid == getpid() && !secure && !protectedField && !selected);
    assert(CGEventGetIntegerValueField(event, kCGEventSourceUserData) == ReplayTag);
    if (CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode) == kVK_LeftArrow) {
        assert((CGEventGetFlags(event) & kCGEventFlagMaskShift) != 0);
        if (CGEventGetType(event) == kCGEventKeyDown) {
            assert(range.location > 0);
            NSUInteger end = NSMaxRange(range);
            range.location = [command rangeOfComposedCharacterSequenceAtIndex:range.location - 1].location;
            range.length = end - range.location;
            ++arrows;
        }
        return;
    }
    assert(!(CGEventGetFlags(event) & ~kCGEventFlagMaskShift));
    ++sent;
    if (CGEventGetType(event) == kCGEventKeyUp) return;
    CGKeyCode code = CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
    if (code == kVK_Delete) {
        assert(line.length > 0);
        [line deleteCharactersInRange:NSMakeRange(line.length - 1, 1)];
    } else {
        assert(code != kVK_Return && code != kVK_Tab && code < kVK_Space);
        unichar c;
        UniCharCount n;
        CGEventKeyboardGetUnicodeString(event, 1, &n, &c);
        assert(n == 1 && rust_terminal_key(c));
        [line appendFormat:@"%C", c];
    }
}

static void press(RSTerminal *t, NSString *s, CGKeyCode code, NSEventModifierFlags flags, double age) {
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:NSProcessInfo.processInfo.systemUptime - age windowNumber:0 context:nil characters:s
        charactersIgnoringModifiers:s isARepeat:NO keyCode:code];
    [t observe:event inApp:front];
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        FakeTerminal *app = [FakeTerminal new];
        app.processIdentifier = getpid();
        front = (id)app;
        RSTerminal *t = [RSTerminal new];
        for (NSString *name in @[@"com.apple.Terminal", @"com.googlecode.iterm2", @"dev.warp.Warp-Stable"]) {
            app.bundleIdentifier = name;
            [t reset];
            sent = 0;
            line = [@"one Ghbdtn" mutableCopy];
            press(t, @"h", kVK_ANSI_H, 0, 0);
            press(t, @" ", kVK_Space, 0, 0);
            CGKeyCode codes[] = {kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_B, kVK_ANSI_D, kVK_ANSI_T, kVK_ANSI_N};
            for (NSUInteger i = 0; i < 6; ++i)
                press(t, [@"Ghbdtn" substringWithRange:NSMakeRange(i, 1)], codes[i], i ? 0 : NSEventModifierFlagShift, 0);
            press(t, @"h", kVK_ANSI_H, 0, 0);
            press(t, @"", kVK_Delete, 0, 0);
            assert([t correct:front switchLayout:NO] == 1 && sent == 24);
            assert([line isEqual:@"one Привет"]);
            assert([t correct:front switchLayout:NO] == 1 && sent == 48);
            assert([line isEqual:@"one Ghbdtn"]);
            [t reset];
            sent = 0;
            line = [@"hюкг" mutableCopy];
            press(t, @"h", kVK_ANSI_H, 0, 0);
            press(t, @"ю", kVK_ANSI_Period, 0, 0);
            press(t, @"к", kVK_ANSI_R, 0, 0);
            press(t, @"г", kVK_ANSI_U, 0, 0);
            assert([t correct:front switchLayout:NO] == 1 && sent == 12 && [line isEqual:@"h.ru"]);
            assert([t correct:front switchLayout:NO] == 1 && sent == 24 && [line isEqual:@"hюкг"]);
        }
        sent = 0;
        for (NSNumber *code in @[@(kVK_Return), @(kVK_Tab), @(kVK_LeftArrow), @(kVK_Escape), @(kVK_Space)]) {
            press(t, @"h", kVK_ANSI_H, 0, 0);
            press(t, @"", code.unsignedShortValue, 0, 0);
            assert(![t correct:front switchLayout:NO]);
        }
        for (NSNumber *flag in @[@(NSEventModifierFlagControl), @(NSEventModifierFlagOption), @(NSEventModifierFlagCommand)]) {
            press(t, @"h", kVK_ANSI_H, 0, 0);
            press(t, @"h", kVK_ANSI_H, flag.unsignedIntegerValue, 0);
            assert(![t correct:front switchLayout:NO]);
        }
        press(t, @"h", kVK_ANSI_H, 0, 14);
        assert(![t correct:front switchLayout:NO]);
        for (int i = 0; i < 80; ++i) press(t, @"h", kVK_ANSI_H, 0, 0);
        assert(![t correct:front switchLayout:NO]);
        press(t, @"h", kVK_ANSI_H, 0, 0);
        selected = YES;
        assert([t correct:front switchLayout:NO] < 0);
        selected = NO;
        press(t, @"h", kVK_ANSI_H, 0, 0);
        secondWindow = YES;
        assert(![t correct:front switchLayout:NO]);
        press(t, @"h", kVK_ANSI_H, 0, 0);
        secure = YES;
        assert(![t correct:front switchLayout:NO]);
        secure = NO;
        protectedField = YES;
        press(t, @"h", kVK_ANSI_H, 0, 0);
        protectedField = NO;
        assert(![t correct:front switchLayout:NO]);
        app.bundleIdentifier = @"com.apple.TextEdit";
        press(t, @"h", kVK_ANSI_H, 0, 0);
        app.bundleIdentifier = @"com.apple.Terminal";
        assert(![t correct:front switchLayout:NO] && sent == 0);
        // Spotlight over a terminal must neither append to nor replay its word.
        press(t, @"h", kVK_ANSI_H, 0, 0);
        panel = getpid() + 1;
        press(t, @"h", kVK_ANSI_H, 0, 0);
        panel = 0;
        assert(![t correct:front switchLayout:NO] && sent == 0);
        press(t, @"h", kVK_ANSI_H, 0, 0);
        panel = getpid() + 1;
        assert(![t correct:front switchLayout:NO] && sent == 0);
        panel = 0;
        board = [NSPasteboard pasteboardWithUniqueName];
        [board clearContents];
        [board setString:@"unrelated" forType:NSPasteboardTypeString];
        NSInteger before = board.changeCount;
        app.bundleIdentifier = @"dev.warp.Warp-Stable";
        for (int attempt = 0; attempt < 5; ++attempt) {
            selectPhrase();
            editorEnabled = attempt != 0;
            blockSelected = attempt == 1;
            noSelection = attempt == 2;
            loseFocus = attempt == 3;
            press(t, @"h", kVK_ANSI_H, 0, 0);
            press(t, @"a", kVK_ANSI_A, NSEventModifierFlagCommand, 0);
            int result = [t correct:front switchLayout:NO];
            assert(result == (attempt == 4 ? 3 : attempt == 2 ? -6 : -2));
            if (attempt < 3) assert(board.changeCount == before);
            assert([[board stringForType:NSPasteboardTypeString] isEqual:@"unrelated"]);
            if (attempt != 4) assert(![t correct:front switchLayout:NO]);
        }
        assert(copies == 3 && pastes == 1 && sent == 0);
        loseFocus = NO;
        assert([command isEqual:@"echo Привет мир --end"]);
        for (int i = 0; i < 4; ++i) {
            [t ageBy:10];
            assert([t remaining] < 2.1);
            assert([t correct:front switchLayout:NO] == 3);
            assert([t remaining] > 11);
            assert([command isEqual:i % 2 ? @"echo Привет мир --end" : @"echo Ghbdtn vbh --end"]);
            assert([[board stringForType:NSPasteboardTypeString] isEqual:@"unrelated"]);
        }
        assert(arrows == 40 && pastes == 5);
        // An external edit that wasn't a keyboard event cannot be overwritten.
        [command replaceCharactersInRange:NSMakeRange(5, 1) withString:@"X"];
        assert([t correct:front switchLayout:NO] == -7);
        assert(![t correct:front switchLayout:NO]);
        assert([command isEqual:@"echo Xривет мир --end"] && pastes == 5);
        assert([[board stringForType:NSPasteboardTypeString] isEqual:@"unrelated"]);
        selectPhrase();
        press(t, @"", kVK_LeftArrow, NSEventModifierFlagShift, 0);
        assert([t correct:front switchLayout:NO] == 3);
        [t ageBy:13];
        assert(![t correct:front switchLayout:NO]);
        selectPhrase();
        NSEvent *drag = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged location:NSZeroPoint
            modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:0 context:nil
            eventNumber:1 clickCount:1 pressure:1];
        [t observe:drag inApp:front];
        assert([t correct:front switchLayout:NO] == 3);
        press(t, @"", kVK_RightArrow, 0, 0);
        assert(![t correct:front switchLayout:NO]);
        assert(pastes == 7 && sent == 0);
        selectPhrase();
        [t observe:drag inApp:front];
        assert([t correct:front switchLayout:NO] == 3);
        blockSelected = YES;
        before = board.changeCount;
        assert([t correct:front switchLayout:NO] == -2);
        assert(board.changeCount == before && arrows == 50);
        blockSelected = NO;
        selectPhrase();
        [t observe:drag inApp:front];
        assert([t correct:front switchLayout:NO] == 3);
        secondWindow = !secondWindow;
        assert(![t correct:front switchLayout:NO]);
        assert(pastes == 9 && arrows == 50);
        [board releaseGlobally];
        puts("Terminal and Warp selection tests passed");
    }
}
