// Each AppKit window (including a tab) owns one editor and reader.
// Commands cross into Blood after event dispatch so panels and text
// notifications never re-enter the document model.
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <copyfile.h>
#import "state.h"
#import "updates/Updates.h"

static NSString *string(const void *bytes, size_t n) {
    return n ? [[NSString alloc] initWithBytes:bytes length:n encoding:NSUTF8StringEncoding] : @"";
}
static NSColor *rgb(uint32_t hex) {
    return [NSColor colorWithSRGBRed:(hex>>16)/255. green:((hex>>8)&255)/255. blue:(hex&255)/255. alpha:1];
}

static NSUInteger lineNumber(NSString *s, NSUInteger pos) {
    NSUInteger line = 1, i = 0;
    while (i < pos) {
        NSUInteger contentEnd;
        [s getLineStart:NULL end:&i contentsEnd:&contentEnd forRange:NSMakeRange(i,0)];
        if (contentEnd < i && i <= pos) line++;
    }
    return line;
}

@interface SourceView : NSTextView
@end
@implementation SourceView
- (void)drawViewBackgroundInRect:(NSRect)rect {
    [super drawViewBackgroundInRect:rect];
    NSLayoutManager *layout = self.layoutManager;
    NSPoint origin = self.textContainerOrigin;
    NSRange range = [layout glyphRangeForBoundingRect:NSOffsetRect(rect,-origin.x,-origin.y)
                                      inTextContainer:self.textContainer];
    NSString *text = self.string;
    NSRange current = [text lineRangeForRange:NSMakeRange(self.selectedRange.location,0)];
    __block NSUInteger number = 0;
    NSFont *font = [NSFont monospacedDigitSystemFontOfSize:self.font.pointSize*.84 weight:NSFontWeightRegular];
    void (^draw)(NSRect, NSUInteger) = ^(NSRect fragment, NSUInteger index) {
        BOOL active = index == current.location || NSLocationInRange(index,current);
        CGFloat y = origin.y + fragment.origin.y;
        if (active) {
            [rgb(0x292a2e) setFill];
            NSRectFill(NSMakeRect(0,y,self.bounds.size.width,fragment.size.height));
        }
        if (index && ![[NSCharacterSet newlineCharacterSet] characterIsMember:[text characterAtIndex:index-1]]) return;
        number = number ? number+1 : lineNumber(text,index);
        NSDictionary *attrs = @{NSFontAttributeName:font, NSForegroundColorAttributeName:rgb(active?0xfa8070:0x92929a)};
        NSString *label = [NSString stringWithFormat:@"%lu",(unsigned long)number];
        [label drawAtPoint:NSMakePoint(origin.x-14-[label sizeWithAttributes:attrs].width,y+3) withAttributes:attrs];
    };
    [layout enumerateLineFragmentsForGlyphRange:range usingBlock:^(NSRect r, NSRect used, NSTextContainer *c, NSRange g, BOOL *stop) {
        draw(r,[layout characterIndexForGlyphAtIndex:g.location]);
    }];
    if (layout.extraLineFragmentTextContainer) draw(layout.extraLineFragmentRect,text.length);
}
@end

@interface Host : NSObject <NSWindowDelegate, NSToolbarDelegate, NSTextViewDelegate, WKNavigationDelegate, WKURLSchemeHandler, WKScriptMessageHandler>
@property NSWindow *window;
@property NSScrollView *scroll;
@property SourceView *editor;
@property WKWebView *reader;
@property NSTextField *format, *position, *stats;
@property NSSegmentedControl *modes;
@property NSButton *type, *list;
@property NSMenu *outline;
@property NSString *folder, *html;
@property BOOL ready, resetScroll, restoring;
@property double editorY, readerY;
@property NSUInteger documentID;
@property unsigned zoom;
@end

@interface Command : NSObject
@property NSUInteger documentID;
@property NSString *action;
@end
@implementation Command
@end

@interface Controller : NSObject <NSApplicationDelegate, NSMenuItemValidation>
@property NSMutableDictionary<NSNumber *, Host *> *hosts;
@property NSMutableArray<Command *> *events;
@property NSString *page;
@property NSMenu *sizes;
@property id<BLUpdates> updates;
@property NSUInteger nextID;
- (void)enqueue:(NSString *)action from:(Host *)host;
@end

