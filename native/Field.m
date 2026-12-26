#import "Switcher.h"
#import "Pasteboard.h"

static id attribute(AXUIElementRef element, CFStringRef name) {
    CFTypeRef value = NULL;
    AXUIElementCopyAttributeValue(element, name, &value);
    return CFBridgingRelease(value);
}

static bool writable(AXUIElementRef element, CFStringRef name) {
    Boolean yes = false;
    return AXUIElementIsAttributeSettable(element, name, &yes) == kAXErrorSuccess && yes;
}

static bool validRange(NSRange range) {
    return range.location < LONG_MAX && range.length <= LONG_MAX - range.location;
}

static id axRange(NSRange range) {
    CFRange value = CFRangeMake((CFIndex)range.location, (CFIndex)range.length);
    return CFBridgingRelease(AXValueCreate(kAXValueCFRangeType, &value));
}

@implementation RSField {
    AXUIElementRef _app;
    AXUIElementRef _element;
    pid_t _pid;
    NSTextView *_preview;
    bool _canSetText;
    bool _canSelect;
    bool _webEditor;
    NSRange _verified;
    NSString *_original;
}

+ (instancetype)preview:(NSTextView *)view {
    RSField *field = [self new];
    field->_preview = view;
    return field;
}

+ (instancetype)focused {
    if (!AXIsProcessTrusted() || IsSecureEventInputEnabled()) return nil;
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    pid_t pid = front.processIdentifier;
    if (pid <= 0 || pid == getpid()) return nil;
    RSField *field = [self new];
    field->_pid = pid;
    field->_webEditor = [front.bundleIdentifier isEqualToString:@"com.openai.codex"] ||
                        [front.bundleIdentifier isEqualToString:@"com.anysphere.sand"];
    field->_app = AXUIElementCreateApplication(pid);
    if (!field->_app) return nil;
    AXUIElementSetMessagingTimeout(field->_app, 0.18);
    id focused = attribute(field->_app, kAXFocusedUIElementAttribute);
    if (field->_webEditor && (!focused || (
        CFGetTypeID((__bridge CFTypeRef)focused) == AXUIElementGetTypeID() &&
        !attribute((__bridge AXUIElementRef)focused, kAXSelectedTextRangeAttribute)))) {
        // Electron may defer creating the accessibility tree until requested.
        AXUIElementSetAttributeValue(field->_app, CFSTR("AXManualAccessibility"), kCFBooleanTrue);
        usleep(30000);
        focused = attribute(field->_app, kAXFocusedUIElementAttribute);
    }
    if (!focused || CFGetTypeID((__bridge CFTypeRef)focused) != AXUIElementGetTypeID()) return nil;
    AXUIElementRef element = (AXUIElementRef)CFBridgingRetain(focused);
    field->_element = element;
    AXUIElementSetMessagingTimeout(element, 0.18);
    if ([attribute(element, kAXSubroleAttribute) isEqual:(__bridge NSString *)kAXSecureTextFieldSubrole]
        || [attribute(element, CFSTR("AXProtectedContent")) isEqual:@YES]
        || [attribute(element, kAXEnabledAttribute) isEqual:@NO]) return nil;
    id ranges = attribute(element, kAXSelectedTextRangesAttribute);
    if ([ranges isKindOfClass:NSArray.class] && [ranges count] > 1) return nil;
    field->_canSetText = writable(element, kAXSelectedTextAttribute);
    field->_canSelect = writable(element, kAXSelectedTextRangeAttribute);
    if (!field->_canSetText) {
        id role = attribute(element, kAXRoleAttribute);
        bool textControl = role && [@[@"AXTextField", @"AXTextArea", @"AXComboBox"] containsObject:role];
        if (field->_webEditor && field->_canSelect && (textControl ||
            [attribute(element, CFSTR("AXEditable")) isEqual:@YES])) return field;
        if (!textControl || !field->_canSelect || !writable(element, kAXValueAttribute)) return nil;
    }
    return field;
}

- (void)dealloc {
    if (_element) CFRelease(_element);
    if (_app) CFRelease(_app);
}

