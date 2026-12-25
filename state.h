#import <Foundation/Foundation.h>

typedef struct {
    NSInteger mode;
    NSRange selection;
    double editorY, readerY;
} ViewState;

@interface StateStore : NSObject
- (instancetype)initWithURL:(NSURL *)url;
- (ViewState)openPath:(NSString *)path text:(NSString *)text;
- (void)saveAs:(NSString *)path;
- (void)update:(ViewState)state;
- (void)flush;
@end
