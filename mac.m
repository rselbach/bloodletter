// Single-window AppKit adapter. Commands cross into Blood after event dispatch,
// so panels and text notifications never re-enter the document model.
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import "state.h"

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

@interface Host : NSObject <NSApplicationDelegate, NSWindowDelegate, NSTextViewDelegate, WKNavigationDelegate, WKURLSchemeHandler, WKScriptMessageHandler>
@property NSWindow *window;
@property NSScrollView *scroll;
@property SourceView *editor;
@property WKWebView *reader;
@property NSTextField *name, *format, *position, *stats;
@property NSSegmentedControl *modes;
@property NSButton *type, *list;
@property NSImageView *nib;
@property NSMenu *outline, *sizes;
@property NSMutableArray<NSString *> *events;
@property NSString *folder, *html;
@property StateStore *store;
@property BOOL ready, resetScroll, restoring;
@property double editorY, readerY;
@property NSUInteger documentID;
@property unsigned zoom;
@end

static Host *app;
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
static void command(NSMenu *m, NSString *label, NSString *key, NSString *action) {
    NSMenuItem *item = [m addItemWithTitle:label action:@selector(command:) keyEquivalent:key];
    item.target = app;
    item.representedObject = action;
}
static NSTextField *label(NSString *text, CGFloat size, uint32_t color) {
    NSTextField *field = [NSTextField labelWithString:text];
    field.font = [NSFont systemFontOfSize:size weight:NSFontWeightMedium];
    field.textColor = rgb(color);
    field.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [app.window.contentView addSubview:field];
    return field;
}
static NSButton *tool(NSString *name, NSString *symbol, SEL action) {
    NSImage *image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:name];
    NSButton *button = [NSButton buttonWithImage:image target:app action:action];
    button.bordered = NO;
    button.toolTip = name;
    [app.window.contentView addSubview:button];
    return button;
}

