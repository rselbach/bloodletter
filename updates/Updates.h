#import <AppKit/AppKit.h>

// The bundled Swift updater is optional for unbundled 'blood run' builds.
NS_ASSUME_NONNULL_BEGIN
@protocol BLUpdates <NSObject>
- (void)start:(void (^)(void))restart;
- (NSButton *)button;
- (void)check:(id)sender;
- (BOOL)install:(nullable NSArray<NSString *> *)reopen;
@end
NS_ASSUME_NONNULL_END
