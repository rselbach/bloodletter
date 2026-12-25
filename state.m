#import "state.h"
#import <sqlite3.h>

// A saved UTF-16 offset can land past EOF or inside a character after an external edit.
static NSUInteger boundary(NSString *text, NSUInteger index) {
    return index < text.length ? [text rangeOfComposedCharacterSequenceAtIndex:index].location : text.length;
}

@implementation StateStore {
    sqlite3 *_db;
    NSString *_path;
    ViewState _state;
    NSTimer *_timer;
    BOOL _pending;
}

- (instancetype)init {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *support = [files URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *directory = [support URLByAppendingPathComponent:@"Bloodletter" isDirectory:YES];
    if (directory) [files createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
    return [self initWithURL:[directory URLByAppendingPathComponent:@"state.sqlite3"]];
}

- (instancetype)initWithURL:(NSURL *)url {
    if (!(self = [super init])) return nil;
    const char *schema =
        "CREATE TABLE IF NOT EXISTS file_state ("
        "path TEXT PRIMARY KEY, mode INTEGER NOT NULL CHECK(mode BETWEEN 0 AND 2),"
        "selection_start INTEGER NOT NULL, selection_length INTEGER NOT NULL,"
        "editor_y REAL NOT NULL, reader_y REAL NOT NULL)";
    if (!url || sqlite3_open(url.fileSystemRepresentation, &_db) != SQLITE_OK ||
        sqlite3_exec(_db, schema, NULL, NULL, NULL) != SQLITE_OK) {
        NSLog(@"Blood Letter couldn't open view state: %s", _db ? sqlite3_errmsg(_db) : "no database");
        sqlite3_close(_db);
        _db = NULL;
    }
    return self;
}

- (void)dealloc { sqlite3_close(_db); }

- (ViewState)openPath:(NSString *)path text:(NSString *)text {
    [self flush];
    _pending = NO;
    _path = [path copy];
    // Open files in Read and keep untitled documents editable in Split.
    _state = (ViewState){.mode = path.length ? 2 : 1};
    if (!_db || !path.length) return _state;

    const char *sql = "SELECT mode, selection_start, selection_length, editor_y, reader_y "
                      "FROM file_state WHERE path = ?";
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(_db, sql, -1, &stmt, NULL);
    if (rc == SQLITE_OK) rc = sqlite3_bind_text(stmt, 1, path.UTF8String, -1, SQLITE_TRANSIENT);
    if (rc == SQLITE_OK) rc = sqlite3_step(stmt);
    if (rc == SQLITE_ROW) {
        NSInteger mode = sqlite3_column_int64(stmt, 0);
        if (mode >= 0 && mode <= 2) _state.mode = mode;
        NSUInteger start = MAX(0, sqlite3_column_int64(stmt, 1));
        NSUInteger length = MAX(0, sqlite3_column_int64(stmt, 2));
        NSUInteger end = boundary(text, start + length);
        start = boundary(text, start);
        _state.selection = NSMakeRange(start, end - start);
        _state.editorY = MAX(0, sqlite3_column_double(stmt, 3));
        _state.readerY = MAX(0, sqlite3_column_double(stmt, 4));
    } else if (rc != SQLITE_DONE) {
        NSLog(@"Blood Letter couldn't read view state: %s", sqlite3_errmsg(_db));
    }
    sqlite3_finalize(stmt);
    return _state;
}

- (void)saveAs:(NSString *)path {
    [self flush];
    _path = [path copy];
    _pending = YES;
    [self flush];
}

- (void)update:(ViewState)state {
    if (_state.mode == state.mode && NSEqualRanges(_state.selection, state.selection) &&
        _state.editorY == state.editorY && _state.readerY == state.readerY) return;
    _state = state;
    if (!_db || !_path.length) return;

    _pending = YES;
    const NSTimeInterval delay = 0.3;
    if (_timer) {
        _timer.fireDate = [NSDate dateWithTimeIntervalSinceNow:delay];
    } else {
        __weak StateStore *store = self;
        _timer = [NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer) {
            [store flush];
        }];
    }
}

- (void)flush {
    [_timer invalidate];
    _timer = nil;
    if (!_pending || !_db || !_path.length) return;

    const char *sql = "INSERT OR REPLACE INTO file_state "
                      "(path, mode, selection_start, selection_length, editor_y, reader_y) "
                      "VALUES (?, ?, ?, ?, ?, ?)";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(_db, sql, -1, &stmt, NULL) == SQLITE_OK &&
        sqlite3_bind_text(stmt, 1, _path.UTF8String, -1, SQLITE_TRANSIENT) == SQLITE_OK &&
        sqlite3_bind_int64(stmt, 2, _state.mode) == SQLITE_OK &&
        sqlite3_bind_int64(stmt, 3, _state.selection.location) == SQLITE_OK &&
        sqlite3_bind_int64(stmt, 4, _state.selection.length) == SQLITE_OK &&
        sqlite3_bind_double(stmt, 5, _state.editorY) == SQLITE_OK &&
        sqlite3_bind_double(stmt, 6, _state.readerY) == SQLITE_OK &&
        sqlite3_step(stmt) == SQLITE_DONE) {
        _pending = NO;
    } else {
        NSLog(@"Blood Letter couldn't save view state: %s", sqlite3_errmsg(_db));
    }
    sqlite3_finalize(stmt);
}
@end
