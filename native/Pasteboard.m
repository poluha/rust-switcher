#import "Pasteboard.h"

@implementation RSPasteboard {
    NSPasteboard *_board;
    NSInteger _expected;
    NSArray<NSPasteboardItem *> *_items;
    BOOL _written;
}

+ (instancetype)backup:(NSPasteboard *)board {
    RSPasteboard *snapshot = [self new];
    snapshot->_board = board;
    snapshot->_expected = board.changeCount;
    NSMutableArray *saved = [NSMutableArray array];
    NSArray *items = board.pasteboardItems;
    if (!items) return nil;
    NSUInteger remaining = 64 * 1024 * 1024;
    for (NSPasteboardItem *item in items) {
        NSPasteboardItem *copy = [NSPasteboardItem new];
        if (!item.types.count) return nil;
        for (NSPasteboardType type in item.types) {
            // Don't take ownership of file promises or password-manager data.
            if ([type containsString:@"filepromise"] || [type isEqual:@"org.nspasteboard.ConcealedType"]) return nil;
            NSData *data = [item dataForType:type];
            if (!data || data.length > remaining || ![copy setData:data forType:type]) return nil;
            remaining -= data.length;
        }
        [saved addObject:copy];
    }
    snapshot->_items = saved;
    return snapshot.unchanged ? snapshot : nil;
}

- (BOOL)unchanged {
    return _board.changeCount == _expected;
}

// Require one new item with a plain-text representation. Do not adopt a newer clipboard
// write or use the previous contents if Copy didn't produce anything.
- (NSString *)takeTextCopy {
    if (_board.changeCount != _expected + 1) return nil;
    NSArray<NSPasteboardItem *> *items = _board.pasteboardItems;
    if (items.count != 1 || ![items.firstObject.types containsObject:NSPasteboardTypeString] ||
        [items.firstObject.types containsObject:@"org.nspasteboard.ConcealedType"]) return nil;
    NSString *text = [items.firstObject stringForType:NSPasteboardTypeString];
    if (!text || _board.changeCount != _expected + 1) return nil;
    ++_expected;
    _written = YES;
    return text;
}

// A spreadsheet can put a whole cell or range on the clipboard, even when
// its plain-text representation looks exactly like an in-cell selection.
- (BOOL)containsTable {
    if (!self.unchanged) return YES;
    NSPasteboardItem *item = _board.pasteboardItems.firstObject;
    if (![item.types containsObject:NSPasteboardTypeHTML]) return NO;
    NSString *html = [item stringForType:NSPasteboardTypeHTML];
    if (!html || html.length > 1024 * 1024) return YES;
    for (NSString *marker in @[@"<table", @"<td", @"<tr", @"xslData;", @"xlData;"]) {
        if ([html rangeOfString:marker options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    }
    return NO;
}

- (BOOL)put:(NSString *)text {
    NSPasteboardItem *item = [NSPasteboardItem new];
    if (![item setString:text forType:NSPasteboardTypeString] ||
        ![item setData:NSData.data forType:@"org.nspasteboard.TransientType"] || !self.unchanged) return NO;
    _expected = [_board clearContents];
    _written = YES;
    if (![_board writeObjects:@[item]]) {
        [self restore];
        return NO;
    }
    _expected = _board.changeCount;
    return YES;
}

- (void)restore {
    if (!_written || !self.unchanged) return;
    _written = NO;
    [_board clearContents];
    if (_items.count) [_board writeObjects:_items];
}
@end
