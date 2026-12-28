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
        id current = element == systemNode ? systemFocus : appFocus;
        if (!current) return kAXErrorNoValue;
        *value = CFBridgingRetain(current);
        return kAXErrorSuccess;
    }
    assert(element == search);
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
    assert((__bridge id)node == search && !protectedInput && !secure);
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
        RSField *field = [RSField focusedIn:target systemElement:focused];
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
        assert(![RSField focusedIn:target systemElement:search]);
        protectedInput = NO;
        secure = YES;
        assert(![field isCurrent] && ![RSField focusedIn:target systemElement:search]);
        secure = NO;
        systemFocus = nil;
        appFocus = search;
        panelFocused = YES;
        field = [RSField focusedIn:target systemElement:nil];
        assert([field isCurrent]);
        panelFocused = NO;
        assert(![field isCurrent]);
        puts("System focus and floating search panel tests passed");
    }
}
