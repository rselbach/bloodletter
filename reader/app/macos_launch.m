// Minimal macOS kAEOpenDocuments AppleEvent queue, app activation, and generic ui.Menu v1 -> NSMenu bridge.
#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#include <stdint.h>
#include <string.h>

@interface BLMacLaunch : NSObject <NSMenuItemValidation>
- (void)openDocs:(NSAppleEventDescriptor *)ev reply:(NSAppleEventDescriptor *)r;
- (void)installHandler;
- (void)willFinishLaunching:(NSNotification *)note;
- (void)menuAction:(NSMenuItem *)sender;
@end
static BLMacLaunch *g_handler;
static NSMutableArray<NSData *> *g_queue;
static NSMutableArray<NSNumber *> *g_menu_queue;
static NSMutableArray<NSMenuItem *> *g_injected;
static BOOL g_observing;

static void wake_app(void) {
    if (!NSApp) return;
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined
        location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0
        context:nil subtype:0 data1:0 data2:0] atStart:YES];
}

@implementation BLMacLaunch
- (void)installHandler {
    [NSAppleEventManager.sharedAppleEventManager setEventHandler:self
        andSelector:@selector(openDocs:reply:) forEventClass:kCoreEventClass andEventID:kAEOpenDocuments];
}
- (void)willFinishLaunching:(NSNotification *)note {
    (void)note;
    [self installHandler];
}
- (void)menuAction:(NSMenuItem *)sender {
    if (!g_menu_queue || sender.tag <= 0) return;
    @synchronized (g_menu_queue) { [g_menu_queue addObject:@((uint32_t)sender.tag)]; }
    wake_app();
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    return [item.representedObject isKindOfClass:NSNumber.class] ? [item.representedObject boolValue] : item.isEnabled;
}
- (void)openDocs:(NSAppleEventDescriptor *)ev reply:(NSAppleEventDescriptor *)r {
    (void)r;
    NSAppleEventDescriptor *d = [ev paramDescriptorForKeyword:keyDirectObject];
    if (!d) return;
    NSMutableData *buf = [NSMutableData data];
    NSInteger n = d.numberOfItems, total = n > 0 ? n : 1;
    for (NSInteger i = 1; i <= total; i++) {
        NSURL *u = (n > 0 ? [d descriptorAtIndex:i] : d).fileURLValue;
        NSData *utf8 = (u.isFileURL && u.path.length) ? [u.path dataUsingEncoding:NSUTF8StringEncoding] : nil;
        if (!utf8.length || memchr(utf8.bytes, 0, utf8.length)) continue;
        if (buf.length) { uint8_t z = 0; [buf appendBytes:&z length:1]; }
        [buf appendData:utf8];
    }
    if (!buf.length) return;
    @synchronized (g_queue) { [g_queue addObject:buf]; }
    wake_app();
}
@end

static NSString *read_str(const uint8_t *w, size_t n, size_t *p) {
    if (*p + 2 > n) return nil;
    uint16_t k = (uint16_t)w[*p] | ((uint16_t)w[*p + 1] << 8);
    *p += 2;
    if (*p + k > n) return nil;
    NSString *s = [[NSString alloc] initWithBytes:w + *p length:k encoding:NSUTF8StringEncoding];
    *p += k;
    return s;
}

static NSMenuItem *decode_item(const uint8_t *w, size_t n, size_t *p) {
    if (*p + 5 > n) return nil;
    uint8_t fl = w[(*p)++];
    uint32_t id = (uint32_t)w[*p] | ((uint32_t)w[*p + 1] << 8) | ((uint32_t)w[*p + 2] << 16) | ((uint32_t)w[*p + 3] << 24);
    *p += 4;
    NSString *title = read_str(w, n, p);
    if (!title) return nil;
    NSString *key = @"";
    NSEventModifierFlags mask = 0;
    if (fl & 4) {
        if (*p + 6 > n) return nil;
        uint32_t cp = (uint32_t)w[*p] | ((uint32_t)w[*p + 1] << 8) | ((uint32_t)w[*p + 2] << 16) | ((uint32_t)w[*p + 3] << 24);
        uint16_t m = (uint16_t)w[*p + 4] | ((uint16_t)w[*p + 5] << 8);
        *p += 6;
        if (m & 1) { mask |= NSEventModifierFlagShift; if (cp >= 'a' && cp <= 'z') cp -= 32; }
        if (m & 2) mask |= NSEventModifierFlagOption;
        if (m & 4) mask |= NSEventModifierFlagControl;
        if (m & 8) mask |= NSEventModifierFlagCommand;
        if (cp > 0 && cp < 0x10000) { unichar c = (unichar)cp; key = [NSString stringWithCharacters:&c length:1]; }
    }
    NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:title action:@selector(menuAction:) keyEquivalent:key];
    mi.keyEquivalentModifierMask = mask;
    mi.tag = (NSInteger)id;
    mi.target = g_handler;
    mi.enabled = (fl & 1) != 0;
    mi.representedObject = @((fl & 1) != 0);
    mi.state = (fl & 2) ? NSControlStateValueOn : NSControlStateValueOff;
    return mi;
}

