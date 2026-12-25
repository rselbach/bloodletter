#import "state.h"
#import <assert.h>

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        assert(argc == 2);
        NSURL *url = [NSURL fileURLWithPath:@(argv[1])];
        StateStore *store = [[StateStore alloc] initWithURL:url];
        StateStore *reader = [[StateStore alloc] initWithURL:url];
        NSString *troy = @"/Greendale/Troy's 🎥.md";
        NSString *abed = @"/Greendale/Abed.md";
        NSString *text = @"Troy 🎥 and Abed";

        // A second connection sees the last change without a document switch or Save.
        ViewState view = [store openPath:troy text:text];
        assert(view.mode == 2 && NSEqualRanges(view.selection, NSMakeRange(0,0)));
        view.mode = 0;
        [store update:view];
        view.selection = NSMakeRange(7,4);
        view.editorY = 210.5;
        view.readerY = 320;
        [store update:view];
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
        ViewState saved = [reader openPath:troy text:text];
        assert(saved.mode == 0 && NSEqualRanges(saved.selection, view.selection));
        assert(saved.editorY == view.editorY && saved.readerY == view.readerY);

        // Switching before the timer fires still saves to the outgoing path.
        ViewState other = [store openPath:abed text:text];
        assert(other.mode == 2 && other.editorY == 0 && other.readerY == 0);
        other.mode = 1;
        [store update:other];
        assert([store openPath:troy text:text].mode == 0);
        assert([reader openPath:abed text:text].mode == 1);
        other.mode = 2;
        other.readerY = 150;
        [reader update:other];
        [reader flush];
        ViewState reopened = [store openPath:abed text:text];
        assert(reopened.mode == 2 && reopened.readerY == 150);
        assert(NSEqualRanges([reader openPath:troy text:@"Troy"].selection, NSMakeRange(4,0)));
        assert(NSEqualRanges([reader openPath:troy text:@"Abed: 🎥"].selection, NSMakeRange(6,2)));

        // First save and Save As carry the view forward. Later edits stay independent.
        assert([store openPath:@"" text:text].mode == 1);
        [store update:view];
        [store saveAs:@"/Greendale/Annie.md"];
        assert([reader openPath:@"/Greendale/Annie.md" text:text].mode == 0);
        [store saveAs:@"/Greendale/Britta.md"];
        view.mode = 1;
        [store update:view];
        [store flush];
        assert([reader openPath:@"/Greendale/Britta.md" text:text].mode == 1);
        assert([reader openPath:@"/Greendale/Annie.md" text:text].mode == 0);

        // Each open tab has its own pending write to the same database.
        ViewState left = [store openPath:troy text:text];
        ViewState right = [reader openPath:abed text:text];
        left.selection = NSMakeRange(5,0);
        right.readerY = 640;
        [store update:left];
        [reader update:right];
        [reader flush];
        [store flush];
        assert([reader openPath:troy text:text].selection.location == 5);
        assert([store openPath:abed text:text].readerY == 640);
    }
}
