// Synthetic AX replies only. A floating panel and the front application
// deliberately have different PIDs. Never query or edit a live text field.
#import "../native/Switcher.h"
#import "../native/Pasteboard.h"
#include <assert.h>

static id systemNode, search, underlying, systemFocus, appFocus;
static BOOL protectedInput, secure, panelFocused;
static pid_t searchPID, frontPID;
static NSUInteger writes;
static NSRange range;
static NSString *query;
static id document, renderer;
static pid_t hostPID, rendererPID;
static pid_t chromePID, chromeRendererPID;
static NSUInteger enhancedRequests, manualRequests, inputEvents, waits;
static BOOL interruptRequest;

@interface FakeApplication : NSObject
@property(copy) NSString *bundleIdentifier;
+ (instancetype)runningApplicationWithProcessIdentifier:(pid_t)pid;
@end
@implementation FakeApplication
+ (instancetype)runningApplicationWithProcessIdentifier:(pid_t)pid {
    static FakeApplication *codex;
    static FakeApplication *chrome;
    if (chromePID && pid == chromePID) {
        if (!chrome) {
            chrome = [self new];
            chrome.bundleIdentifier = @"com.google.Chrome";
        }
        return chrome;
    }
    if (chromeRendererPID && pid == chromeRendererPID) {
        FakeApplication *helper = [self new];
        helper.bundleIdentifier = @"com.google.Chrome.helper.renderer";
        return helper;
    }
    if (pid == hostPID) {
        if (!codex) {
            codex = [self new];
            codex.bundleIdentifier = @"com.openai.codex";
        }
        return codex;
    }
    if (pid == rendererPID) {
        FakeApplication *helper = [self new];
        helper.bundleIdentifier = @"com.openai.codex.helper.renderer";
        return helper;
    }
    return nil;
}
@end

@interface FakeWorkspace : NSObject
+ (instancetype)sharedWorkspace;
- (instancetype)frontmostApplication;
- (pid_t)processIdentifier;
@end
@implementation FakeWorkspace
+ (instancetype)sharedWorkspace { return [self new]; }
- (instancetype)frontmostApplication { return self; }
- (pid_t)processIdentifier { return frontPID; }
@end

static AXError readAttribute(AXUIElementRef node, CFStringRef name, CFTypeRef *value) {
    id element = (__bridge id)node;
    if (CFEqual(name, kAXFocusedApplicationAttribute)) return kAXErrorNoValue;
    if (CFEqual(name, kAXFocusedUIElementAttribute)) {
        if (element != systemNode && waits && --waits == 0) appFocus = renderer;
        id current = element == systemNode ? systemFocus : appFocus;
        if (!current) return kAXErrorNoValue;
        *value = CFBridgingRetain(current);
        return kAXErrorSuccess;
    }
    if (element == document && CFEqual(name, kAXRoleAttribute)) {
        *value = CFRetain(CFSTR("AXWebArea"));
        return kAXErrorSuccess;
    }
    assert(element == search || element == document || element == renderer);
    if (CFEqual(name, kAXSelectedTextRangeAttribute)) {
        CFRange selected = CFRangeMake(range.location, range.length);
        *value = AXValueCreate(kAXValueCFRangeType, &selected);
    } else if (CFEqual(name, kAXSelectedTextAttribute)) {
        *value = CFBridgingRetain([query substringWithRange:range]);
    } else if (CFEqual(name, kAXValueAttribute)) {
        *value = CFBridgingRetain(query);
    } else if (CFEqual(name, CFSTR("AXProtectedContent"))) {
        *value = CFRetain(protectedInput ? kCFBooleanTrue : kCFBooleanFalse);
    } else if (CFEqual(name, kAXFocusedAttribute)) {
        *value = CFRetain(panelFocused ? kCFBooleanTrue : kCFBooleanFalse);
    } else return kAXErrorAttributeUnsupported;
    return kAXErrorSuccess;
}

static AXError writeAttribute(AXUIElementRef node, CFStringRef name, CFTypeRef value) {
    if (CFEqual(name, CFSTR("AXManualAccessibility"))) {
        ++manualRequests;
        return kAXErrorAttributeUnsupported;
    }
    if (CFEqual(name, CFSTR("AXEnhancedUserInterface"))) {
        ++enhancedRequests;
        assert(!secure && !protectedInput);
        appFocus = renderer;
        if (interruptRequest) ++inputEvents;
        return kAXErrorSuccess;
    }
    assert(((__bridge id)node == search || (__bridge id)node == renderer) && !protectedInput && !secure);
    if (CFEqual(name, kAXSelectedTextRangeAttribute)) {
        CFRange selected;
        assert(AXValueGetValue(value, kAXValueCFRangeType, &selected));
        range = NSMakeRange(selected.location, selected.length);
    } else {
        assert(CFEqual(name, kAXSelectedTextAttribute));
        ++writes;
        query = [query stringByReplacingCharactersInRange:range withString:(__bridge NSString *)value];
        range = NSMakeRange(NSMaxRange(range), 0);
    }
    return kAXErrorSuccess;
}

