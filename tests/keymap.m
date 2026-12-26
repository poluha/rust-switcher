// Print the actual 47 ANSI key pairs with and without Shift. This reads the
// Apple layouts directly, without changing the user's current input source.
#import <Carbon/Carbon.h>
#import <Foundation/Foundation.h>

static NSString *keys(TISInputSourceRef source) {
    CFDataRef data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData);
    if (!data) return nil;
    const UCKeyboardLayout *layout = (const UCKeyboardLayout *)CFDataGetBytePtr(data);
    NSMutableString *result = [NSMutableString string];
    for (int shift = 0; shift < 2; shift++) {
        for (UInt16 key = 0; key <= kVK_ANSI_Grave; key++) {
            if (key == kVK_ISO_Section || key == kVK_Return || key == kVK_Tab || key == kVK_Space) continue;
            UniChar out[8];
            UniCharCount length = 0;
            UInt32 state = 0;
            OSStatus status = UCKeyTranslate(layout, key, kUCKeyActionDown, shift ? shiftKey >> 8 : 0,
                40, kUCKeyTranslateNoDeadKeysMask, &state, 8, &length, out);
            if (status != noErr || length != 1) return nil;
            [result appendFormat:@"%C", out[0]];
        }
    }
    return result;
}

int main(void) {
    @autoreleasepool {
        for (NSString *identifier in @[@"com.apple.keylayout.US", @"com.apple.keylayout.Russian"]) {
            NSDictionary *filter = @{(__bridge NSString *)kTISPropertyInputSourceID:identifier};
            NSArray *list = CFBridgingRelease(TISCreateInputSourceList((__bridge CFDictionaryRef)filter, true));
            if (!list.count) return 1;
            NSString *chars = keys((__bridge TISInputSourceRef)list.firstObject);
            if (!chars) return 2;
            puts(chars.UTF8String);
        }
    }
}
