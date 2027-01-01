#import "Switcher.h"
#import "Pasteboard.h"

// The R7 spreadsheet in Mail renders a cell on a canvas. In Safari the
// focused textarea is an input proxy. A sibling shows the formula bar.
static id value(id node, CFStringRef name) {
    if (!node || CFGetTypeID((__bridge CFTypeRef)node) != AXUIElementGetTypeID()) return nil;
    CFTypeRef result = NULL;
    AXUIElementCopyAttributeValue((__bridge AXUIElementRef)node, name, &result);
    return CFBridgingRelease(result);
}

static NSArray *items(id node) {
    id children = value(node, kAXChildrenAttribute);
    return [children isKindOfClass:NSArray.class] ? children : nil;
}

static NSURL *webURL(id url) {
    if ([url isKindOfClass:NSString.class]) url = [NSURL URLWithString:url];
    return [url isKindOfClass:NSURL.class] ? url : nil;
}

static BOOL mailEditor(id url) {
    NSURL *frame = webURL(url);
    return [frame.scheme.lowercaseString isEqual:@"https"] &&
        [frame.host.lowercaseString isEqual:@"docs.datacloudmail.ru"] &&
        [frame.path hasSuffix:@"/web-apps/apps/spreadsheeteditor/main/index.html"];
}

static BOOL allowed(id field) {
    return ![value(field, kAXSubroleAttribute) isEqual:@"AXSecureTextField"] &&
        ![value(field, CFSTR("AXProtectedContent")) isEqual:@YES] &&
        ![value(field, kAXEnabledAttribute) isEqual:@NO] &&
        ![value(field, CFSTR("AXReadOnly")) isEqual:@YES] &&
        ![value(field, CFSTR("AXEditable")) isEqual:@NO];
}

// The name box (e.g. A1) is disabled while editing. A selected cell alone
// must never be treated as an editable text selection.
static NSString *address(id box) {
    if (![value(box, kAXRoleAttribute) isEqual:@"AXTextField"] ||
        ![value(box, kAXEnabledAttribute) isEqual:@NO]) return nil;
    id text = value(box, kAXValueAttribute);
    if (![text isKindOfClass:NSString.class] || [text length] > 10 ||
        [text rangeOfString:@"^[A-Z]{1,3}[1-9][0-9]{0,6}$"
                   options:NSRegularExpressionSearch].location == NSNotFound) return nil;
    return text;
}

static NSString *formulaText(id bar) {
    id text = value(bar, kAXValueAttribute);
    if ([text isKindOfClass:NSString.class] && [text length]) return text;
    NSArray *children = items(bar);
    if (children.count != 1 || ![value(children.firstObject, kAXRoleAttribute) isEqual:@"AXStaticText"])
        return nil;
    text = value(children.firstObject, kAXValueAttribute);
    return [text isKindOfClass:NSString.class] ? text : nil;
}

static uint64_t activity(void) {
    uint64_t count = 0;
    static const CGEventType kinds[] = {kCGEventKeyDown, kCGEventLeftMouseDown, kCGEventRightMouseDown,
                                        kCGEventLeftMouseDragged, kCGEventScrollWheel};
    for (size_t i = 0; i < sizeof kinds / sizeof kinds[0]; ++i)
        count += CGEventSourceCounterForEventType(kCGEventSourceStateHIDSystemState, kinds[i]);
    return count;
}

static BOOL shortcut(pid_t pid, CGKeyCode code, CGEventFlags flags) {
    CGEventRef down = CGEventCreateKeyboardEvent(NULL, code, true);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL, code, false);
    BOOL ready = down && up;
    if (ready) {
        CGEventSetFlags(down, flags);
        CGEventSetFlags(up, flags);
        CGEventSetIntegerValueField(down, kCGEventSourceUserData, ReplayTag);
        CGEventSetIntegerValueField(up, kCGEventSourceUserData, ReplayTag);
        CGEventPostToPid(pid, down);
        CGEventPostToPid(pid, up);
    }
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    return ready;
}