#define NSWorkspace FakeWorkspace
#define NSRunningApplication FakeApplication
#define CGEventSourceCounterForEventType(state, type) inputEvents
#define AXUIElementCreateSystemWide() ((AXUIElementRef)CFBridgingRetain(systemNode))
#define AXUIElementCopyAttributeValue readAttribute
#define AXUIElementSetAttributeValue writeAttribute
#define AXUIElementIsAttributeSettable(node, name, yes) ((void)(node), (void)(name), *(yes) = true, kAXErrorSuccess)
#define AXUIElementCopyParameterizedAttributeValue(node, name, param, value) ((void)0)
#define AXUIElementSetMessagingTimeout(node, time) ((void)0)
#define AXIsProcessTrusted() true
#define IsSecureEventInputEnabled() secure
#define CGEventPostToPid(pid, event) abort()
#import "../native/Field.m"

int main(void) {
    @autoreleasepool {
        // Use AX application handles as opaque element identities in this fixture.
        searchPID = getppid();
        frontPID = getpid();
        systemNode = CFBridgingRelease(AXUIElementCreateApplication(1));
        underlying = CFBridgingRelease(AXUIElementCreateApplication(frontPID));
        search = CFBridgingRelease(AXUIElementCreateApplication(searchPID));
        systemFocus = search;
        appFocus = underlying;
        query = @"one Ghbdtn";
        range = NSMakeRange(10, 0);
        id focused = rs_system_focus();
        pid_t target = rs_input_pid(nil, focused, frontPID);
        assert(target == searchPID);
        NSString *issue = nil;
        RSField *field = [RSField focusedIn:target systemElement:focused issue:&issue];
        NSRange word = NSMakeRange(4, 6);
        assert([field isCurrent] && [field select:word]);
        assert([[field readForEdit:word] isEqual:@"Ghbdtn"]);
        assert([field replace:@"Привет"]);
        assert([query isEqual:@"one Привет"] && writes == 1);
        assert([field select:word]);
        assert([[field readForEdit:word] isEqual:@"Привет"]);
        systemFocus = underlying;
        assert(![field replace:@"Ghbdtn"] && writes == 1);
        systemFocus = nil;
        assert(![field isCurrent] && rs_input_pid(nil, nil, frontPID) == frontPID);
        systemFocus = search;
        protectedInput = YES;
        assert(![RSField focusedIn:target systemElement:search issue:&issue]);
        protectedInput = NO;
        secure = YES;
        assert(![field isCurrent] && ![RSField focusedIn:target systemElement:search issue:&issue]);
        secure = NO;
        systemFocus = nil;
        appFocus = search;
        panelFocused = YES;
        field = [RSField focusedIn:target systemElement:nil issue:&issue];
        assert([field isCurrent]);
        panelFocused = NO;
        assert(![field isCurrent]);
        // The document has a selection, but only the renderer owns the editor.
        hostPID = frontPID = getpid() + 10;
        rendererPID = hostPID + 1;
        document = CFBridgingRelease(AXUIElementCreateApplication(hostPID));
        renderer = CFBridgingRelease(AXUIElementCreateApplication(rendererPID));
        systemFocus = appFocus = document;
        target = rs_input_pid(nil, systemFocus, frontPID);
        assert(target == hostPID);
        interruptRequest = YES;
        assert(![RSField focusedIn:target systemElement:systemFocus issue:&issue]);
        assert([issue isEqual:@"Ввод или фокус изменился"]);
        assert(enhancedRequests == 1 && manualRequests == 1);
        interruptRequest = NO;
        appFocus = document;
        waits = 3;
        field = [RSField focusedIn:target systemElement:systemFocus issue:&issue];
        assert(!waits && field && !issue && [field isCurrent]);
        assert([field select:word] && [[field readForEdit:word] isEqual:@"Привет"]);
        assert([field replace:@"Ghbdtn"] && [query isEqual:@"one Ghbdtn"]);
        assert(rs_input_pid(nil, renderer, hostPID) == hostPID);
        systemFocus = search;
        assert(![field isCurrent]);
        systemFocus = renderer;
        appFocus = document;
        field = [RSField focusedIn:target systemElement:systemFocus issue:&issue];
        assert(field && [field isCurrent]);
        systemFocus = search;
        assert(![field isCurrent]);
        protectedInput = YES;
        assert(![RSField focusedIn:hostPID systemElement:renderer issue:&issue]);
        assert(enhancedRequests == 1 && manualRequests == 2);
        // Chrome may start with only the page in its AX tree. A later
        // request from Codex must not re-enable enhanced mode twice.
        protectedInput = NO;
        chromePID = frontPID = getpid() + 20;
        chromeRendererPID = chromePID + 1;
        document = CFBridgingRelease(AXUIElementCreateApplication(chromePID));
        renderer = CFBridgingRelease(AXUIElementCreateApplication(chromeRendererPID));
        systemFocus = appFocus = document;
        field = [RSField focusedIn:frontPID systemElement:systemFocus issue:&issue];
        assert(field && !issue && [field isCurrent] && enhancedRequests == 2);
        assert(rs_input_pid(nil, renderer, chromePID) == chromePID);
        assert(rs_input_pid(nil, renderer, hostPID) == chromeRendererPID);
        assert(!isRenderer(rendererPID, chromePID));
        systemFocus = renderer;
        assert([field isCurrent] && [field select:word]);
        assert([[field readForEdit:word] isEqual:@"Ghbdtn"]);
        assert([field replace:@"Привет"] && [query isEqual:@"one Привет"]);
        assert(requestEditor(NULL, hostPID) && requestEditor(NULL, chromePID));
        assert(enhancedRequests == 2);
        puts("System focus, floating search panel and embedded editor tests passed");
    }
}
