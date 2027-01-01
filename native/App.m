#import "Switcher.h"
#import <ServiceManagement/ServiceManagement.h>

static NSString *const SwitchAfter = @"SwitchAfterCorrection";
static NSString *const LoginTitle = @"Запускать при входе в систему";

static NSString *const TerminalMode = @"TerminalMode";
static NSString *const TerminalTitle = @"Исправлять текст в терминалах";

// Tap detection only needs event types. Any key, click, scroll, or
// additional modifier cancels the tap. Caps Lock may remain on.
static bool tapped(NSEvent *event) {
    if (event.type == NSEventTypeKeyDown && event.CGEvent &&
        CGEventGetIntegerValueField(event.CGEvent, kCGEventSourceUserData) == ReplayTag) return false;
    if (event.type == NSEventTypeFlagsChanged) {
        uint16_t key = event.keyCode;
        NSEventModifierFlags others = NSEventModifierFlagShift | NSEventModifierFlagControl |
            NSEventModifierFlagCommand | NSEventModifierFlagFunction;
        if ((key == kVK_Option || key == kVK_RightOption) && !(event.modifierFlags & others)) {
            return rust_event(event.modifierFlags & NSEventModifierFlagOption ? RSDown : RSUp,
                              key, event.timestamp);
        }
    }
    return rust_event(RSCancel, 0, event.timestamp);
}

static const NSEventMask Watch = NSEventMaskFlagsChanged | NSEventMaskKeyDown |
    NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown |
    NSEventMaskLeftMouseDragged | NSEventMaskRightMouseDragged | NSEventMaskScrollWheel;

@interface AppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property(strong) NSStatusItem *status;
@property(strong) NSMenuItem *pauseItem, *switchItem, *accessItem;
@property(strong) NSMenuItem *loginItem;
@property(strong) NSButton *loginCheck, *terminalCheck;
@property(strong) NSMenuItem *terminalItem;
@property(strong) RSTerminal *terminal;
@property(strong) NSWindow *window;
@property(strong) NSTextView *sample;
@property(strong) NSTextField *hint;
@property(strong) NSButton *action;
@property(strong) id localMonitor, globalMonitor;
@property(strong) NSMenuItem *lastAction;
@property BOOL paused, busy;
- (void)correct:(NSEvent *)globalEvent;
@end

@implementation AppDelegate

- (NSMenuItem *)item:(NSString *)name action:(SEL)action {
    NSMenuItem *item = [self.status.menu addItemWithTitle:name action:action keyEquivalent:@""];
    item.target = self;
    return item;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    [NSUserDefaults.standardUserDefaults registerDefaults:@{SwitchAfter: @YES}];
    self.status = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    self.status.menu = [NSMenu new];
    self.status.menu.delegate = self;
    self.lastAction = [self item:@"Rust Switcher" action:nil];
    [self item:@"Проверить работу…" action:@selector(showWindow:)];
    self.accessItem = [self item:@"Разрешить доступ…" action:@selector(access:)];
    [self.status.menu addItem:NSMenuItem.separatorItem];
    self.switchItem = [self item:@"Менять раскладку после исправления" action:@selector(toggleSwitch:)];
    self.loginItem = [self item:LoginTitle action:@selector(toggleLogin:)];
    self.terminalItem = [self item:TerminalTitle action:@selector(toggleTerminal:)];
    self.terminalItem.toolTip = @"Terminal, iTerm2 и Warp. Последнее слово или выделенная фраза Warp хранится в памяти 12 секунд после исправления. Повторное ⌥ продлевает срок. Терминал может не сообщить о скрытом вводе пароля.";
    self.pauseItem = [self item:@"Приостановить" action:@selector(togglePause:)];
    [self.status.menu addItem:NSMenuItem.separatorItem];
    [self item:@"Завершить Rust Switcher" action:@selector(quit:)].keyEquivalent = @"q";
    self.localMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:Watch handler:^NSEvent *(NSEvent *event) {
        [self.terminal reset];
        if (tapped(event)) [self correct:nil];
        return event;
    }];
    NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
    for (NSNotificationName name in @[NSWorkspaceDidDeactivateApplicationNotification,
            NSWorkspaceActiveSpaceDidChangeNotification, NSWorkspaceWillSleepNotification,
            NSWorkspaceSessionDidResignActiveNotification]) {
        [workspace addObserver:self selector:@selector(leaveContext:) name:name object:nil];
    }
    [self refresh];
    [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        [self.terminal expire];
        if (!self.paused && (self.globalMonitor != nil) != AXIsProcessTrusted()) [self refresh];
    }];
    if (!self.globalMonitor) [self showWindow:nil];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    (void)app; (void)visible;
    [self showWindow:nil];
    return YES;
}

