#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>

enum { RSCancel, RSDown, RSUp };
extern bool rust_event(uint8_t kind, uint16_t code, double at);
extern int32_t rust_correct(void *field, bool switchLayout);

// Bound to the focused control for a single operation, on the main thread.
@interface RSField : NSObject
@property(copy) NSString *issue;
+ (instancetype)focusedIn:(pid_t)pid systemElement:(id)element issue:(NSString **)issue;
+ (instancetype)preview:(NSTextView *)view;
@end

id rs_system_focus(void);
pid_t rs_focus_pid(id element);
pid_t rs_input_pid(NSEvent *event, id element, pid_t front);
NSString *rs_sheet_correction(NSRunningApplication *front, id focus, BOOL change);

bool rs_selection(void *field, NSRange *range);
bool rs_read(void *field, NSRange range, unichar *output);
bool rs_select(void *field, NSRange range);
bool rs_replace(void *field, const unichar *text, NSUInteger len);
bool rs_is_russian(void);
bool rs_switch_layout(bool russian);
bool rs_test(void);
void rs_run(void);

extern NSUInteger rust_suffix_start(const unichar *data, NSUInteger length);
extern uint16_t rust_terminal_key(uint16_t input);

@interface RSTerminal : NSObject
+ (BOOL)supports:(NSString *)identifier;
- (void)reset;
- (void)expire;
- (void)observe:(NSEvent *)event inApp:(NSRunningApplication *)front;
- (int)correct:(NSRunningApplication *)front switchLayout:(BOOL)change;
@end

extern int32_t rust_convert_line(unichar *data, NSUInteger length, bool russian);
@interface RSWarpSelection : NSObject
- (int)correctIn:(pid_t)pid context:(NSArray *)context switchLayout:(BOOL)change;
@end
static const int64_t ReplayTag = 0x52535445524d;
NSArray *rs_terminal_focus(pid_t pid, BOOL checkSelection);
bool rs_terminal_active(pid_t pid);