static Controller *controller;
// Bound by create, next or focus. AppKit callbacks always use their own Host.
static Host *current;
static NSData *reply;
static void respond(NSString *text) { reply = [text dataUsingEncoding:NSUTF8StringEncoding]; }
uint64_t bl_size(void) { return reply.length; }
void bl_copy(uint8_t *out, size_t n) {
    if (n && n == reply.length) [reply getBytes:out length:n];
    reply = nil;
}
static NSMenu *menu(NSString *title) {
    NSMenuItem *item = [NSApp.mainMenu addItemWithTitle:title action:nil keyEquivalent:@""];
    item.submenu = [[NSMenu alloc] initWithTitle:title];
    return item.submenu;
}
static NSMenuItem *command(NSMenu *m, NSString *label, NSString *key, NSString *action) {
    NSMenuItem *item = [m addItemWithTitle:label action:@selector(command:) keyEquivalent:key];
    item.target = controller;
    item.representedObject = action;
    return item;
}
static NSTextField *label(NSWindow *window, NSString *text, CGFloat size, uint32_t color) {
    NSTextField *field = [NSTextField labelWithString:text];
    field.font = [NSFont systemFontOfSize:size weight:NSFontWeightMedium];
    field.textColor = rgb(color);
    field.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [window.contentView addSubview:field];
    return field;
}
static NSButton *tool(Host *host, NSString *name, NSString *symbol, SEL action) {
    NSImage *image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:name];
    NSButton *button = [NSButton buttonWithImage:image target:host action:action];
    button.bordered = NO;
    button.toolTip = name;
    [button sizeToFit];
    return button;
}

static Host *frontHost(void) {
    id delegate = NSApp.mainWindow.delegate;
    if ([delegate isKindOfClass:Host.class]) return delegate;
    // Closing a detached window can leave the surviving group without a main window.
    for (NSWindow *window in NSApp.orderedWindows) {
        if (window.visible && [window.delegate isKindOfClass:Host.class]) return (Host *)window.delegate;
    }
    return nil;
}

@implementation Controller
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    // Finder sends openURLs before this notification, after bl_start returns.
    if (!_hosts.count && !_events.count) [self enqueue:@"new" from:nil];
}
- (void)enqueue:(NSString *)action from:(Host *)host {
    Command *event = [Command new];
    event.action = action;
    event.documentID = host.documentID;
    [_events addObject:event];
    if (_events.count > 1) return;
    // AppKit may call back while bl_next is still waiting for an NSEvent.
    NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint
                                  modifierFlags:0 timestamp:0 windowNumber:0 context:nil
                                        subtype:0 data1:0 data2:0];
    [NSApp postEvent:wake atStart:YES];
}
- (void)application:(NSApplication *)application openURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *url in urls) {
        if (url.isFileURL) [self enqueue:url.path from:nil];
    }
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible {
    if (!_hosts.count && !_events.count) [self enqueue:@"new" from:nil];
    return YES;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    [self enqueue:@"quit" from:nil];
    return NSTerminateCancel;
}
- (void)command:(NSMenuItem *)sender {
    [self enqueue:sender.representedObject from:frontHost()];
}
- (void)showAbout:(NSMenuItem *)sender {
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = NSTextAlignmentCenter;
    style.paragraphSpacing = 8;
    NSMutableAttributedString *credits = [[NSMutableAttributedString alloc]
        initWithString:@"A Markdown reader and editor for macOS.\nGitHub   ·   Release Notes"
        attributes:@{NSFontAttributeName:[NSFont systemFontOfSize:12],
                     NSForegroundColorAttributeName:NSColor.labelColor,
                     NSParagraphStyleAttributeName:style}];
    NSURL *repo = [NSURL URLWithString:@"https://github.com/rselbach/bloodletter"];
    [credits addAttribute:NSLinkAttributeName value:repo range:[credits.string rangeOfString:@"GitHub"]];
    [credits addAttribute:NSLinkAttributeName value:[repo URLByAppendingPathComponent:@"releases"]
                    range:[credits.string rangeOfString:@"Release Notes"]];
    [NSApp orderFrontStandardAboutPanelWithOptions:@{
        NSAboutPanelOptionApplicationName:@"Blood Letter", NSAboutPanelOptionCredits:credits
    }];
}
- (void)checkUpdates:(NSMenuItem *)sender {
    [_updates check:sender];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(showAbout:)) return YES;
    if (item.action == @selector(checkUpdates:)) return frontHost() != nil;
    return frontHost() || [@[@"new", @"window", @"open", @"quit"] containsObject:item.representedObject];
}
@end