- (void)quit:(id)sender { [NSApp terminate:sender]; }

- (void)togglePause:(id)sender {
    (void)sender;
    self.paused = !self.paused;
    [self refresh];
}

- (void)leaveContext:(NSNotification *)note {
    (void)note;
    [self.terminal reset];
    rust_event(RSCancel, 0, 0);
}

- (void)toggleTerminal:(id)sender {
    (void)sender;
    NSUserDefaults *settings = NSUserDefaults.standardUserDefaults;
    [settings setBool:![settings boolForKey:TerminalMode] forKey:TerminalMode];
    [self refresh];
}

- (void)toggleSwitch:(id)sender {
    (void)sender;
    NSUserDefaults *settings = NSUserDefaults.standardUserDefaults;
    [settings setBool:![settings boolForKey:SwitchAfter] forKey:SwitchAfter];
    [self refresh];
}

// macOS owns this setting. Never re-register at startup or override a change
// made in System Settings.
- (void)displayLoginStatus:(SMAppServiceStatus)status {
    BOOL pending = status == SMAppServiceStatusRequiresApproval;
    NSControlStateValue state = status == SMAppServiceStatusEnabled ? NSControlStateValueOn :
        pending ? NSControlStateValueMixed : NSControlStateValueOff;
    NSString *title = pending ? @"Разрешить автозапуск в настройках…" : LoginTitle;
    self.loginItem.title = title;
    self.loginItem.state = state;
    self.loginCheck.title = title;
    self.loginCheck.state = state;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    (void)menu;
    [self displayLoginStatus:SMAppService.mainAppService.status];
}

- (void)applicationDidBecomeActive:(NSNotification *)note {
    (void)note;
    if (self.window.isVisible) [self displayLoginStatus:SMAppService.mainAppService.status];
}

- (void)toggleLogin:(id)sender {
    (void)sender;
    SMAppService *service = SMAppService.mainAppService;
    SMAppServiceStatus before = service.status;
    NSError *error = nil;
    BOOL enabled = before == SMAppServiceStatusEnabled;
    if (before != SMAppServiceStatusRequiresApproval) {
        if (enabled) [service unregisterAndReturnError:&error];
        else [service registerAndReturnError:&error];
    }
    SMAppServiceStatus after = service.status;
    [self displayLoginStatus:after];
    if (after == SMAppServiceStatusRequiresApproval) {
        [SMAppService openSystemSettingsLoginItems];
    } else if (error || after == SMAppServiceStatusNotFound) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"Не удалось изменить автозапуск";
        alert.informativeText = error.localizedDescription ?:
            @"Перенесите Rust Switcher в папку «Программы» и запустите его оттуда.";
        [alert addButtonWithTitle:@"Открыть настройки…"];
        [alert addButtonWithTitle:@"Закрыть"];
        [NSApp activateIgnoringOtherApps:YES];
        if ([alert runModal] == NSAlertFirstButtonReturn) [SMAppService openSystemSettingsLoginItems];
    }
}

- (void)refresh {
    rust_event(RSCancel, 0, 0);
    [self.terminal reset];
    BOOL trusted = AXIsProcessTrusted();
    BOOL enabled = [NSUserDefaults.standardUserDefaults boolForKey:TerminalMode];
    self.terminalCheck.state = self.terminalItem.state = enabled;
    self.terminal = enabled && trusted && !self.paused ? [RSTerminal new] : nil;
    if (trusted && !self.paused) {
        if (!self.globalMonitor) {
            self.globalMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:Watch handler:^(NSEvent *event) {
                if (self.terminal && !self.busy)
                    [self.terminal observe:event inApp:NSWorkspace.sharedWorkspace.frontmostApplication];
                if (tapped(event)) [self correct:event];
            }];
        }
    } else if (self.globalMonitor) {
        [NSEvent removeMonitor:self.globalMonitor];
        self.globalMonitor = nil;
    }
    self.status.button.title = self.paused ? @"Я↔A Ⅱ" : self.globalMonitor ? @"Я↔A" : @"Я↔A !";
    self.status.button.toolTip = self.paused ? @"Rust Switcher приостановлен" :
        trusted ? @"Rust Switcher · Нажмите ⌥ для исправления" : @"Rust Switcher · Нужен доступ";
    self.switchItem.state = [NSUserDefaults.standardUserDefaults boolForKey:SwitchAfter];
    self.pauseItem.title = self.paused ? @"Возобновить" : @"Приостановить";
    self.accessItem.hidden = trusted && self.globalMonitor;
    self.hint.stringValue = self.paused ? @"Исправление приостановлено." :
        self.globalMonitor ? @"Готово. Можете закрыть окно. Меню Я↔A останется в строке меню." :
        trusted ? @"Не удалось подключить клавишу ⌥. Перезапустите Rust Switcher." :
        @"Для работы в других приложениях включите Rust Switcher в разделе «Универсальный доступ».";
    self.action.title = self.paused ? @"Возобновить" : trusted ? @"Готово" : @"Открыть настройки…";
    self.action.action = self.paused ? @selector(togglePause:) : trusted ? @selector(close:) : @selector(access:);
}