void bl_mac_menu_set(const uint8_t *wire, size_t len) {
    @autoreleasepool {
        NSMenu *bar = NSApp ? NSApp.mainMenu : nil;
        if (!bar || !wire || len < 1 || wire[0] != 1) return;
        if (!g_menu_queue) g_menu_queue = [NSMutableArray array];
        if (!g_injected) g_injected = [NSMutableArray array];
        if (!g_handler) g_handler = [BLMacLaunch new];
        for (NSMenuItem *old in g_injected) [old.menu removeItem:old];
        [g_injected removeAllObjects];
        size_t pos = 1;
        NSInteger insert_at = bar.numberOfItems > 0 ? 1 : 0;
        while (pos < len) {
            if (wire[pos++] != 3) break;
            NSString *title = read_str(wire, len, &pos);
            if (!title) break;
            NSMutableArray<NSMenuItem *> *items = [NSMutableArray array];
            while (pos < len && wire[pos] != 4) {
                uint8_t tag = wire[pos++];
                if (tag == 1) { NSMenuItem *mi = decode_item(wire, len, &pos); if (mi) [items addObject:mi]; else return; }
                else if (tag == 2) [items addObject:NSMenuItem.separatorItem];
                else return;
            }
            if (pos >= len || wire[pos++] != 4) break;
            NSMenu *existing = nil;
            for (NSMenuItem *top in bar.itemArray) {
                if ([top.submenu.title isEqualToString:title]) { existing = top.submenu; break; }
            }
            if (existing) {
                if (items.count) [items addObject:NSMenuItem.separatorItem];
                NSInteger at = 0;
                for (NSMenuItem *mi in items) { [existing insertItem:mi atIndex:at++]; [g_injected addObject:mi]; }
            } else {
                NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
                NSMenu *sub = [[NSMenu alloc] initWithTitle:title];
                sub.autoenablesItems = NO;
                for (NSMenuItem *mi in items) [sub addItem:mi];
                top.submenu = sub;
                [bar insertItem:top atIndex:MIN(insert_at++, bar.numberOfItems)];
                [g_injected addObject:top];
            }
        }
    }
}

uint32_t bl_mac_menu_poll(void) {
    if (!g_menu_queue) return 0;
    @synchronized (g_menu_queue) {
        if (!g_menu_queue.count) return 0;
        uint32_t id = g_menu_queue.firstObject.unsignedIntValue;
        [g_menu_queue removeObjectAtIndex:0];
        return id;
    }
}

void bl_mac_launch_start(void) {
    @autoreleasepool {
        if (!g_queue) g_queue = [NSMutableArray array];
        if (!g_menu_queue) g_menu_queue = [NSMutableArray array];
        if (!g_injected) g_injected = [NSMutableArray array];
        if (!g_handler) g_handler = [BLMacLaunch new];
        if (!g_observing) {
            [NSNotificationCenter.defaultCenter addObserver:g_handler
                selector:@selector(willFinishLaunching:)
                name:NSApplicationWillFinishLaunchingNotification object:nil];
            g_observing = YES;
        }
        [g_handler installHandler];
    }
}

int64_t bl_mac_launch_poll(void) {
    if (!g_queue) return -1;
    @synchronized (g_queue) { return g_queue.count ? (int64_t)g_queue.firstObject.length : -1; }
}
void bl_mac_launch_read(uint8_t *out, size_t len) {
    if (!g_queue) return;
    NSData *front = nil;
    @synchronized (g_queue) {
        if (!g_queue.count) return;
        front = g_queue.firstObject;
        [g_queue removeObjectAtIndex:0];
    }
    if (len && front.length == len && out) memcpy(out, front.bytes, len);
}
void bl_mac_activate(void) { @autoreleasepool { if (NSApp) [NSApp activate]; } }
void bl_mac_launch_stop(void) {
    @autoreleasepool {
        if (g_observing && g_handler) {
            [NSNotificationCenter.defaultCenter removeObserver:g_handler
                name:NSApplicationWillFinishLaunchingNotification object:nil];
            g_observing = NO;
        }
        [NSAppleEventManager.sharedAppleEventManager removeEventHandlerForEventClass:kCoreEventClass andEventID:kAEOpenDocuments];
        if (g_queue) { @synchronized (g_queue) { [g_queue removeAllObjects]; } }
        if (g_menu_queue) { @synchronized (g_menu_queue) { [g_menu_queue removeAllObjects]; } }
        for (NSMenuItem *old in g_injected) [old.menu removeItem:old];
        [g_injected removeAllObjects];
        g_handler = nil;
    }
}