@implementation Host
- (void)application:(NSApplication *)application openURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *url in urls) {
        if (!url.isFileURL) continue;
        [_events addObject:url.path];
        // Finder can call this delegate while bl_next is waiting for an NSEvent.
        NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint
                                     modifierFlags:0 timestamp:0 windowNumber:0 context:nil
                                           subtype:0 data1:0 data2:0];
        [application postEvent:wake atStart:YES];
        break;
    }
}
- (void)command:(NSMenuItem *)sender { [_events addObject:sender.representedObject]; }
- (void)mode:(NSSegmentedControl *)sender { [_events addObject:@[@"edit",@"split",@"read"][sender.selectedSegment]]; }
- (BOOL)windowShouldClose:(NSWindow *)sender { [_events addObject:@"quit"]; return NO; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    [_events addObject:@"quit"];
    return NSTerminateCancel;
}
- (void)showOutline:(NSButton *)button { [_outline popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,button.bounds.size.height) inView:button]; }
- (void)showSizes:(NSButton *)button { [_sizes popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,button.bounds.size.height) inView:button]; }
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
    if (![_events.lastObject isEqual:@"change"]) [_events addObject:@"change"];
}
- (void)rememberView {
    if (_restoring) return;
    [_store update:(ViewState){
        .mode = _modes.selectedSegment,
        .selection = _editor.selectedRange,
        .editorY = MAX(0, _scroll.contentView.bounds.origin.y),
        .readerY = _readerY
    }];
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
- (void)windowDidResize:(NSNotification *)note { [self layout]; }
- (void)layout {
    NSSize size = _window.contentView.bounds.size;
    CGFloat w = size.width, h = size.height, mid = floor(w*.5);
    BOOL split = !_scroll.hidden && !_reader.hidden;
    BOOL stacked = split && w < 660;
    CGFloat height = h-85, half = floor(height*.5);
    _scroll.frame = NSMakeRect(0,31+(stacked?half:0),split && !stacked ? mid : w,stacked?height-half:height);
    _reader.frame = NSMakeRect(split && !stacked ? mid : 0,31,split && !stacked ? w-mid : w,stacked?half:height);
    CGFloat margin = MAX(45,(_scroll.contentSize.width-760)/2);
    _editor.textContainerInset = NSMakeSize(margin,28);
    _modes.frame = NSMakeRect(mid-116,h-42,232,30);
    _nib.hidden = w < 660;
    _nib.frame = NSMakeRect(85,h-38,19,22);
    CGFloat left = _nib.hidden ? 84 : 110;
    _name.frame = NSMakeRect(left,h-37,MAX(0,mid-left-123),20);
    _type.frame = NSMakeRect(w-83,h-42,32,30);
    _list.frame = NSMakeRect(w-45,h-42,32,30);
    _format.frame = NSMakeRect(17,6,118,18);
    _position.frame = NSMakeRect(mid-85,6,170,18);
    _stats.frame = NSMakeRect(w-212,6,195,18);
    _position.hidden = _scroll.hidden || w < 590;
    for (int i=0;i<3;i++) {
        NSButton *b = [_window standardWindowButton:i];
        [b setFrameOrigin:NSMakePoint(16+i*20,b.superview.bounds.size.height-34)];
    }
}

- (void)updateReader {
    if (!_ready || !_html) return;
    [_reader callAsyncJavaScript:@"const y = reset ? position : scrollY;"
                                 "document.body.innerHTML = html; scrollTo(0, y);"
                                 "window.onscroll = () => window.webkit.messageHandlers.positionChanged"
                                 ".postMessage([generation, scrollY]);"
                       arguments:@{@"html":_html, @"reset":@(_resetScroll), @"position":@(_readerY),
                                   @"generation":@(_documentID)}
                         inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld completionHandler:nil];
    _resetScroll = NO;
}
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    // WebKit can deliver a final scroll from the previous document after Open.
    NSArray *position = message.body;
    if ([position[0] unsignedIntegerValue] != _documentID) return;
    _readerY = MAX(0, [position[1] doubleValue]);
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
    NSMenu *application = menu(@"Bloodletter");
    [application addItemWithTitle:@"Hide Bloodletter" action:@selector(hide:) keyEquivalent:@"h"];
    command(application,@"Quit Bloodletter",@"q",@"quit");
    NSMenu *file = menu(@"File");
    command(file,@"New",@"n",@"new");
    command(file,@"Open…",@"o",@"open");
    command(file,@"Save",@"s",@"save");
    command(file,@"Save As…",@"S",@"saveAs");
    command(file,@"Close",@"w",@"quit");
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
    app.sizes = [NSMenu new];
    for (NSMenu *m in @[view,app.sizes]) {
        command(m,@"Larger Text",@"=",@"larger");
        command(m,@"Smaller Text",@"-",@"smaller");
        command(m,@"Actual Size",@"0",@"reset");
    }
    app.outline = [NSMenu new];
}

