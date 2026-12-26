#import "../native/Pasteboard.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        // Never touch the general pasteboard in the test.
        NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
        [board clearContents];
        RSPasteboard *empty = [RSPasteboard backup:board];
        assert(empty && [empty put:@"тест"]);
        [empty restore];
        assert(!board.pasteboardItems.count);

        NSPasteboardItem *one = [NSPasteboardItem new], *two = [NSPasteboardItem new];
        NSData *bytes = [NSData dataWithBytes:"\x00\x01\xff" length:3];
        [one setString:@"Файл" forType:NSPasteboardTypeString];
        [one setData:bytes forType:@"local.test.bytes"];
        [two setString:@"second" forType:NSPasteboardTypeString];
        assert(([board writeObjects:@[one, two]]));
        RSPasteboard *backup = [RSPasteboard backup:board];
        assert([backup put:@"Привет"]);
        assert([[board stringForType:NSPasteboardTypeString] isEqual:@"Привет"]);
        [backup restore];
        NSArray<NSPasteboardItem *> *items = board.pasteboardItems;
        assert(items.count == 2);
        assert([[items[0] dataForType:@"local.test.bytes"] isEqual:bytes]);
        assert([[items[0] stringForType:NSPasteboardTypeString] isEqual:@"Файл"]);
        assert([[items[1] stringForType:NSPasteboardTypeString] isEqual:@"second"]);

        RSPasteboard *interrupted = [RSPasteboard backup:board];
        assert([interrupted put:@"Hello"]);
        [board clearContents];
        [board setString:@"new clipboard" forType:NSPasteboardTypeString];
        [interrupted restore];
        assert([[board stringForType:NSPasteboardTypeString] isEqual:@"new clipboard"]);

        RSPasteboard *stale = [RSPasteboard backup:board];
        [board clearContents];
        [board setString:@"newer" forType:NSPasteboardTypeString];
        assert(![stale put:@"stale replacement"]);
        [stale restore];
        assert([[board stringForType:NSPasteboardTypeString] isEqual:@"newer"]);
        [board clearContents];
        [board setData:NSData.data forType:@"org.nspasteboard.ConcealedType"];
        assert(![RSPasteboard backup:board]);
        assert([board.types containsObject:@"org.nspasteboard.ConcealedType"]);
        [board releaseGlobally];
        puts("Pasteboard tests passed");
    }
}
