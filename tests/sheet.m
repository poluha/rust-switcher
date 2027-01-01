// Exercise the Mail adapter with synthetic AX nodes and a private pasteboard.
// Intercept every event. Never open a browser or modify a real spreadsheet.
#import "../native/Switcher.h"
#import "../native/Pasteboard.h"
#include <assert.h>

static id proxy, group, frame, box, bar, names, focus, wrapper;
static BOOL nested, systemWrapper, sheetTitle;
static NSString *url, *cell, *draft, *selected;
static BOOL editing, secure, protected, tabular, interrupt, blur, move, ignore, race;
static int copies, selections, pastes, switches, input;
static NSPasteboard *board;

@interface Browser : NSObject
@end
@implementation Browser
+ (instancetype)sharedWorkspace { return [self new]; }
- (instancetype)frontmostApplication { return self; }
- (pid_t)processIdentifier { return getpid(); }
- (NSString *)bundleIdentifier { return @"com.apple.Safari"; }
+ (NSPasteboard *)generalPasteboard { return board; }
@end

static AXError readAttribute(AXUIElementRef ref, CFStringRef name, CFTypeRef *out) {
    id node = (__bridge id)ref;
    id result = nil;
    if (CFEqual(name, kAXFocusedUIElementAttribute)) result = proxy;
    else if (CFEqual(name, kAXFocusedWindowAttribute)) result = wrapper;
    else if (CFEqual(name, kAXTitleAttribute) && sheetTitle) result = @"test.xlsx / VK WorkDisk";
    else if (CFEqual(name, kAXRoleAttribute))
        result = node == frame ? @"AXWebArea" : node == group || node == names || node == wrapper ? @"AXGroup" :
            node == box ? @"AXTextField" : @"AXTextArea";
    else if (CFEqual(name, kAXParentAttribute))
        result = node == proxy ? group : node == frame ? nil : node == group && nested ? wrapper : frame;
    else if (CFEqual(name, kAXURLAttribute) && node == frame) result = url;
    else if (CFEqual(name, kAXChildrenAttribute)) {
        if (node == frame) result = @[names, bar, nested ? wrapper : group];
        if (node == wrapper) result = @[group];
        if (node == group) result = @[proxy];
        if (node == names) result = @[box];
    } else if (CFEqual(name, kAXValueAttribute)) {
        assert(node == bar || node == box);
        result = node == bar ? draft : cell;
    } else if (CFEqual(name, kAXEnabledAttribute))
        result = @(node != box || !editing);
    else if (CFEqual(name, CFSTR("AXProtectedContent"))) result = @(protected);
    if (!result) return kAXErrorAttributeUnsupported;
    *out = CFBridgingRetain(result);
    return kAXErrorSuccess;
}

static void receive(pid_t pid, CGEventRef event) {
    assert(pid == getpid() && editing && !secure && !protected);
    if (CGEventGetType(event) != kCGEventKeyDown) return;
    CGKeyCode code = CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
    if (code == kVK_LeftArrow) {
        assert(CGEventGetFlags(event) & kCGEventFlagMaskShift);
        assert(CGEventGetFlags(event) & kCGEventFlagMaskControl);
        ++selections;
        selected = [draft componentsSeparatedByString:@" "].lastObject;
        return;
    }
    assert(CGEventGetFlags(event) == kCGEventFlagMaskCommand);
    if (code == kVK_ANSI_C) {
        ++copies;
        if (!selected) return;
        [board clearContents];
        [board setString:selected forType:NSPasteboardTypeString];
        if (tabular) [board setString:@"<TABLE><tr><td>data</td></tr></TABLE>" forType:NSPasteboardTypeHTML];
        if (interrupt) ++input;
        if (blur) focus = nil;
        if (move) cell = @"B2";
        if (race) {
            [board clearContents];
            [board setString:@"other" forType:NSPasteboardTypeString];
        }
    } else {
        assert(code == kVK_ANSI_V);
        ++pastes;
        NSString *text = [board stringForType:NSPasteboardTypeString];
        if (!ignore) draft = [draft stringByReplacingCharactersInRange:
            [draft rangeOfString:selected options:NSBackwardsSearch] withString:text];
    }
}

id rs_system_focus(void) { return focus; }
bool rs_is_russian(void) { return false; }
bool rs_switch_layout(bool russian) { assert(russian); ++switches; return true; }
NSUInteger rust_suffix_start(const unichar *data, NSUInteger length) {
    return [[NSString stringWithCharacters:data length:length] isEqual:@"folkioюкг"] ? 6 : 0;
}

