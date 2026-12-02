#import <Foundation/Foundation.h>
#import <sqlite3.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

static void CAReadRolloutLines(NSString *path, sqlite3_int64 offset, BOOL (^visit)(const uint8_t *, NSUInteger)) {
    if (path.length == 0 || ![path isAbsolutePath]) return;
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return;
    struct stat info;
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || offset > info.st_size) {
        close(fd);
        return;
    }
    // A turn may begin with several large instruction records before Codex writes its context.
    const NSUInteger maxBytes = 8 * 1024 * 1024;
    BOOL skipPartialLine = NO;
    if (offset < 0) {
        offset = MAX((off_t)0, info.st_size - (off_t)maxBytes);
        uint8_t previous = 0;
        skipPartialLine = offset > 0 && (pread(fd, &previous, 1, offset - 1) != 1 || previous != '\n');
    }
    NSMutableData *data = [NSMutableData data];
    uint8_t chunk[64 * 1024];
    NSUInteger lineStart = 0;
    BOOL finished = NO;
    while (!finished && data.length < maxBytes) {
        NSUInteger position = data.length;
        ssize_t count = pread(fd, chunk, MIN(sizeof(chunk), maxBytes - position), offset + position);
        if (count <= 0) break;
        [data appendBytes:chunk length:(NSUInteger)count];
        const uint8_t *bytes = data.bytes;
        while (position < data.length) {
            const uint8_t *newline = memchr(bytes + position, '\n', data.length - position);
            if (!newline) break;
            NSUInteger length = (NSUInteger)(newline - (bytes + lineStart));
            const uint8_t *line = bytes + lineStart;
            position = lineStart + length + 1;
            lineStart = position;
            if (skipPartialLine) { skipPartialLine = NO; continue; }
            if (visit(line, length)) { finished = YES; break; }
        }
    }
    close(fd);
}

static NSString *CAApprovalTurnReviewerAtPath(NSString *path, sqlite3_int64 offset, NSString *turnID) {
    __block NSString *reviewer = nil;
    CAReadRolloutLines(path, offset, ^BOOL(const uint8_t *line, NSUInteger length) {
        if (!memmem(line, length, "\"turn_context\"", sizeof("\"turn_context\"") - 1)) return NO;
        NSData *json = [NSData dataWithBytes:line length:length];
        id record = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
        if (![record isKindOfClass:NSDictionary.class] || ![record[@"type"] isEqual:@"turn_context"]) return NO;
        id payload = record[@"payload"];
        if (![payload isKindOfClass:NSDictionary.class] || ![payload[@"turn_id"] isEqual:turnID]) return NO;
        reviewer = [payload[@"approvals_reviewer"] isKindOfClass:NSString.class] ? payload[@"approvals_reviewer"] : nil;
        return YES;
    });
    return reviewer;
}

static NSString *CAApprovalRolloutPath(NSString *codexHomePath, NSString *threadID) {
    NSString *databasePath = [codexHomePath stringByAppendingPathComponent:@"state_5.sqlite"];
    sqlite3 *database = NULL;
    if (sqlite3_open_v2(databasePath.fileSystemRepresentation, &database,
                        SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL) != SQLITE_OK) {
        if (database) sqlite3_close(database);
        return nil;
    }
    sqlite3_busy_timeout(database, 100);
    sqlite3_stmt *statement = NULL;
    NSString *path = nil;
    const char *sql = "SELECT rollout_path FROM threads WHERE id = ?1 LIMIT 1";
    if (sqlite3_prepare_v2(database, sql, -1, &statement, NULL) == SQLITE_OK) {
        sqlite3_bind_text(statement, 1, threadID.UTF8String, -1, SQLITE_TRANSIENT);
        if (sqlite3_step(statement) == SQLITE_ROW) {
            const unsigned char *value = sqlite3_column_text(statement, 0);
            if (value) path = [NSString stringWithUTF8String:(const char *)value];
        }
    }
    if (statement) sqlite3_finalize(statement);
    sqlite3_close(database);
    return path;
}

static NSString *CAApprovalTurnReviewer(NSString *codexHomePath,
                                       NSString *threadID,
                                       NSString *turnID,
                                       NSString *transcriptPath) {
    if (codexHomePath.length == 0 || threadID.length == 0 || turnID.length == 0 ||
        ![codexHomePath isAbsolutePath]) return nil;
    NSString *historyPath = [codexHomePath stringByAppendingPathComponent:@"thread_history_1.sqlite"];
    sqlite3 *database = NULL;
    sqlite3_int64 offset = -1;
    if (sqlite3_open_v2(historyPath.fileSystemRepresentation, &database,
                        SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL) == SQLITE_OK) {
        sqlite3_busy_timeout(database, 100);
        sqlite3_stmt *statement = NULL;
        const char *sql = "SELECT rollout_byte_offset FROM thread_turns WHERE thread_id = ?1 AND turn_id = ?2 LIMIT 1";
        if (sqlite3_prepare_v2(database, sql, -1, &statement, NULL) == SQLITE_OK) {
            sqlite3_bind_text(statement, 1, threadID.UTF8String, -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(statement, 2, turnID.UTF8String, -1, SQLITE_TRANSIENT);
            if (sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_type(statement, 0) == SQLITE_INTEGER)
                offset = sqlite3_column_int64(statement, 0);
        }
        sqlite3_finalize(statement);
    }
    sqlite3_close(database);

    NSString *reviewer = CAApprovalTurnReviewerAtPath(transcriptPath, offset, turnID);
    if (reviewer) return reviewer;
    NSString *rolloutPath = CAApprovalRolloutPath(codexHomePath, threadID);
    if ([rolloutPath isEqualToString:transcriptPath]) return nil;
    return CAApprovalTurnReviewerAtPath(rolloutPath, offset, turnID);
}