@implementation Host
- (void)newWindowForTab:(id)sender { [controller enqueue:@"new" from:self]; }
- (void)mode:(NSSegmentedControl *)sender {
    [controller enqueue:@[@"edit",@"split",@"read"][sender.selectedSegment] from:self];
}
- (BOOL)windowShouldClose:(NSWindow *)sender {
    [controller enqueue:@"close" from:self];
    return NO;
}
- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    return @[NSToolbarFlexibleSpaceItemIdentifier, @"mode", NSToolbarFlexibleSpaceItemIdentifier, @"size", @"outline"];
}
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
    return [self toolbarDefaultItemIdentifiers:toolbar];
}
- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)identifier
     willBeInsertedIntoToolbar:(BOOL)inserting {
    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:identifier];
    item.autovalidates = NO;
    if ([identifier isEqual:@"mode"]) {
        item.label = @"View Mode";
        item.view = _modes;
    } else {
        NSButton *button = [identifier isEqual:@"size"] ? _type : _list;
        item.label = button.toolTip;
        item.view = button;
    }
    return item;
}
- (void)showOutline:(NSButton *)button { [_outline popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,button.bounds.size.height) inView:button]; }
- (void)showSizes:(NSButton *)button { [controller.sizes popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,button.bounds.size.height) inView:button]; }
- (void)jump:(NSMenuItem *)item {
    NSUInteger index = [_outline indexOfItem:item];
    NSRange caret = NSMakeRange(MIN(item.tag,_editor.string.length),0);
    [_editor setSelectedRange:caret];
    [_editor scrollRangeToVisible:caret];
    if (!_scroll.hidden) [_window makeFirstResponder:_editor];
    [_reader callAsyncJavaScript:@"document.querySelectorAll('h1,h2,h3,h4,h5,h6')[i]?.scrollIntoView()"
                       arguments:@{@"i":@(index)} inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld completionHandler:nil];
}
- (void)restoreFocus {
    [_window makeKeyAndOrderFront:nil];
    [_window makeFirstResponder:_scroll.hidden ? (NSView *)_reader : _editor];
}
- (void)textDidChange:(NSNotification *)note {
    Command *last = controller.events.lastObject;
    if (last.documentID != _documentID || ![last.action isEqual:@"change"])
        [controller enqueue:@"change" from:self];
}
- (void)rememberView {
    if (_restoring) return;
    Command *last = controller.events.lastObject;
    if (last.documentID != _documentID || ![last.action isEqual:@"view"])
        [controller enqueue:@"view" from:self];
}
- (void)editorScrolled:(NSNotification *)note { [self rememberView]; }
- (void)textViewDidChangeSelection:(NSNotification *)note {
    [self updatePosition];
    [self rememberView];
}
- (void)updatePosition {
    NSUInteger index = _editor.selectedRange.location;
    NSString *text = _editor.string;
    if (index > text.length) return;
    NSUInteger start = [text lineRangeForRange:NSMakeRange(index,0)].location;
    __block NSUInteger column = 1;
    [text enumerateSubstringsInRange:NSMakeRange(start,index-start) options:NSStringEnumerationByComposedCharacterSequences
                         usingBlock:^(NSString *s, NSRange r, NSRange enclosing, BOOL *stop){ column++; }];
    _position.stringValue = [NSString stringWithFormat:@"Ln %lu, Col %lu",(unsigned long)lineNumber(text,start),(unsigned long)column];
    _editor.needsDisplay = YES;
}
- (void)contentResized:(NSNotification *)note { [self layout]; }
- (void)layout {
    NSSize size = _window.contentView.bounds.size;
    CGFloat w = size.width, h = size.height, mid = floor(w*.5);
    BOOL split = !_scroll.hidden && !_reader.hidden;
    BOOL stacked = split && w < 660;
    CGFloat height = h-31, half = floor(height*.5);
    _scroll.frame = NSMakeRect(0,31+(stacked?half:0),split && !stacked ? mid : w,stacked?height-half:height);
    _reader.frame = NSMakeRect(split && !stacked ? mid : 0,31,split && !stacked ? w-mid : w,stacked?half:height);
    CGFloat margin = MAX(45,(_scroll.contentSize.width-760)/2);
    _editor.textContainerInset = NSMakeSize(margin,28);
    _format.frame = NSMakeRect(17,6,65,18);
    _position.frame = NSMakeRect(mid-85,6,170,18);
    _stats.frame = NSMakeRect(w-212,6,195,18);
    _position.hidden = _scroll.hidden || w < 590;
}

