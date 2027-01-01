#import "Switcher.h"
#import "Pasteboard.h"

static id attribute(AXUIElementRef element, CFStringRef name) {
    CFTypeRef value = NULL;
    AXUIElementCopyAttributeValue(element, name, &value);
    return CFBridgingRelease(value);
}

// Floating panels can own the keyboard while the app underneath stays active.
// Get only focus metadata here. Do not query the value of the control.
id rs_system_focus(void) {
    AXUIElementRef system = AXUIElementCreateSystemWide();
    if (!system) return nil;
    id focused = attribute(system, kAXFocusedUIElementAttribute);
    if (!focused) focused = attribute(system, kAXFocusedApplicationAttribute);
    CFRelease(system);
    return focused;
}

pid_t rs_focus_pid(id element) {
    AXUIElementRef node = (__bridge AXUIElementRef)element;
    pid_t pid = 0;
    if (node && CFGetTypeID(node) == AXUIElementGetTypeID() &&
        AXUIElementGetPid(node, &pid) == kAXErrorSuccess && pid > 0) return pid;
    return 0;
}

static BOOL chromiumHost(NSString *bundle) {
    return [bundle isEqual:@"com.openai.codex"] || [bundle isEqual:@"com.google.Chrome"];
}

static BOOL isRenderer(pid_t owner, pid_t host) {
    if (owner <= 0 || owner == host || host <= 0) return NO;
    NSString *bundle = [NSRunningApplication runningApplicationWithProcessIdentifier:host].bundleIdentifier;
    if (!chromiumHost(bundle)) return NO;
    NSString *helper = [NSRunningApplication runningApplicationWithProcessIdentifier:owner].bundleIdentifier;
    if ([bundle isEqual:@"com.google.Chrome"]) return [helper isEqual:@"com.google.Chrome.helper.renderer"];
    return [helper hasPrefix:@"com.openai.codex.helper."];
}

pid_t rs_input_pid(NSEvent *event, id element, pid_t front) {
    pid_t owner = rs_focus_pid(element);
    if (event.CGEvent) {
        int64_t target = CGEventGetIntegerValueField(event.CGEvent, kCGEventTargetUnixProcessID);
        // The global AX object can lag behind a freshly opened search panel.
        // Only use a differing event target for Spotlight, never an arbitrary PID.
        if (target > 0 && target <= INT_MAX && target != (owner ?: front) &&
            [[NSRunningApplication runningApplicationWithProcessIdentifier:(pid_t)target].bundleIdentifier
                isEqual:@"com.apple.Spotlight"]) return (pid_t)target;
    }
    // A renderer can own the AX node while keyboard shortcuts (including
    // Paste) must be sent to the host. A separate panel keeps its own PID.
    return isRenderer(owner, front) ? front : (owner ?: front);
}

static bool writable(AXUIElementRef element, CFStringRef name) {
    Boolean yes = false;
    return AXUIElementIsAttributeSettable(element, name, &yes) == kAXErrorSuccess && yes;
}

static bool validRange(NSRange range) {
    return range.location < LONG_MAX && range.length <= LONG_MAX - range.location;
}

// A contenteditable area can expose selection but no writable AXValue.
// Inspect its accessibility ancestors, independent of the host application.
static bool insideWebArea(AXUIElementRef element) {
    id node = (__bridge id)element;
    for (int depth = 0; node && depth < 32; ++depth) {
        if (CFGetTypeID((__bridge CFTypeRef)node) != AXUIElementGetTypeID()) break;
        AXUIElementRef current = (__bridge AXUIElementRef)node;
        id role = attribute(current, kAXRoleAttribute);
        if ([role isEqual:@"AXWebArea"]) return true;
        if (!role || [role isEqual:@"AXWindow"] || [role isEqual:@"AXApplication"]) break;
        node = attribute(current, kAXParentAttribute);
    }
    return false;
}

static bool hasTextRange(id focused) {
    return focused && CFGetTypeID((__bridge CFTypeRef)focused) == AXUIElementGetTypeID() &&
           attribute((__bridge AXUIElementRef)focused, kAXSelectedTextRangeAttribute) != nil;
}

static BOOL protectedField(id focused) {
    if (!rs_focus_pid(focused)) return NO;
    AXUIElementRef node = (__bridge AXUIElementRef)focused;
    return [attribute(node, kAXSubroleAttribute) isEqual:(__bridge NSString *)kAXSecureTextFieldSubrole] ||
           [attribute(node, CFSTR("AXProtectedContent")) isEqual:@YES];
}

static BOOL usableRange(id focused) {
    if (!hasTextRange(focused)) return NO;
    // The web document itself can expose a selection before its editor loads.
    return ![attribute((__bridge AXUIElementRef)focused, kAXRoleAttribute) isEqual:@"AXWebArea"];
}

static uint64_t inputCount(void) {
    return (uint64_t)CGEventSourceCounterForEventType(kCGEventSourceStateCombinedSessionState, kCGEventKeyDown)
        + CGEventSourceCounterForEventType(kCGEventSourceStateCombinedSessionState, kCGEventLeftMouseDown)
        + CGEventSourceCounterForEventType(kCGEventSourceStateCombinedSessionState, kCGEventRightMouseDown);
}