void bl_start(const uint8_t *page, size_t n) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        app = [Host new];
        app.store = [StateStore new];
        app.events = [NSMutableArray array];
        NSApp.delegate = app;
        installMenus();
        [NSApp finishLaunching];
        NSWindowStyleMask mask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                                 NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView;
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,1160,810)
                                                      styleMask:mask backing:NSBackingStoreBuffered defer:NO];
        app.window = window;
        window.releasedWhenClosed = NO;
        window.minSize = NSMakeSize(500,400);
        window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        window.titleVisibility = NSWindowTitleHidden;
        window.titlebarAppearsTransparent = YES;
        window.backgroundColor = rgb(0x292a2e);
        window.movableByWindowBackground = YES;
        app.nib = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"drop.fill" accessibilityDescription:@"Bloodletter"]];
        app.nib.contentTintColor = rgb(0xfa8070);
        app.nib.imageScaling = NSImageScaleProportionallyUpOrDown;
        [window.contentView addSubview:app.nib];
        app.name = label(@"",13,0xf1f0ee);
        app.format = label(@"Markdown",11.5,0xbcbcc3);
        app.stats = label(@"",11.5,0xbcbcc3);
        app.stats.alignment = NSTextAlignmentRight;
        app.position = label(@"",11.5,0xbcbcc3);
        app.position.alignment = NSTextAlignmentCenter;
        app.modes = [NSSegmentedControl segmentedControlWithLabels:@[@"Edit",@"Split",@"Read"]
                                                     trackingMode:NSSegmentSwitchTrackingSelectOne target:app action:@selector(mode:)];
        app.modes.segmentStyle = NSSegmentStyleRounded;
        app.modes.selectedSegment = 1;
        app.modes.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium];
        for (int i=0;i<3;i++) {
            NSString *symbol = @[@"pencil",@"rectangle.split.2x1",@"book"][i];
            [app.modes setImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil] forSegment:i];
            [app.modes setWidth:74 forSegment:i];
        }
        [window.contentView addSubview:app.modes];
        app.type = tool(@"Text size",@"textformat",@selector(showSizes:));
        app.list = tool(@"Document outline",@"list.bullet",@selector(showOutline:));

        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,580,720)];
        app.scroll = scroll;
        scroll.hasVerticalScroller = YES;
        scroll.automaticallyAdjustsContentInsets = NO;
        scroll.backgroundColor = rgb(0x202125);
        SourceView *editor = [[SourceView alloc] initWithFrame:scroll.bounds];
        app.editor = editor;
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
        editor.delegate = app;
        scroll.documentView = editor;
        scroll.contentView.postsBoundsChangedNotifications = YES;
        [NSNotificationCenter.defaultCenter addObserver:app selector:@selector(editorScrolled:)
            name:NSViewBoundsDidChangeNotification object:scroll.contentView];
        [window.contentView addSubview:scroll];

        WKWebViewConfiguration *config = [WKWebViewConfiguration new];
        config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        config.defaultWebpagePreferences.allowsContentJavaScript = NO;
        [config.userContentController addScriptMessageHandler:app contentWorld:WKContentWorld.defaultClientWorld
                                                       name:@"positionChanged"];
        [config setURLSchemeHandler:app forURLScheme:@"blood-image"];
        app.reader = [[WKWebView alloc] initWithFrame:NSZeroRect configuration:config];
        app.reader.navigationDelegate = app;
        app.reader.underPageBackgroundColor = rgb(0xfcf9f1);
        [app.reader loadHTMLString:string(page,n) baseURL:[NSURL URLWithString:@"blood-image://local/"]];
        [window.contentView addSubview:app.reader];
        window.delegate = app;
        [app layout];
        [window center];
        [window makeKeyAndOrderFront:nil];
        [window makeFirstResponder:editor];
        [NSApp activate];
    }
}

void bl_next(void) {
    while (!app.events.count) {
        @autoreleasepool {
            NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:NSDate.distantFuture
                                                  inMode:NSDefaultRunLoopMode dequeue:YES];
            if (event) [NSApp sendEvent:event];
            [NSApp updateWindows];
        }
    }
    @autoreleasepool {
        respond(app.events.firstObject);
        [app.events removeObjectAtIndex:0];
    }
}
void bl_stop(void) {
    @autoreleasepool {
        [app.store flush];
        app.store = nil;
        [app.reader.configuration.userContentController removeScriptMessageHandlerForName:@"positionChanged"
                                                                            contentWorld:WKContentWorld.defaultClientWorld];
        [app.reader stopLoading];
        [app.window close];
        app.reader = nil;
        NSApp.delegate = nil;
        app = nil;
    }
}

void bl_source(void) { @autoreleasepool { respond(app.editor.string); } }
void bl_saved_as(const uint8_t *path, size_t len) {
    @autoreleasepool { [app.store saveAs:string(path,len)]; }
}