- (void)correct:(NSEvent *)globalEvent {
    BOOL local = globalEvent == nil;
    if (self.paused || self.busy) return;
    if (local && (!self.window.isKeyWindow || self.window.firstResponder != self.sample)) return;
    self.busy = YES;
    @try {
        NSRunningApplication *front = local ? nil : NSWorkspace.sharedWorkspace.frontmostApplication;
        id focus = local ? nil : rs_system_focus();
        pid_t pid = local ? 0 : rs_input_pid(globalEvent, focus, front.processIdentifier);
        if (pid != front.processIdentifier) [self.terminal reset];
        BOOL change = !local && [NSUserDefaults.standardUserDefaults boolForKey:SwitchAfter];
        NSString *state = local ? nil : rs_sheet_correction(front, focus, change);
        if (state) {
            state = [@"Таблица · " stringByAppendingString:state];
        } else if (self.terminal && pid == front.processIdentifier && [RSTerminal supports:front.bundleIdentifier]) {
            int result = [self.terminal correct:front switchLayout:change];
            state = result == -2 ? @"Warp не подтвердил редактируемое выделение" :
                result == -3 ? @"Выделите одну строку без управляющих символов" :
                result == -4 ? @"Не удалось проверить меню Edit в Warp" :
                result == -5 ? @"Не удалось проверить меню Blocks в Warp" :
                result == -6 ? @"Warp не передал выделение" :
                result == -7 ? @"Повтор отменён, фраза в Warp изменилась" :
                result == 3 ? @"Замена выделения отправлена в Warp" :
                result == 1 ? @"Замена отправлена в терминал" :
                result == 2 ? @"Замена отправлена, раскладка не переключена" :
                result == 0 ? @"Сначала наберите слово в терминале" : @"Замена в терминале отменена";
        } else {
            NSString *issue = nil;
            RSField *field = local ? [RSField preview:self.sample] :
                [RSField focusedIn:pid systemElement:focus issue:&issue];
            int result = field ? rust_correct((__bridge void *)field, change) : -1;
            state = result == 1 ? @"Текст исправлен" : result == 2 ? @"Исправлено, раскладка не переключена" :
                result == 0 ? @"Нет слова для замены" : field.issue ?: (field ? @"Редактор отклонил замену" : issue);
            if (!local && [[NSRunningApplication runningApplicationWithProcessIdentifier:pid].bundleIdentifier
                    isEqual:@"com.apple.Spotlight"]) state = [@"Spotlight · " stringByAppendingString:state];
        }
        self.lastAction.title = [@"⌥  " stringByAppendingString:state];
        self.status.button.toolTip = self.lastAction.title;
        if (self.window.isVisible && self.globalMonitor) self.hint.stringValue = self.lastAction.title;
    } @finally {
        self.busy = NO;
    }
}

- (void)access:(id)sender {
    (void)sender;
    NSDictionary *options = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:
        @"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
}

- (void)close:(id)sender { (void)sender; [self.window close]; }

- (void)showWindow:(id)sender {
    (void)sender;
    if (!self.window) [self makeWindow];
    [self displayLoginStatus:SMAppService.mainAppService.status];
    [self refresh];
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self.window makeFirstResponder:self.sample];
    self.sample.selectedRange = NSMakeRange(self.sample.string.length, 0);
}