- (bool)isCurrent {
    if (_preview) return _preview.isEditable;
    if (IsSecureEventInputEnabled()
        || NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != _pid) return false;
    id current = attribute(_app, kAXFocusedUIElementAttribute);
    return current && CFEqual((__bridge CFTypeRef)current, _element);
}

- (bool)selection:(NSRange *)range {
    if (![self isCurrent]) return false;
    if (_preview) {
        *range = _preview.accessibilitySelectedTextRange;
        return validRange(*range);
    }
    id value = attribute(_element, kAXSelectedTextRangeAttribute);
    if (!value || CFGetTypeID((__bridge CFTypeRef)value) != AXValueGetTypeID()) return false;
    CFRange result;
    if (!AXValueGetValue((__bridge AXValueRef)value, kAXValueCFRangeType, &result)) return false;
    *range = NSMakeRange((NSUInteger)result.location, (NSUInteger)result.length);
    return validRange(*range);
}

- (NSString *)read:(NSRange)range {
    if (_preview) return [_preview accessibilityStringForRange:range];
    CFTypeRef value = NULL;
    AXUIElementCopyParameterizedAttributeValue(_element, kAXStringForRangeParameterizedAttribute,
                                              (__bridge CFTypeRef)axRange(range), &value);
    id text = CFBridgingRelease(value);
    if ([text isKindOfClass:NSString.class] && [text length] == range.length) return text;
    NSRange selected;
    if (![self selection:&selected]) return nil;
    if (NSEqualRanges(selected, range)) {
        id part = attribute(_element, kAXSelectedTextAttribute);
        if ([part isKindOfClass:NSString.class] && [part length] == range.length) return part;
    }
    // Some small text fields expose AXValue but not AXStringForRange.
    id content = attribute(_element, kAXValueAttribute);
    if (![content isKindOfClass:NSString.class] || NSMaxRange(range) > [content length]) return nil;
    return [content substringWithRange:range];
}

- (NSString *)readForEdit:(NSRange)range {
    NSString *text = [self read:range];
    if (_webEditor && text) {
        _verified = range;
        _original = text;
    }
    return text;
}

- (bool)select:(NSRange)range {
    if (![self isCurrent]) return false;
    if (_preview) {
        _preview.accessibilitySelectedTextRange = range;
        return true;
    }
    if (!_canSelect) return false;
    AXError status = AXUIElementSetAttributeValue(_element, kAXSelectedTextRangeAttribute,
                                                 (__bridge CFTypeRef)axRange(range));
    if (!_webEditor) return status == kAXErrorSuccess;
    // Chromium applies the selection in its renderer, then publishes the
    // updated AX range asynchronously. An immediate read sees the old caret.
    for (int attempt = 0; attempt < 18; ++attempt) {
        NSRange actual;
        if ([self selection:&actual] && NSEqualRanges(actual, range)) return true;
        usleep(8000);
    }
    self.issue = @"Редактор не подтвердил выделение";
    return false;
}

// Rich web editors need their own paste/input handling to update the draft.
// Pasting into an already verified range does not require Cmd+C or Return.
- (bool)paste:(NSString *)text {
    RSPasteboard *clip = [RSPasteboard backup:NSPasteboard.generalPasteboard];
    NSRange selected;
    self.issue = @"Выделение изменилось";
    if (!_original || ![self selection:&selected] || !NSEqualRanges(selected, _verified)
        || ![[self read:selected] isEqualToString:_original]) return false;
    if (!clip) {
        self.issue = @"Буфер обмена недоступен";
        return [self typeUnicode:text];
    }
    self.issue = @"Редактор не подтвердил вставку";
    CGEventRef down = CGEventCreateKeyboardEvent(NULL, kVK_ANSI_V, true);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL, kVK_ANSI_V, false);
    bool success = false;
    @try {
        if (down && up && [clip put:text] && [self isCurrent] && clip.unchanged) {
            CGEventSetFlags(down, kCGEventFlagMaskCommand);
            CGEventSetFlags(up, kCGEventFlagMaskCommand);
            CGEventPostToPid(_pid, down);
            CGEventPostToPid(_pid, up);
            // Wait for the renderer to consume the paste before restoring
            // the clipboard. Never retry a paste whose result is uncertain.
            for (int attempt = 0; attempt < 30; ++attempt) {
                usleep(10000);
                if (![self isCurrent]) break;
                if ([[self read:selected] isEqualToString:text]) {
                    success = true;
                    break;
                }
            }
        }
    } @finally {
        [clip restore];
        if (down) CFRelease(down);
        if (up) CFRelease(up);
    }
    return success;
}

