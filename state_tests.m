#import "state.h"
#import <assert.h>

int main(void) {
    @autoreleasepool {
        NSRange saved = NSMakeRange(7, 4);
        assert(NSEqualRanges(restoredSelection(@"Troy 🎥 and Abed", saved), saved));
        assert(NSEqualRanges(restoredSelection(@"Troy", saved), NSMakeRange(4, 0)));
        assert(NSEqualRanges(restoredSelection(@"Abed: 🎥", saved), NSMakeRange(6, 2)));
        assert(NSEqualRanges(restoredSelection(@"Troy", NSMakeRange(2, NSUIntegerMax)), NSMakeRange(2, 2)));
    }
}
