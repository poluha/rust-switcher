// Build the application icon using only built-in macOS drawing primitives.
#import <AppKit/AppKit.h>

static NSColor *rgb(int code) {
    return [NSColor colorWithSRGBRed:(code >> 16) / 255.0 green:((code >> 8) & 255) / 255.0
                               blue:(code & 255) / 255.0 alpha:1];
}

static void arrow(void) {
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(584, 719)];
    [path lineToPoint:NSMakePoint(760, 719)];
    [path moveToPoint:NSMakePoint(697, 782)];
    [path lineToPoint:NSMakePoint(760, 719)];
    [path lineToPoint:NSMakePoint(697, 656)];
    path.lineWidth = 45;
    path.lineJoinStyle = NSLineJoinStyleRound;
    path.lineCapStyle = NSLineCapStyleRound;
    [NSColor.whiteColor setStroke];
    [path stroke];
}

static void key(CGFloat x, CGFloat y, NSString *letter, int background) {
    NSRect rect = NSMakeRect(x, y, 324, 302);
    [rgb(0x263483) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(rect, 0, -20) xRadius:70 yRadius:70] fill];
    [rgb(background) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:70 yRadius:70] fill];
    NSFont *font = [NSFont systemFontOfSize:240 weight:NSFontWeightBold];
    NSDictionary *attrs = @{NSFontAttributeName:font, NSForegroundColorAttributeName:rgb(0x14235C)};
    CGFloat width = [letter sizeWithAttributes:attrs].width;
    [letter drawAtPoint:NSMakePoint(NSMidX(rect)-width/2,
        NSMidY(rect)-font.ascender+font.capHeight/2) withAttributes:attrs];
}

static void draw(NSInteger size, NSString *file) {
    NSBitmapImageRep *image = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:size pixelsHigh:size bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
        isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:image];
    NSAffineTransform *scale = [NSAffineTransform transform];
    [scale scaleBy:size / 1024.0];
    [scale concat];
    NSBezierPath *tile = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(92,92,840,840)
                                                       xRadius:194 yRadius:194];
    NSGradient *fill = [[NSGradient alloc] initWithStartingColor:rgb(0x4787FF) endingColor:rgb(0x3633BA)];
    [fill drawInBezierPath:tile angle:-70];
    key(180, 533, @"A", 0xFFFFFF);
    key(520, 208, @"Я", 0x90FFF0);
    arrow();
    NSAffineTransform *flip = [NSAffineTransform transform];
    [flip translateXBy:1024 yBy:1024];
    [flip rotateByDegrees:180];
    [flip concat];
    arrow();
    [NSGraphicsContext restoreGraphicsState];
    if (![[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:file atomically:YES]) exit(1);
}

int main(int argc, char **argv) {
    if (argc != 2) return 1;
    @autoreleasepool {
        for (NSNumber *n in @[@16, @32, @128, @256, @512]) {
            NSString *base = [NSString stringWithFormat:@"%s/icon_%@x%@", argv[1], n, n];
            draw(n.integerValue, [base stringByAppendingString:@".png"]);
            draw(2 * n.integerValue, [base stringByAppendingString:@"@2x.png"]);
        }
    }
}