- (void)updateReader {
    if (!_ready || !_html) return;
    [_reader callAsyncJavaScript:@"const y = reset ? position : scrollY;"
                                 "document.body.innerHTML = html; scrollTo(0, y);"
                                 "window.onscroll = () => window.webkit.messageHandlers.positionChanged"
                                 ".postMessage(scrollY);"
                       arguments:@{@"html":_html, @"reset":@(_resetScroll), @"position":@(_readerY)}
                         inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld completionHandler:nil];
    _resetScroll = NO;
}
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    _readerY = MAX(0, [message.body doubleValue]);
    [self rememberView];
}
- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    _ready = YES;
    [self updateReader];
}
- (void)webView:(WKWebView *)view decidePolicyForNavigationAction:(WKNavigationAction *)action
decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
    NSURL *url = action.request.URL;
    if (action.navigationType == WKNavigationTypeLinkActivated) {
        if ([@[@"https",@"http",@"mailto"] containsObject:url.scheme.lowercaseString])
            [NSWorkspace.sharedWorkspace openURL:url];
        decide(WKNavigationActionPolicyCancel);
    } else decide(WKNavigationActionPolicyAllow);
}

// Images are resolved beneath the open document's directory only. No
// unrestricted file: access, remote fetches, or scripts supplied by documents.
- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)task {
    NSURL *url = task.request.URL;
    NSString *file = [[_folder stringByAppendingPathComponent:url.path] stringByStandardizingPath].stringByResolvingSymlinksInPath;
    NSDictionary *types = @{@"png":@"image/png",@"jpg":@"image/jpeg",@"jpeg":@"image/jpeg",
                            @"svg":@"image/svg+xml",@"gif":@"image/gif",@"webp":@"image/webp"};
    NSString *mime = types[file.pathExtension.lowercaseString ?: @""];
    NSData *data = nil;
    if (_folder.length && [url.host isEqual:@"local"] && mime && [file hasPrefix:[_folder stringByAppendingString:@"/"]])
        data = [NSData dataWithContentsOfFile:file];
    if (!data) {
        [task didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorFileDoesNotExist userInfo:nil]];
        return;
    }
    [task didReceiveResponse:[[NSURLResponse alloc] initWithURL:url MIMEType:mime expectedContentLength:data.length textEncodingName:nil]];
    [task didReceiveData:data];
    [task didFinish];
}
- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)task {}
@end