- (void)makeWindow {
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 460, 356)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
        backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"Rust Switcher";
    self.window.releasedWhenClosed = NO;
    NSView *body = self.window.contentView;
    NSTextField *title = [NSTextField labelWithString:@"Исправление по клавише ⌥ Option"];
    title.font = [NSFont boldSystemFontOfSize:20];
    title.frame = NSMakeRect(24, 304, 414, 28);
    [body addSubview:title];
    NSTextField *intro = [NSTextField wrappingLabelWithString:
        @"Коротко нажмите ⌥, чтобы получить «Привет».\nЕсли выделить текст, изменится только выделение."];
    intro.frame = NSMakeRect(24, 253, 414, 42);
    [body addSubview:intro];

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(24, 198, 412, 52)];
    scroll.borderType = NSBezelBorder;
    scroll.hasVerticalScroller = YES;
    self.sample = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, scroll.contentSize.width, scroll.contentSize.height)];
    self.sample.verticallyResizable = YES;
    self.sample.autoresizingMask = NSViewWidthSizable;
    self.sample.textContainer.widthTracksTextView = YES;
    self.sample.textContainerInset = NSMakeSize(8, 10);
    self.sample.richText = NO;
    self.sample.allowsUndo = YES;
    self.sample.automaticSpellingCorrectionEnabled = NO;
    self.sample.automaticQuoteSubstitutionEnabled = NO;
    self.sample.font = [NSFont systemFontOfSize:19];
    self.sample.string = @"Ghbdtn";
    scroll.documentView = self.sample;
    [body addSubview:scroll];
    self.loginCheck = [NSButton checkboxWithTitle:LoginTitle target:self action:@selector(toggleLogin:)];
    self.loginCheck.allowsMixedState = YES;
    self.loginCheck.frame = NSMakeRect(23, 158, 414, 26);
    [body addSubview:self.loginCheck];
    self.terminalCheck = [NSButton checkboxWithTitle:TerminalTitle target:self action:@selector(toggleTerminal:)];
    self.terminalCheck.frame = NSMakeRect(23, 124, 414, 26);
    self.terminalCheck.toolTip = self.terminalItem.toolTip;
    [body addSubview:self.terminalCheck];
    self.hint = [NSTextField wrappingLabelWithString:@""];
    self.hint.textColor = NSColor.secondaryLabelColor;
    self.hint.frame = NSMakeRect(24, 62, 412, 49);
    [body addSubview:self.hint];
    self.action = [NSButton buttonWithTitle:@"" target:self action:nil];
    self.action.bezelStyle = NSBezelStyleRounded;
    self.action.frame = NSMakeRect(245, 17, 197, 34);
    [body addSubview:self.action];
}
@end

void rs_run(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime)) AppDelegate *delegate = [AppDelegate new];
        app.delegate = delegate;
        [app run];
    }
}

bool rs_test(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        AppDelegate *delegate = [AppDelegate new];
        [delegate makeWindow];
        // Check the menu and window without touching the user's login items.
        delegate.loginItem = [[NSMenuItem alloc] initWithTitle:LoginTitle action:NULL keyEquivalent:@""];
        for (NSNumber *status in @[@(SMAppServiceStatusEnabled), @(SMAppServiceStatusRequiresApproval),
                                    @(SMAppServiceStatusNotRegistered), @(SMAppServiceStatusNotFound)]) {
            [delegate displayLoginStatus:status.integerValue];
            NSControlStateValue expected = status.integerValue == SMAppServiceStatusEnabled ? 1 :
                status.integerValue == SMAppServiceStatusRequiresApproval ? -1 : 0;
            if (delegate.loginCheck.state != expected || delegate.loginItem.state != expected ||
                ![delegate.loginItem.title isEqual:delegate.loginCheck.title]) return false;
        }
        NSTextView *view = delegate.sample;
        [delegate.window makeFirstResponder:view];
        RSField *field = [RSField preview:view];
        for (NSNumber *key in @[@(kVK_Option), @(kVK_RightOption)]) {
            for (int i = 0; i < 2; i++) {
                NSEvent *event = [NSEvent keyEventWithType:NSEventTypeFlagsChanged location:NSZeroPoint
                    modifierFlags:i ? 0 : NSEventModifierFlagOption timestamp:1 + i * .1
                    windowNumber:0 context:nil characters:@"" charactersIgnoringModifiers:@""
                    isARepeat:NO keyCode:key.unsignedShortValue];
                if (tapped(event) != (i == 1)) return false;
            }
        }
        view.string = @"☀️ Ghbdtn  ";
        NSRange initial = NSMakeRange(view.string.length, 0);
        view.selectedRange = initial;
        if (rust_correct((__bridge void *)field, false) != 1 ||
            ![view.string isEqualToString:@"☀️ Привет  "] || !NSEqualRanges(initial, view.selectedRange)) return false;
        if (!view.undoManager.canUndo) return false;
        [view.undoManager undo];
        if (![view.string isEqualToString:@"☀️ Ghbdtn  "]) return false;
        view.string = @"folkioюкг";
        initial = NSMakeRange(view.string.length, 0);
        view.selectedRange = initial;
        for (NSString *expected in @[@"folkio.ru", @"folkioюкг", @"folkio.ru"]) {
            if (rust_correct((__bridge void *)field, false) != 1 ||
                ![view.string isEqual:expected] || !NSEqualRanges(initial, view.selectedRange)) return false;
        }
        view.string = @"тест Руддщ цщкдв ещё";
        initial = NSMakeRange(5, 11);
        view.selectedRange = initial;
        if (rust_correct((__bridge void *)field, false) != 1 ||
            ![view.string isEqualToString:@"тест Hello world ещё"] || !NSEqualRanges(initial, view.selectedRange)) return false;
        return true;
    }
}
