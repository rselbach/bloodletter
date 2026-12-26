#import <Foundation/Foundation.h>

// Matches the flat NativeView passed across the Blood boundary.
typedef struct {
    NSRange selection;
    double editorY, readerY;
} ViewState;

NSRange restoredSelection(NSString *text, NSRange saved);