int32_t rust_convert_line(unichar *data, NSUInteger length, bool russian) {
    assert(!russian);
    NSString *source = [NSString stringWithCharacters:data length:length];
    NSString *text = @{@"Ghbdtn": @"Привет", @"Ghbdtn vbh": @"Привет мир", @"Привет": @"Ghbdtn", @"юкг": @".ru"}[source];
    assert(text && text.length == length);
    [text getCharacters:data range:NSMakeRange(0, length)];
    return ([text isEqual:@"Ghbdtn"] || [text isEqual:@".ru"]) ? 1 : 2;
}

#define AXUIElementCopyAttributeValue readAttribute
#define AXIsProcessTrusted() true
#define IsSecureEventInputEnabled() secure
#define NSWorkspace Browser
#define NSPasteboard Browser
#define CGEventSourceCounterForEventType(state, type) input
#define CGEventPostToPid receive
#define usleep(n) ((void)0)
#import "../native/Sheet.m"
#undef NSPasteboard

static id handle(int n) { return CFBridgingRelease(AXUIElementCreateApplication(getpid() + n)); }

static NSString *run(NSString *text, NSString *selection) {
    focus = systemWrapper ? wrapper : proxy;
    cell = @"A1";
    draft = text;
    selected = selection;
    copies = selections = pastes = switches = 0;
    [board clearContents];
    [board setString:@"original" forType:NSPasteboardTypeString];
    NSString *status = rs_sheet_correction((NSRunningApplication *)[Browser new], focus, YES);
    assert([[board stringForType:NSPasteboardTypeString] isEqual:race ? @"other" : @"original"]);
    return status;
}

int main(void) {
    @autoreleasepool {
        board = [NSPasteboard pasteboardWithUniqueName];
        proxy = handle(1); group = handle(2); frame = handle(3);
        box = handle(4); bar = handle(5); names = handle(6); wrapper = handle(7);
        editing = YES;
        url = @"https://docs.datacloudmail.ru.other.test/web-apps/apps/spreadsheeteditor/main/index.html";
        assert(!run(@"Ghbdtn", nil) && !copies);
        sheetTitle = YES;
        assert(run(@"Ghbdtn", nil) && !copies);
        url = @"https://cloud.mail.ru/public/test";
        assert([run(@"Ghbdtn", nil) isEqual:@"Текст исправлен"] && pastes == 1);
        sheetTitle = NO;
        url = @"https://docs.datacloudmail.ru/test/web-apps/apps/spreadsheeteditor/main/index.html?lang=ru";
        nested = systemWrapper = YES;
        assert([run(@"Ghbdtn", nil) isEqual:@"Текст исправлен"] && pastes == 1);
        nested = systemWrapper = NO;
        assert([run(@"one Ghbdtn", nil) isEqual:@"Текст исправлен"]);
        assert([draft isEqual:@"one Привет"] && copies == 2 && selections == 1 && pastes == 1 && switches == 1);
        assert([run(@"Ghbdtn", @"") isEqual:@"Текст исправлен"] && copies == 2 && pastes == 1);
        assert([run(@"one Ghbdtn vbh!", @"Ghbdtn vbh") isEqual:@"Текст исправлен"]);
        assert([draft isEqual:@"one Привет мир!"] && copies == 1 && !selections && pastes == 1);
        assert([run(@"Привет", nil) isEqual:@"Текст исправлен"] && [draft isEqual:@"Ghbdtn"] && !switches);
        assert([run(@"folkioюкг", nil) isEqual:@"Текст исправлен"] && [draft isEqual:@"folkio.ru"]);
        editing = NO;
        assert(run(@"Ghbdtn", nil) && !copies && !pastes);
        editing = YES;
        secure = YES;
        assert(!run(@"Ghbdtn", nil) && !copies);
        secure = NO;
        protected = YES;
        assert(run(@"Ghbdtn", nil) && !copies);
        protected = NO;
        assert(run(@"=SUM(A1)", nil) && !copies);
        assert(run(@"x\ny", nil) && !copies);
        assert(run(@"different", @"Ghbdtn") && !pastes);
        BOOL *cases[] = {&tabular, &interrupt, &blur, &move, &race};
        for (size_t i = 0; i < sizeof cases / sizeof cases[0]; ++i) {
            *cases[i] = YES;
            assert(run(@"Ghbdtn", @"Ghbdtn") && copies == 1 && !pastes && !switches);
            *cases[i] = NO;
        }
        ignore = YES;
        assert([run(@"Ghbdtn", nil) isEqual:@"Редактор не подтвердил вставку"] && pastes == 1 && !switches);
        [board releaseGlobally];
        puts("Mail spreadsheet adapter tests passed");
    }
}
