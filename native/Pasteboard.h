#import <AppKit/AppKit.h>

// An in-memory backup for a single paste. The change count protects anything
// the user may have copied while the receiving editor was processing Cmd+V.
@interface RSPasteboard : NSObject
+ (instancetype)backup:(NSPasteboard *)board;
- (BOOL)put:(NSString *)text;
- (BOOL)unchanged;
- (NSString *)takeTextCopy;
- (BOOL)containsTable;
- (void)restore;
@end