static BOOL requestEditor(AXUIElementRef app, pid_t pid) {
    BOOL manual = AXUIElementSetAttributeValue(app, CFSTR("AXManualAccessibility"),
                                              kCFBooleanTrue) == kAXErrorSuccess;
    NSRunningApplication *live = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    NSString *bundle = live.bundleIdentifier;
    if (!chromiumHost(bundle)) return manual;
    // Chromium's enhanced accessibility request is reference-counted.
    // Request it at most once per running instance, never on every tap.
    static NSMutableDictionary<NSString *, NSRunningApplication *> *requested;
    if (!requested) requested = [NSMutableDictionary dictionary];
    if ([requested[bundle] isEqual:live]) return YES;
    if (AXUIElementSetAttributeValue(app, CFSTR("AXEnhancedUserInterface"),
                                     kCFBooleanTrue) == kAXErrorSuccess) {
        requested[bundle] = live;
        return YES;
    }
    return manual;
}

static id axRange(NSRange range) {
    CFRange value = CFRangeMake((CFIndex)range.location, (CFIndex)range.length);
    return CFBridgingRelease(AXValueCreate(kAXValueCFRangeType, &value));
}

@implementation RSField {
    AXUIElementRef _app;
    AXUIElementRef _element;
    pid_t _pid;
    BOOL _systemFocus, _panel;
    NSTextView *_preview;
    bool _canSetText;
    bool _canSelect;
    NSRange _verified;
    NSString *_original;
}

+ (instancetype)preview:(NSTextView *)view {
    RSField *field = [self new];
    field->_preview = view;
    return field;
}

+ (instancetype)focusedIn:(pid_t)pid systemElement:(id)systemElement issue:(NSString **)issue {
    *issue = @"Нет доступа к полю";
    if (!AXIsProcessTrusted() || pid <= 0 || pid == getpid()) return nil;
    if (IsSecureEventInputEnabled()) { *issue = @"Защищённый ввод"; return nil; }
    RSField *field = [self new];
    field->_pid = pid;
    field->_app = AXUIElementCreateApplication(pid);
    if (!field->_app) return nil;
    AXUIElementSetMessagingTimeout(field->_app, 0.18);
    field->_panel = pid != NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    id focused = nil;
    uint64_t initial = inputCount();
    for (int attempt = 0; attempt < 14; ++attempt) {
        if (attempt) {
            usleep(20000);
            if (IsSecureEventInputEnabled() || inputCount() != initial ||
                NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != pid) {
                *issue = @"Ввод или фокус изменился";
                return nil;
            }
            systemElement = rs_system_focus();
        }
        pid_t owner = rs_focus_pid(systemElement);
        if (owner && owner != pid && !isRenderer(owner, pid)) {
            if (!field->_panel) { *issue = @"Фокус перешёл в другое приложение"; return nil; }
            systemElement = nil;
        }
        if (systemElement) AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)systemElement, 0.18);
        // Keep system focus authoritative for panels. For normal apps, the
        // app's own focus can resolve a document or wrapper to its editor.
        id appElement = field->_panel && usableRange(systemElement) ? nil :
            attribute(field->_app, kAXFocusedUIElementAttribute);
        if (protectedField(systemElement) || protectedField(appElement)) {
            *issue = @"Защищённое поле";
            return nil;
        }
        if (usableRange(appElement)) {
            focused = appElement;
            break;
        }
        if (usableRange(systemElement)) {
            focused = systemElement;
            field->_systemFocus = YES;
            break;
        }
        *issue = @"Редактор не передал позицию курсора";
        if (field->_panel) return nil;
        if (!attempt && !requestEditor(field->_app, pid)) return nil;
    }
    if (!focused) return nil;
    pid_t owner = rs_focus_pid(focused);
    if (owner != pid && !isRenderer(owner, pid)) return nil;
    *issue = @"Поле недоступно для редактирования";
    AXUIElementRef element = (AXUIElementRef)CFBridgingRetain(focused);
    field->_element = element;
    AXUIElementSetMessagingTimeout(element, 0.18);
    if ([attribute(element, kAXEnabledAttribute) isEqual:@NO]
        || [attribute(element, CFSTR("AXReadOnly")) isEqual:@YES]) return nil;
    id editable = attribute(element, CFSTR("AXEditable"));
    if ([editable isEqual:@NO]) return nil;
    id ranges = attribute(element, kAXSelectedTextRangesAttribute);
    if ([ranges isKindOfClass:NSArray.class] && [ranges count] > 1) return nil;
    field->_canSetText = writable(element, kAXSelectedTextAttribute);
    field->_canSelect = writable(element, kAXSelectedTextRangeAttribute);
    if (!field->_canSetText && ![editable isEqual:@YES]) {
        id role = attribute(element, kAXRoleAttribute);
        bool textControl = role && [@[@"AXTextField", @"AXTextArea", @"AXComboBox"] containsObject:role];
        if (!textControl || (!writable(element, kAXValueAttribute) && !insideWebArea(element))) return nil;
    }
    if (inputCount() != initial) { *issue = @"Ввод изменился"; return nil; }
    *issue = nil;
    return field;
}

