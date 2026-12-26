#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>

enum { RSCancel, RSDown, RSUp };
extern bool rust_event(uint8_t kind, uint16_t code, double at);
extern int32_t rust_correct(void *field, bool switchLayout);

// Bound to the focused control for a single operation, on the main thread.
@interface RSField : NSObject
@property(copy) NSString *issue;
+ (instancetype)focused;
+ (instancetype)preview:(NSTextView *)view;
@end

bool rs_selection(void *field, NSRange *range);
bool rs_read(void *field, NSRange range, unichar *output);
bool rs_select(void *field, NSRange range);
bool rs_replace(void *field, const unichar *text, NSUInteger len);
bool rs_is_russian(void);
bool rs_switch_layout(bool russian);
bool rs_test(void);
void rs_run(void);