static void installMenus(void) {
    NSApp.mainMenu = [NSMenu new];
    NSMenu *application = menu(@"Blood Letter");
    NSMenuItem *about = [application addItemWithTitle:@"About Blood Letter" action:@selector(showAbout:) keyEquivalent:@""];
    about.target = controller;
    if (controller.updates) {
        NSMenuItem *check = [application addItemWithTitle:@"Check for Updates…" action:@selector(checkUpdates:) keyEquivalent:@""];
        check.target = controller;
    }
    [application addItem:NSMenuItem.separatorItem];
    [application addItemWithTitle:@"Hide Blood Letter" action:@selector(hide:) keyEquivalent:@"h"];
    command(application,@"Quit Blood Letter",@"q",@"quit");
    NSMenu *file = menu(@"File");
    command(file,@"New Tab",@"t",@"new");
    NSMenuItem *alternate = command(file,@"New",@"n",@"new");
    alternate.hidden = YES;
    alternate.allowsKeyEquivalentWhenHidden = YES;
    command(file,@"New Window",@"N",@"window");
    command(file,@"Open…",@"o",@"open");
    command(file,@"Save",@"s",@"save");
    command(file,@"Save As…",@"S",@"saveAs");
    [file addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
    NSMenu *edit = menu(@"Edit");
    [edit addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    NSMenu *view = menu(@"View");
    command(view,@"Edit",@"1",@"edit");
    command(view,@"Split",@"2",@"split");
    command(view,@"Read",@"3",@"read");
    controller.sizes = [NSMenu new];
    for (NSMenu *m in @[view,controller.sizes]) {
        command(m,@"Larger Text",@"=",@"larger");
        command(m,@"Smaller Text",@"-",@"smaller");
        command(m,@"Actual Size",@"0",@"reset");
    }
    NSMenu *windows = menu(@"Window");
    NSApp.windowsMenu = windows;
    [windows addItemWithTitle:@"Show Previous Tab" action:@selector(selectPreviousTab:) keyEquivalent:@"{"];
    [windows addItemWithTitle:@"Show Next Tab" action:@selector(selectNextTab:) keyEquivalent:@"}"];
    [windows addItemWithTitle:@"Move Tab to New Window" action:@selector(moveTabToNewWindow:) keyEquivalent:@""];
    [windows addItemWithTitle:@"Merge All Windows" action:@selector(mergeAllWindows:) keyEquivalent:@""];
}

static void installLauncher(void) {
    NSURL *source = [NSBundle.mainBundle URLForResource:@"bl" withExtension:nil];
    if (!source) return;

    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *bin = [files.homeDirectoryForCurrentUser URLByAppendingPathComponent:@".local/bin" isDirectory:YES];
    NSError *error = nil;
    if (![files createDirectoryAtURL:bin withIntermediateDirectories:YES attributes:nil error:&error]) {
        NSLog(@"Blood Letter couldn't create %@: %@", bin.path, error);
        return;
    }
    NSURL *launcher = [bin URLByAppendingPathComponent:@"bl"];
    // Leave existing commands, including dangling symlinks, alone.
    if (copyfile(source.fileSystemRepresentation, launcher.fileSystemRepresentation, NULL,
                 COPYFILE_DATA | COPYFILE_STAT | COPYFILE_EXCL | COPYFILE_NOFOLLOW_DST) && errno != EEXIST) {
        NSLog(@"Blood Letter couldn't install bl: %s", strerror(errno));
    }
}

void bl_start(const uint8_t *page, size_t n) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        controller = [Controller new];
        controller.hosts = [NSMutableDictionary dictionary];
        controller.events = [NSMutableArray array];
        controller.page = string(page,n);
        if ([NSBundle.mainBundle.bundleIdentifier isEqual:@"local.bloodletter.editor"]) {
            installLauncher();
            NSURL *url = [NSBundle.mainBundle.builtInPlugInsURL URLByAppendingPathComponent:@"Updates.bundle"];
            if (url) {
                Class updater = [NSBundle bundleWithURL:url].principalClass;
                controller.updates = [updater new];
                [controller.updates start:^{ [controller enqueue:@"restart" from:nil]; }];
            }
        }
        NSApp.delegate = controller;
        installMenus();
        [NSApp finishLaunching];
    }
}