// For editable controls exposing a writable selection but no AXSelectedText
// setter, send Unicode directly to that process. Never send Return or Tab.
- (bool)typeUnicode:(NSString *)text {
    if (text.length > 256 || [text rangeOfCharacterFromSet:
        NSCharacterSet.controlCharacterSet].location != NSNotFound) return false;
    NSRange range;
    if (![self selection:&range] || range.length != text.length) return false;
    CGEventRef down = CGEventCreateKeyboardEvent(NULL, 0, true);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL, 0, false);
    if (down && up) {
        CGEventSetFlags(down, 0);
        CGEventSetFlags(up, 0);
        for (NSUInteger offset = 0; offset < text.length;) {
            // Keep each Unicode payload within the CGEvent limit.
            NSUInteger n = MIN(20, text.length - offset);
            unichar buffer[20];
            [text getCharacters:buffer range:NSMakeRange(offset, n)];
            if (CFStringIsSurrogateHighCharacter(buffer[n-1])) n--;
            CGEventKeyboardSetUnicodeString(down, (UniCharCount)n, buffer);
            CGEventKeyboardSetUnicodeString(up, (UniCharCount)n, buffer);
            CGEventPostToPid(_pid, down);
            CGEventPostToPid(_pid, up);
            offset += n;
        }
    }
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    for (int attempt = 0; attempt < 5; attempt++) {
        usleep(10000);
        if (![self isCurrent]) break;
        if ([[self read:range] isEqualToString:text]) return true;
    }
    return false;
}

- (bool)replace:(NSString *)text {
    if (![self isCurrent]) return false;
    if (_preview) {
        _preview.accessibilitySelectedText = text;
        return true;
    }
    if (_webEditor) return [self paste:text];
    if (!_canSetText) return [self typeUnicode:text];
    return AXUIElementSetAttributeValue(_element, kAXSelectedTextAttribute,
                                        (__bridge CFStringRef)text) == kAXErrorSuccess;
}
@end

bool rs_selection(void *field, NSRange *range) {
    return [(__bridge RSField *)field selection:range];
}

bool rs_read(void *field, NSRange range, unichar *output) {
    NSString *text = [(__bridge RSField *)field readForEdit:range];
    if (!text || text.length != range.length) return false;
    [text getCharacters:output range:NSMakeRange(0, range.length)];
    return true;
}

bool rs_select(void *field, NSRange range) {
    return [(__bridge RSField *)field select:range];
}

bool rs_replace(void *field, const unichar *text, NSUInteger len) {
    return [(__bridge RSField *)field replace:[NSString stringWithCharacters:text length:len]];
}

static NSString *identifier(TISInputSourceRef source) {
    return (__bridge NSString *)TISGetInputSourceProperty(source, kTISPropertyInputSourceID);
}

bool rs_is_russian(void) {
    TISInputSourceRef source = TISCopyCurrentKeyboardLayoutInputSource();
    if (!source) return false;
    bool result = [identifier(source) hasPrefix:@"com.apple.keylayout.Russian"];
    CFRelease(source);
    return result;
}

bool rs_switch_layout(bool russian) {
    NSArray *sources = CFBridgingRelease(TISCreateInputSourceList(NULL, false));
    NSArray *preferred = russian ? @[@"com.apple.keylayout.Russian"] :
        @[@"com.apple.keylayout.US", @"com.apple.keylayout.ABC"];
    for (NSString *name in preferred) {
        for (id object in sources) {
            TISInputSourceRef source = (__bridge TISInputSourceRef)object;
            if ([identifier(source) isEqualToString:name]) {
                return TISSelectInputSource(source) == noErr;
            }
        }
    }
    return false;
}