uint32_t bl_replace(const uint8_t *path, size_t len, const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        app.restoring = YES;
        app.documentID++;
        NSString *text = string(bytes,n);
        ViewState state = [app.store openPath:string(path,len) text:text];
        app.editor.string = text;
        [app.editor.undoManager removeAllActions];
        [app.editor setSelectedRange:state.selection];
        app.editorY = state.editorY;
        app.readerY = state.readerY;
        [app updatePosition];
        app.resetScroll = YES;
        [app restoreFocus];
        return (uint32_t)state.mode;
    }
}
void bl_present(const uint8_t *name, size_t n, const uint8_t *path, size_t len, bool dirty, uint32_t mode, uint32_t zoom) {
    @autoreleasepool {
        NSString *title = string(name,n);
        app.folder = string(path,len).stringByDeletingLastPathComponent;
        app.window.title = title;
        app.window.documentEdited = dirty;
        app.name.stringValue = dirty ? [title stringByAppendingString:@"  •"] : title;
        if (app.scroll.hidden != (mode==2) || app.reader.hidden != (mode==0)) {
            app.modes.selectedSegment = mode;
            app.scroll.hidden = mode==2;
            app.reader.hidden = mode==0;
            [app layout];
            [app.window makeFirstResponder:mode==2 ? (NSView *)app.reader : app.editor];
        }
        if (zoom != app.zoom) {
            app.zoom = zoom;
            app.reader.pageZoom = zoom/100.;
            app.editor.font = [NSFont monospacedSystemFontOfSize:15*zoom/100. weight:NSFontWeightRegular];
            NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
            style.lineHeightMultiple = 1.32;
            app.editor.defaultParagraphStyle = style;
            [app.editor.textStorage addAttribute:NSParagraphStyleAttributeName value:style
                                           range:NSMakeRange(0,app.editor.string.length)];
        }
        if (app.restoring) {
            // Restore after the pane width and font have determined line wrapping.
            if (app.editorY > 0) [app.editor.layoutManager ensureLayoutForTextContainer:app.editor.textContainer];
            [app.editor scrollPoint:NSMakePoint(0, app.editorY)];
            app.restoring = NO;
        }
        [app rememberView];
    }
}

void bl_begin(void) {
    @autoreleasepool {
        [app.outline removeAllItems];
        [app.editor.layoutManager removeTemporaryAttribute:NSStrokeWidthAttributeName forCharacterRange:NSMakeRange(0,app.editor.string.length)];
        [app.editor.layoutManager removeTemporaryAttribute:NSForegroundColorAttributeName forCharacterRange:NSMakeRange(0,app.editor.string.length)];
    }
}
void bl_mark(uint64_t start, uint64_t length, uint32_t color, bool bold) {
    @autoreleasepool {
        if (start+length > app.editor.string.length) return;
        if (bold) [app.editor.layoutManager addTemporaryAttribute:NSStrokeWidthAttributeName value:@(-2.5) forCharacterRange:NSMakeRange(start,length)];
        [app.editor.layoutManager addTemporaryAttribute:NSForegroundColorAttributeName value:rgb(color)
                                     forCharacterRange:NSMakeRange(start,length)];
    }
}
void bl_heading(const uint8_t *text, size_t n, uint64_t level, uint64_t start) {
    @autoreleasepool {
        NSMenuItem *item = [app.outline addItemWithTitle:n?string(text,n):@"Untitled" action:@selector(jump:) keyEquivalent:@""];
        item.tag = start;
        item.target = app;
        item.indentationLevel = level-1;
    }
}
void bl_finish(const uint8_t *stats, size_t n, const uint8_t *html, size_t length) {
    @autoreleasepool {
        app.stats.stringValue = string(stats,n);
        app.list.enabled = app.outline.numberOfItems > 0;
        app.html = string(html,length);
        [app updateReader];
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
        NSModalResponse result = [panel runModal];
        [app restoreFocus];
        respond(result == NSModalResponseOK ? panel.URL.URLByResolvingSymlinksInPath.path : @"");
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
        [app restoreFocus];
        if (result == NSAlertFirstButtonReturn) return 1;
        return discard && result == NSAlertSecondButtonReturn ? 2 : 0;
    }
}