- (void)dealloc {
    if (_element) CFRelease(_element);
    if (_app) CFRelease(_app);
}

- (bool)isCurrent {
    if (_preview) return _preview.isEditable;
    if (IsSecureEventInputEnabled()) return false;
    id system = rs_system_focus();
    if (_systemFocus) return system && CFEqual((__bridge CFTypeRef)system, _element);
    if (_panel) {
        // No system-wide text range: require explicit keyboard focus on the
        // panel's own element. Never fall through to the underlying app.
        if (![attribute(_element, kAXFocusedAttribute) isEqual:@YES]) return false;
    } else {
        pid_t owner = rs_focus_pid(system);
        if (NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != _pid ||
            (owner && owner != _pid && !isRenderer(owner, _pid))) return false;
    }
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
    if (!_preview && text) {
        _verified = range;
        _original = [text copy];
    }
    return text;
}

- (bool)select:(NSRange)range {
    if (![self isCurrent]) return false;
    if (_preview) {
        _preview.accessibilitySelectedTextRange = range;
        return true;
    }
    if (!_canSelect) { self.issue = @"Редактор не разрешил выделить слово"; return false; }
    AXError status = AXUIElementSetAttributeValue(_element, kAXSelectedTextRangeAttribute,
                                                 (__bridge CFTypeRef)axRange(range));
    if (status != kAXErrorSuccess) return false;
    // Chromium applies the selection in its renderer, then publishes the
    // updated AX range asynchronously. An immediate read sees the old caret.
    for (int attempt = 0; attempt < 18; ++attempt) {
        NSRange actual;
        if (![self selection:&actual]) break;
        if (NSEqualRanges(actual, range)) return true;
        usleep(8000);
    }
    self.issue = @"Редактор не подтвердил выделение";
    return false;
}

- (bool)stillSelected {
    NSRange selected;
    return _original && _verified.length > 0 && [self selection:&selected] &&
           NSEqualRanges(selected, _verified) && [[self read:selected] isEqualToString:_original];
}

// A paste is allowed only while the same field still selects the original text.
- (bool)paste:(NSString *)text {
    RSPasteboard *clip = [RSPasteboard backup:NSPasteboard.generalPasteboard];
    self.issue = @"Выделение изменилось";
    if (![self stillSelected]) return false;
    if (!clip) {
        self.issue = @"Буфер обмена недоступен";
        return [self typeUnicode:text];
    }
    self.issue = @"Редактор не подтвердил вставку";
    CGEventRef down = CGEventCreateKeyboardEvent(NULL, kVK_ANSI_V, true);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL, kVK_ANSI_V, false);
    bool success = false;
    @try {
        if (down && up && [clip put:text] && [self stillSelected] && clip.unchanged) {
            CGEventSetFlags(down, kCGEventFlagMaskCommand);
            CGEventSetFlags(up, kCGEventFlagMaskCommand);
            CGEventSetIntegerValueField(down, kCGEventSourceUserData, ReplayTag);
            CGEventSetIntegerValueField(up, kCGEventSourceUserData, ReplayTag);
            CGEventPostToPid(_pid, down);
            CGEventPostToPid(_pid, up);
            // Wait for the renderer to consume the paste before restoring
            // the clipboard. Never retry a paste whose result is uncertain.
            for (int attempt = 0; attempt < 30; ++attempt) {
                usleep(10000);
                if (![self isCurrent]) break;
                if ([[self read:_verified] isEqualToString:text]) {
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
    if (![self stillSelected] || _verified.length != text.length) return false;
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
        if ([[self read:_verified] isEqualToString:text]) return true;
    }
    return false;
}

- (bool)replace:(NSString *)text {
    if (![self isCurrent]) return false;
    if (_preview) {
        _preview.accessibilitySelectedText = text;
        return true;
    }
    self.issue = @"Выделение изменилось";
    if (text.length != _verified.length || ![self stillSelected]) return false;
    if (_canSetText) {
        AXError status = AXUIElementSetAttributeValue(_element, kAXSelectedTextAttribute,
                                                     (__bridge CFStringRef)text);
        // Some editors report success before applying an edit, or ignore it.
        // Confirm the actual text before switching layouts or trying paste.
        int attempts = (status == kAXErrorSuccess || status == kAXErrorCannotComplete) ? 16 : 1;
        for (int i = 0; i < attempts; ++i) {
            if (i) usleep(10000);
            if (![self isCurrent]) return false;
            NSString *actual = [self read:_verified];
            if ([actual isEqualToString:text]) return true;
            if (![actual isEqualToString:_original]) return false;
        }
        // A timed-out request may still be in flight. Never submit it twice.
        if (status == kAXErrorCannotComplete) {
            self.issue = @"Редактор не подтвердил замену";
            return false;
        }
    }
    if (![self stillSelected]) return false;
    return [self paste:text];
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
