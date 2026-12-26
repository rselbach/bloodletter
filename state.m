#import "state.h"

// After an external edit a UTF-16 offset may land past EOF or inside a cluster.
static NSUInteger boundary(NSString *text, NSUInteger index) {
    return index < text.length ? [text rangeOfComposedCharacterSequenceAtIndex:index].location : text.length;
}

NSRange restoredSelection(NSString *text, NSRange saved) {
    NSUInteger start = MIN(saved.location, text.length);
    NSUInteger end = start + MIN(saved.length, text.length - start);
    start = boundary(text, start);
    return NSMakeRange(start, boundary(text, end) - start);
}
