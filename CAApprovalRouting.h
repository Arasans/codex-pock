#import <Foundation/Foundation.h>
#import <sqlite3.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *CAApprovalTurnReviewerAtPath(NSString *path, sqlite3_int64 offset, NSString *turnID) {
    if (path.length == 0 || ![path isAbsolutePath] || offset < 0) return nil;
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return nil;
    struct stat info;
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || offset > info.st_size) {
        close(fd);
        return nil;
    }
    uint8_t bytes[64 * 1024];
    ssize_t count = pread(fd, bytes, sizeof(bytes), (off_t)offset);
    close(fd);
    if (count <= 0) return nil;

    NSUInteger start = 0;
    for (NSUInteger i = 0; i < (NSUInteger)count; i++) {
        if (bytes[i] != '\n') continue;
        NSData *line = [NSData dataWithBytes:bytes + start length:i - start];
        start = i + 1;
        NSDictionary *record = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
        if (![record isKindOfClass:NSDictionary.class] || ![record[@"type"] isEqual:@"turn_context"]) continue;
        NSDictionary *payload = [record[@"payload"] isKindOfClass:NSDictionary.class] ? record[@"payload"] : nil;
        if (![payload[@"turn_id"] isEqual:turnID]) continue;
        return [payload[@"approvals_reviewer"] isKindOfClass:NSString.class] ? payload[@"approvals_reviewer"] : nil;
    }
    return nil;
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

static BOOL CAApprovalTurnUsesAutoReview(NSString *codexHomePath,
                                         NSString *threadID,
                                         NSString *turnID,
                                         NSString *transcriptPath) {
    if (codexHomePath.length == 0 || threadID.length == 0 || turnID.length == 0 ||
        ![codexHomePath isAbsolutePath]) return NO;
    NSString *historyPath = [codexHomePath stringByAppendingPathComponent:@"thread_history_1.sqlite"];
    sqlite3 *database = NULL;
    if (sqlite3_open_v2(historyPath.fileSystemRepresentation, &database,
                        SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL) != SQLITE_OK) {
        if (database) sqlite3_close(database);
        return NO;
    }
    sqlite3_busy_timeout(database, 100);
    sqlite3_stmt *statement = NULL;
    sqlite3_int64 offset = -1;
    const char *sql = "SELECT rollout_byte_offset FROM thread_turns WHERE thread_id = ?1 AND turn_id = ?2 LIMIT 1";
    if (sqlite3_prepare_v2(database, sql, -1, &statement, NULL) == SQLITE_OK) {
        sqlite3_bind_text(statement, 1, threadID.UTF8String, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(statement, 2, turnID.UTF8String, -1, SQLITE_TRANSIENT);
        if (sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_type(statement, 0) == SQLITE_INTEGER)
            offset = sqlite3_column_int64(statement, 0);
    }
    if (statement) sqlite3_finalize(statement);
    sqlite3_close(database);
    if (offset < 0) return NO;

    NSString *reviewer = CAApprovalTurnReviewerAtPath(transcriptPath, offset, turnID);
    if (reviewer) return [reviewer isEqual:@"auto_review"];
    NSString *rolloutPath = CAApprovalRolloutPath(codexHomePath, threadID);
    if ([rolloutPath isEqualToString:transcriptPath]) return NO;
    reviewer = CAApprovalTurnReviewerAtPath(rolloutPath, offset, turnID);
    return [reviewer isEqual:@"auto_review"];
}