uint64_t bl_create(bool separate) {
    @autoreleasepool {
        NSWindow *parent = current.window ?: frontHost().window;
        Host *host = [Host new];
        host.documentID = ++controller.nextID;
        controller.hosts[@(host.documentID)] = host;
        current = host;
        host.outline = [NSMenu new];
        host.restoring = YES;
        NSWindowStyleMask mask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                                 NSWindowStyleMaskResizable;
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,1160,810)
                                                      styleMask:mask backing:NSBackingStoreBuffered defer:NO];
        host.window = window;
        window.releasedWhenClosed = NO;
        window.minSize = NSMakeSize(500,400);
        window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        window.tabbingIdentifier = @"Bloodletter";
        window.tabbingMode = NSWindowTabbingModeDisallowed;
        window.backgroundColor = rgb(0x292a2e);
        host.format = label(window, @"Markdown",11.5,0xbcbcc3);
        if (controller.updates) [window.contentView addSubview:[controller.updates button]];
        host.stats = label(window, @"",11.5,0xbcbcc3);
        host.stats.alignment = NSTextAlignmentRight;
        host.position = label(window, @"",11.5,0xbcbcc3);
        host.position.alignment = NSTextAlignmentCenter;
        host.modes = [NSSegmentedControl segmentedControlWithLabels:@[@"Edit",@"Split",@"Read"]
                                                     trackingMode:NSSegmentSwitchTrackingSelectOne target:host action:@selector(mode:)];
        host.modes.segmentStyle = NSSegmentStyleRounded;
        host.modes.selectedSegment = 1;
        host.modes.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium];
        for (int i=0;i<3;i++) {
            NSString *symbol = @[@"pencil",@"rectangle.split.2x1",@"book"][i];
            [host.modes setImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil] forSegment:i];
            [host.modes setWidth:74 forSegment:i];
        }
        [host.modes sizeToFit];
        host.type = tool(host, @"Text size",@"textformat",@selector(showSizes:));
        host.list = tool(host, @"Document outline",@"list.bullet",@selector(showOutline:));

        NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:@"Document"];
        toolbar.delegate = host;
        toolbar.displayMode = NSToolbarDisplayModeIconOnly;
        toolbar.centeredItemIdentifiers = [NSSet setWithObject:@"mode"];
        window.toolbarStyle = NSWindowToolbarStyleUnified;
        window.toolbar = toolbar;

        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,580,720)];
        host.scroll = scroll;
        scroll.hasVerticalScroller = YES;
        scroll.automaticallyAdjustsContentInsets = NO;
        scroll.backgroundColor = rgb(0x202125);
        SourceView *editor = [[SourceView alloc] initWithFrame:scroll.bounds];
        host.editor = editor;
        editor.richText = NO;
        editor.allowsUndo = YES;
        editor.automaticQuoteSubstitutionEnabled = NO;
        editor.automaticDashSubstitutionEnabled = NO;
        editor.automaticTextReplacementEnabled = NO;
        editor.automaticLinkDetectionEnabled = NO;
        editor.automaticSpellingCorrectionEnabled = NO;
        editor.usesFindBar = YES;
        editor.backgroundColor = scroll.backgroundColor;
        editor.textColor = rgb(0xe2e1df);
        editor.insertionPointColor = rgb(0xfa8070);
        editor.verticallyResizable = YES;
        editor.horizontallyResizable = NO;
        editor.autoresizingMask = NSViewWidthSizable;
        editor.maxSize = NSMakeSize(CGFLOAT_MAX,CGFLOAT_MAX);
        editor.textContainer.containerSize = NSMakeSize(scroll.contentSize.width,CGFLOAT_MAX);
        editor.textContainer.widthTracksTextView = YES;
        editor.delegate = host;
        scroll.documentView = editor;
        scroll.contentView.postsBoundsChangedNotifications = YES;
        [NSNotificationCenter.defaultCenter addObserver:host selector:@selector(editorScrolled:)
            name:NSViewBoundsDidChangeNotification object:scroll.contentView];
        [window.contentView addSubview:scroll];

        WKWebViewConfiguration *config = [WKWebViewConfiguration new];
        config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        config.defaultWebpagePreferences.allowsContentJavaScript = NO;
        [config.userContentController addScriptMessageHandler:host contentWorld:WKContentWorld.defaultClientWorld
                                                       name:@"positionChanged"];
        [config setURLSchemeHandler:host forURLScheme:@"blood-image"];
        host.reader = [[WKWebView alloc] initWithFrame:NSZeroRect configuration:config];
        host.reader.navigationDelegate = host;
        host.reader.underPageBackgroundColor = rgb(0xfcf9f1);
        [host.reader loadHTMLString:controller.page baseURL:[NSURL URLWithString:@"blood-image://local/"]];
        [window.contentView addSubview:host.reader];
        window.delegate = host;
        [NSNotificationCenter.defaultCenter addObserver:host selector:@selector(contentResized:)
            name:NSViewFrameDidChangeNotification object:window.contentView];
        [host layout];
        if (parent && !separate) {
            [parent addTabbedWindow:window ordered:NSWindowAbove];
        } else if (parent) {
            [window cascadeTopLeftFromPoint:NSMakePoint(NSMinX(parent.frame)+22, NSMaxY(parent.frame)-22)];
        } else {
            [window center];
        }
        [window makeKeyAndOrderFront:nil];
        window.tabbingMode = NSWindowTabbingModeAutomatic;
        [window makeFirstResponder:editor];
        [NSApp activate];
        return host.documentID;
    }
}