static BOOL safeLine(NSString *text) {
    if (!text.length || text.length > 4096 ||
        [text rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
        [text rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location != NSNotFound) return NO;
    return ![[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] hasPrefix:@"="];
}

static BOOL matchesEdit(NSString *before, NSString *after, NSString *original, NSString *replacement) {
    if (!original.length || before.length != after.length || [before isEqual:after]) return NO;
    NSRange remaining = NSMakeRange(0, before.length);
    while (remaining.length >= original.length) {
        NSRange found = [before rangeOfString:original options:NSLiteralSearch range:remaining];
        if (found.location == NSNotFound) break;
        if ([[before stringByReplacingCharactersInRange:found withString:replacement] isEqual:after]) return YES;
        remaining = NSMakeRange(found.location + 1, before.length - found.location - 1);
    }
    return NO;
}

// Safari may expose the frame URL only on an ancestor. Never use a window
// title alone to authorize keyboard shortcuts.
static BOOL trusted(id frame) {
    NSURL *url = webURL(value(frame, kAXURLAttribute));
    if (mailEditor(url)) return YES;
    NSString *title = value(frame, kAXTitleAttribute);
    return [url.scheme.lowercaseString isEqual:@"https"] &&
        [url.host.lowercaseString isEqual:@"cloud.mail.ru"] &&
        [title isKindOfClass:NSString.class] && [title.lowercaseString containsString:@".xlsx / vk workdisk"];
}

static BOOL sameFocus(id app, id proxy, id original) {
    id system = rs_system_focus();
    if (![original isEqual:system]) return NO;
    id focused = value(app, kAXFocusedUIElementAttribute);
    return [proxy isEqual:focused] || [proxy isEqual:system];
}

static NSString *edit(pid_t pid, id app, id system, id proxy, id frame, id bar, id box, uint64_t initial, BOOL change) {
    NSString *cell = address(box);
    if (!cell) return @"Войдите в ячейку двойным щелчком";
    NSString *before = formulaText(bar);
    if (!safeLine(before)) return @"Нужна одна строка текста без формулы";
    BOOL (^current)(void) = ^BOOL{
        return !IsSecureEventInputEnabled() &&
            NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == pid &&
            sameFocus(app, proxy, system) && allowed(proxy) && allowed(bar) &&
            trusted(frame) && [cell isEqual:address(box)] &&
            activity() == initial;
    };
    BOOL (^unchanged)(void) = ^BOOL{
        return current() && [before isEqual:formulaText(bar)];
    };
    if (!unchanged()) return @"Фокус или ячейка изменились";
    RSPasteboard *clip = [RSPasteboard backup:NSPasteboard.generalPasteboard];
    if (!clip) return @"Буфер обмена недоступен";
    unichar buffer[4096];
    @try {
        // Copy an existing selection first. With no selection the editor
        // can leave the clipboard alone or publish an empty string.
        NSString *text = nil;
        BOOL automatic = NO;
        for (int pass = 0; pass < 2; ++pass) {
            if (!unchanged() || !clip.unchanged) return @"Ввод или буфер изменились";
            if (pass) {
                automatic = YES;
                if (!shortcut(pid, kVK_LeftArrow, kCGEventFlagMaskControl | kCGEventFlagMaskShift |
                        kCGEventFlagMaskNumericPad | kCGEventFlagMaskSecondaryFn)) return @"Не удалось выделить слово";
                usleep(35000);
                if (!unchanged() || !clip.unchanged) return @"Выделите текст внутри ячейки";
            }
            if (!shortcut(pid, kVK_ANSI_C, kCGEventFlagMaskCommand)) return @"Не удалось скопировать";
            for (int i = 0; i < 36 && clip.unchanged; ++i) usleep(5000);
            if (!clip.unchanged) {
                text = [clip takeTextCopy];
                if (!text) return @"Не удалось получить текст через ⌘C";
                if ([clip containsTable]) return @"Скопирована ячейка целиком";
                if (text.length) break;
            }
        }
        if (!text.length) return @"Редактор не передал выделение";
        if (!safeLine(text) || [before rangeOfString:text options:NSLiteralSearch].location == NSNotFound)
            return @"Выделение не совпало со строкой формул";
        NSString *word = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (automatic && [word rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet].location != NSNotFound)
            return @"Выделите слово вручную";
        [text getCharacters:buffer range:NSMakeRange(0, text.length)];
        NSUInteger start = automatic ? rust_suffix_start(buffer, text.length) : 0;
        int target = rust_convert_line(buffer + start, text.length - start, rs_is_russian());
        if (target <= 0) return @"Нет слова для замены";
        NSString *replacement = [NSString stringWithCharacters:buffer length:text.length];
        if (!unchanged() || ![clip put:replacement] || !unchanged() || !clip.unchanged ||
            !shortcut(pid, kVK_ANSI_V, kCGEventFlagMaskCommand)) return @"Вставка отменена";
        // Never repeat an unconfirmed paste. The formula bar updates asynchronously.
        for (int i = 0; i < 30; ++i) {
            usleep(10000);
            NSString *after = formulaText(bar);
            if (!after || [after isEqual:before]) continue;
            if (!current() || !matchesEdit(before, after, text, replacement)) break;
            if (change && rs_is_russian() != (target == 2) && !rs_switch_layout(target == 2))
                return @"Исправлено, раскладка не переключена";
            return @"Текст исправлен";
        }
        return @"Редактор не подтвердил вставку";
    } @finally {
        memset_s(buffer, sizeof buffer, 0, sizeof buffer);
        [clip restore];
    }
}

// The system-wide node may be a wrapper, and WebKit can insert unnamed
// groups between the input, the formula bar and the frame. Walk backwards
// from the actual input, stopping at the first two text controls.
static void preceding(id node, int depth, int *budget, id *bar, id *box) {
    if (*box || !depth || --*budget < 0) return;
    id role = value(node, kAXRoleAttribute);
    if ([role isEqual:@"AXTextArea"]) {
        if (!*bar) *bar = node;
    } else if ([role isEqual:@"AXTextField"]) {
        if (*bar) *box = node;
    } else if (![role isEqual:@"AXWebArea"] && ![role isEqual:@"AXButton"]) {
        for (id child in items(node).reverseObjectEnumerator) {
            preceding(child, depth - 1, budget, bar, box);
            if (*box || *budget <= 0) break;
        }
    }
}

static NSArray *pathToSheet(id node) {
    NSMutableArray *path = [NSMutableArray array];
    while (node && path.count < 32) {
        id role = value(node, kAXRoleAttribute);
        if (!role || [role isEqual:@"AXWindow"] || [role isEqual:@"AXApplication"]) break;
        [path addObject:node];
        if ([role isEqual:@"AXWebArea"] && trusted(node)) return path;
        node = value(node, kAXParentAttribute);
    }
    return nil;
}

NSString *rs_sheet_correction(NSRunningApplication *front, id focus, BOOL change) {
    if (![front.bundleIdentifier isEqual:@"com.apple.Safari"] || !focus ||
        !AXIsProcessTrusted() || IsSecureEventInputEnabled()) return nil;
    uint64_t initial = activity();
    pid_t pid = front.processIdentifier;
    id app = CFBridgingRelease(AXUIElementCreateApplication(pid));
    id input = value(app, kAXFocusedUIElementAttribute);
    NSArray *path = pathToSheet(input);
    if (![input isEqual:focus] && (!path || ![value(input, kAXRoleAttribute) isEqual:@"AXTextArea"]))
        path = pathToSheet(focus) ?: path;
    if (!path) {
        // If WebKit hasn't published the editor yet, suppress the ordinary
        // AX Paste path: selecting the proxy would duplicate the word.
        id window = value(app, kAXFocusedWindowAttribute);
        id title = value(window, kAXTitleAttribute);
        if ([title isKindOfClass:NSString.class] && [[title lowercaseString] containsString:@".xlsx / vk workdisk"] &&
            ![value(input, kAXRoleAttribute) isEqual:@"AXTextField"])
            return @"Safari не передал адрес редактора";
        return nil;
    }
    id proxy = path.firstObject;
    if (![value(proxy, kAXRoleAttribute) isEqual:@"AXTextArea"] || !allowed(proxy) || !allowed(focus))
        return @"Установите курсор внутри ячейки";
    id bar = nil, box = nil;
    int budget = 48;
    for (NSUInteger i = 1; i < path.count && !box && budget > 0; ++i) {
        NSArray *controls = items(path[i]);
        NSUInteger index = [controls indexOfObject:path[i - 1]];
        if (!controls || index == NSNotFound) continue;
        while (index && !box && budget > 0)
            preceding(controls[--index], 6, &budget, &bar, &box);
    }
    if (!bar || !allowed(bar)) return @"Строка формул недоступна";
    if (!box) return @"Не найдено поле адреса ячейки";
    return edit(pid, app, focus, proxy, path.lastObject, bar, box, initial, change);
}