uint64_t bl_next(uint64_t waitNS) {
    @autoreleasepool {
        NSDate *deadline = waitNS == UINT64_MAX ? NSDate.distantFuture :
            [NSDate dateWithTimeIntervalSinceNow:waitNS / 1e9];
        for (;;) {
            @autoreleasepool {
                if (controller.events.count) {
                    Command *event = controller.events.firstObject;
                    [controller.events removeObjectAtIndex:0];
                    current = event.documentID ? controller.hosts[@(event.documentID)] : frontHost();
                    if (event.documentID && !current) continue;
                    respond(event.action);
                    return current.documentID;
                }
                NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:deadline
                                                      inMode:NSDefaultRunLoopMode dequeue:YES];
                if (!event) { respond(@""); return 0; }
                [NSApp sendEvent:event];
                [NSApp updateWindows];
                if (deadline.timeIntervalSinceNow <= 0) { respond(@""); return 0; }
            }
        }
    }
}

void bl_focus(uint64_t identifier) {
    @autoreleasepool {
        current = controller.hosts[@(identifier)];
        [current restoreFocus];
    }
}

static void closeHost(Host *host) {
    host.restoring = YES;
    [NSNotificationCenter.defaultCenter removeObserver:host];
    [host.reader.configuration.userContentController removeScriptMessageHandlerForName:@"positionChanged"
                                                                          contentWorld:WKContentWorld.defaultClientWorld];
    [host.reader stopLoading];
    host.reader.navigationDelegate = nil;
    host.window.delegate = nil;
    [host.window close];
    host.reader = nil;
    host.window = nil;
}

void bl_close(void) {
    @autoreleasepool {
        [controller.hosts removeObjectForKey:@(current.documentID)];
        closeHost(current);
        current = nil;
        if (!NSApp.keyWindow) [frontHost() restoreFocus];
    }
}

bool bl_install_update(bool restart) {
    @autoreleasepool {
        if (!controller.updates) return !restart;
        NSMutableArray *paths = restart ? [NSMutableArray array] : nil;
        for (Host *host in controller.hosts.allValues) {
            NSString *path = host.window.representedURL.path;
            if (path) [paths addObject:path];
        }
        return [controller.updates install:paths];
    }
}

void bl_stop(void) {
    @autoreleasepool {
        for (Host *host in controller.hosts.allValues) closeHost(host);
        NSApp.delegate = nil;
        current = nil;
        controller = nil;
    }
}

void bl_source(void) { @autoreleasepool { respond(current.editor.string); } }
void bl_state_dir(void) {
    @autoreleasepool {
        NSFileManager *files = NSFileManager.defaultManager;
        NSURL *support = [files URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
        NSURL *dir = [support URLByAppendingPathComponent:@"Bloodletter" isDirectory:YES];
        BOOL ok = dir && [files createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
        respond(ok ? dir.path : @"");
    }
}

void bl_capture(uint64_t identifier, ViewState *state) {
    @autoreleasepool {
        Host *host = controller.hosts[@(identifier)];
        state->selection = host.editor.selectedRange;
        state->editorY = MAX(0, host.scroll.contentView.bounds.origin.y);
        state->readerY = host.readerY;
    }
}

void bl_replace(const uint8_t *bytes, size_t n, const ViewState *state) {
    @autoreleasepool {
        NSString *text = string(bytes,n);
        current.editor.string = text;
        [current.editor.undoManager removeAllActions];
        [current.editor setSelectedRange:restoredSelection(text, state->selection)];
        current.editorY = state->editorY;
        current.readerY = state->readerY;
        [current updatePosition];
        current.resetScroll = YES;
        [current restoreFocus];
    }
}
void bl_present(const uint8_t *name, size_t n, const uint8_t *path, size_t len, bool dirty, uint32_t mode, uint32_t zoom) {
    @autoreleasepool {
        NSString *title = string(name,n);
        NSString *file = string(path,len);
        current.folder = file.stringByDeletingLastPathComponent;
        if (len && ![current.window.representedURL.path isEqual:file])
            current.window.representedURL = [NSURL fileURLWithPath:file];
        current.window.title = title;
        current.window.documentEdited = dirty;
        if (current.scroll.hidden != (mode==2) || current.reader.hidden != (mode==0)) {
            current.modes.selectedSegment = mode;
            current.scroll.hidden = mode==2;
            current.reader.hidden = mode==0;
            [current layout];
            [current.window makeFirstResponder:mode==2 ? (NSView *)current.reader : current.editor];
        }
        if (zoom != current.zoom) {
            current.zoom = zoom;
            current.reader.pageZoom = zoom/100.;
            current.editor.font = [NSFont monospacedSystemFontOfSize:15*zoom/100. weight:NSFontWeightRegular];
            NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
            style.lineHeightMultiple = 1.32;
            current.editor.defaultParagraphStyle = style;
            [current.editor.textStorage addAttribute:NSParagraphStyleAttributeName value:style
                                           range:NSMakeRange(0,current.editor.string.length)];
        }
        if (current.restoring) {
            // Restore after the pane width and font have determined line wrapping.
            if (current.editorY > 0) [current.editor.layoutManager ensureLayoutForTextContainer:current.editor.textContainer];
            [current.editor scrollPoint:NSMakePoint(0, current.editorY)];
            current.restoring = NO;
        }
        [current rememberView];
    }
}

void bl_begin(void) {
    @autoreleasepool {
        [current.outline removeAllItems];
        [current.editor.layoutManager removeTemporaryAttribute:NSStrokeWidthAttributeName forCharacterRange:NSMakeRange(0,current.editor.string.length)];
        [current.editor.layoutManager removeTemporaryAttribute:NSForegroundColorAttributeName forCharacterRange:NSMakeRange(0,current.editor.string.length)];
    }
}
void bl_mark(uint64_t start, uint64_t length, uint32_t color, bool bold) {
    @autoreleasepool {
        if (start+length > current.editor.string.length) return;
        if (bold) [current.editor.layoutManager addTemporaryAttribute:NSStrokeWidthAttributeName value:@(-2.5) forCharacterRange:NSMakeRange(start,length)];
        [current.editor.layoutManager addTemporaryAttribute:NSForegroundColorAttributeName value:rgb(color)
                                     forCharacterRange:NSMakeRange(start,length)];
    }
}
void bl_heading(const uint8_t *text, size_t n, uint64_t level, uint64_t start) {
    @autoreleasepool {
        NSMenuItem *item = [current.outline addItemWithTitle:n?string(text,n):@"Untitled" action:@selector(jump:) keyEquivalent:@""];
        item.tag = start;
        item.target = current;
        item.indentationLevel = level-1;
    }
}
void bl_finish(const uint8_t *stats, size_t n, const uint8_t *html, size_t length) {
    @autoreleasepool {
        current.stats.stringValue = string(stats,n);
        current.list.enabled = current.outline.numberOfItems > 0;
        current.html = string(html,length);
        [current updateReader];
    }
}

void bl_canonical(const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        respond([NSURL fileURLWithPath:string(bytes,n)].URLByResolvingSymlinksInPath.path);
    }
}
void bl_choose(bool save, const uint8_t *name, size_t n) {
    @autoreleasepool {
        NSSavePanel *panel = save ? NSSavePanel.savePanel : NSOpenPanel.openPanel;
        if (save) panel.nameFieldStringValue = string(name,n);
        else ((NSOpenPanel *)panel).allowsMultipleSelection = YES;
        NSModalResponse result = [panel runModal];
        [current restoreFocus];
        if (result != NSModalResponseOK) { respond(@""); return; }
        if (!save) {
            NSArray<NSURL *> *urls = ((NSOpenPanel *)panel).URLs;
            for (NSUInteger i = 1; i < urls.count; i++) [controller enqueue:urls[i].path from:nil];
            respond(urls.firstObject.path);
            return;
        }
        NSString *dest = panel.URL.URLByResolvingSymlinksInPath.path;
        for (Host *host in controller.hosts.allValues) {
            if (host == current || ![host.window.representedURL.path isEqual:dest]) continue;
            NSAlert *alert = [NSAlert new];
            alert.messageText = @"This file is already open in Blood Letter. Choose another name.";
            [alert runModal];
            respond(@"");
            return;
        }
        respond(dest);
    }
}
int32_t bl_alert(const uint8_t *message, size_t n, const uint8_t *primary, size_t len, bool discard) {
    @autoreleasepool {
        NSAlert *alert = [NSAlert new];
        alert.messageText = string(message,n);
        NSString *button = string(primary,len);
        [alert addButtonWithTitle:button];
        if (discard) [alert addButtonWithTitle:@"Don’t Save"];
        if (![button isEqual:@"OK"]) [alert addButtonWithTitle:@"Cancel"].keyEquivalent = @"\e";
        NSModalResponse result = [alert runModal];
        [current restoreFocus];
        if (result == NSAlertFirstButtonReturn) return 1;
        return discard && result == NSAlertSecondButtonReturn ? 2 : 0;
    }
}
