#import <Foundation/Foundation.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <stdio.h>
#import <CommonCrypto/CommonDigest.h>
#import <sqlite3.h>

static NSString * const HookStateDirectory = @"Library/Application Support/CodexPock/requests";
static const NSInteger HookStateVersion = 2;
static const NSUInteger MaximumInputBytes = 8 * 1024 * 1024;

static NSString *StringValue(id value) {
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static BOOL IsCanonicalUUID(NSString *value) {
    if (value.length != 36) return NO;
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        BOOL dash = (i == 8 || i == 13 || i == 18 || i == 23);
        BOOL hex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
        if (dash ? c != '-' : !hex) return NO;
    }
    return YES;
}

static NSData *ReadStdin(void) {
    NSMutableData *data = [NSMutableData data];
    uint8_t buffer[4096];
    size_t count;
    while ((count = fread(buffer, 1, sizeof(buffer), stdin)) > 0) {
        if (data.length + count > MaximumInputBytes) return nil;
        [data appendBytes:buffer length:count];
    }
    return data;
}

static NSString *InputDigestKey(NSDictionary *input, NSString *toolName) {
    id toolInput = input[@"tool_input"];
    id identity = nil;
    if ([toolName isEqualToString:@"Bash"] || [toolName isEqualToString:@"apply_patch"]) {
        identity = [toolInput isKindOfClass:NSDictionary.class] ? StringValue(toolInput[@"command"]) : nil;
    } else if ([toolInput isKindOfClass:NSDictionary.class] && [toolInput count] > 0) {
        identity = toolInput;
    } else if ([toolInput isKindOfClass:NSArray.class] && [toolInput count] > 0) {
        identity = toolInput;
    }
    if (!identity) return nil;

    NSData *canonical = [NSJSONSerialization dataWithJSONObject:@{@"tool": toolName, @"input": identity}
                                                        options:NSJSONWritingSortedKeys error:nil];
    if (!canonical) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(canonical.bytes, (CC_LONG)canonical.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return [@"sha256:" stringByAppendingString:hex];
}

static NSString *RequestKey(NSDictionary *input, NSString *toolName) {
    NSString *toolUseID = StringValue(input[@"tool_use_id"]);
    return toolUseID.length > 0 ? [@"id:" stringByAppendingString:toolUseID] : InputDigestKey(input, toolName);
}

static void AddRequest(NSMutableArray<NSString *> *requests, NSString *key) {
    if (!key) return;
    if ([key hasPrefix:@"id:"] && [requests containsObject:key]) return;
    [requests addObject:key];
}

static BOOL RemoveRequest(NSMutableArray<NSString *> *requests, NSString *key) {
    NSUInteger index = key ? [requests indexOfObject:key] : NSNotFound;
    if (index == NSNotFound) return NO;
    [requests removeObjectAtIndex:index];
    return YES;
}

static NSArray<NSString *> *LegacyIDRequests(id value) {
    if (![value isKindOfClass:NSArray.class]) return @[];
    NSMutableArray<NSString *> *valid = [NSMutableArray array];
    for (id key in value) {
        if ([key isKindOfClass:NSString.class] && [key hasPrefix:@"id:"] && [key length] > 3 && ![valid containsObject:key])
            [valid addObject:key];
    }
    return valid;
}

static NSString *TurnApprovalsReviewer(NSDictionary *input, NSString *threadID) {
    NSString *turnID = StringValue(input[@"turn_id"]);
    NSString *transcriptPath = StringValue(input[@"transcript_path"]);
    NSString *codexHome = StringValue(NSProcessInfo.processInfo.environment[@"CODEX_HOME"]);
    NSString *home = StringValue(NSProcessInfo.processInfo.environment[@"HOME"]);
    if (turnID.length == 0 || transcriptPath.length == 0 || ![transcriptPath isAbsolutePath]) return nil;
    if (codexHome.length == 0) codexHome = [home stringByAppendingPathComponent:@".codex"];
    if (![codexHome isAbsolutePath]) return nil;

    NSString *databasePath = [codexHome stringByAppendingPathComponent:@"thread_history_1.sqlite"];
    sqlite3 *database = NULL;
    if (sqlite3_open_v2(databasePath.fileSystemRepresentation, &database,
                        SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL) != SQLITE_OK) {
        if (database) sqlite3_close(database);
        return nil;
    }
    sqlite3_busy_timeout(database, 100);
    sqlite3_stmt *statement = NULL;
    const char *sql = "SELECT rollout_byte_offset FROM thread_turns WHERE thread_id = ?1 AND turn_id = ?2 LIMIT 1";
    sqlite3_int64 offset = -1;
    if (sqlite3_prepare_v2(database, sql, -1, &statement, NULL) == SQLITE_OK) {
        sqlite3_bind_text(statement, 1, threadID.UTF8String, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(statement, 2, turnID.UTF8String, -1, SQLITE_TRANSIENT);
        if (sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_type(statement, 0) == SQLITE_INTEGER)
            offset = sqlite3_column_int64(statement, 0);
    }
    if (statement) sqlite3_finalize(statement);
    sqlite3_close(database);
    if (offset < 0) return nil;

    int transcriptFD = open(transcriptPath.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (transcriptFD < 0) return nil;
    struct stat info;
    if (fstat(transcriptFD, &info) != 0 || !S_ISREG(info.st_mode) || offset > info.st_size) {
        close(transcriptFD);
        return nil;
    }
    uint8_t bytes[64 * 1024];
    ssize_t count = pread(transcriptFD, bytes, sizeof(bytes), (off_t)offset);
    close(transcriptFD);
    if (count <= 0) return nil;

    NSUInteger start = 0;
    for (NSUInteger i = 0; i < (NSUInteger)count; i++) {
        if (bytes[i] != '\n') continue;
        NSData *line = [NSData dataWithBytes:bytes + start length:i - start];
        start = i + 1;
        NSDictionary *record = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
        if (![record isKindOfClass:NSDictionary.class] || ![record[@"type"] isEqual:@"turn_context"]) continue;
        NSDictionary *payload = [record[@"payload"] isKindOfClass:NSDictionary.class] ? record[@"payload"] : nil;
        if (![StringValue(payload[@"turn_id"]) isEqualToString:turnID]) continue;
        return StringValue(payload[@"approvals_reviewer"]);
    }
    return nil;
}

static BOOL IsAutoReviewedPermissionTool(NSString *toolName) {
    return [toolName isEqualToString:@"Bash"] || [toolName isEqualToString:@"apply_patch"] ||
           [toolName hasPrefix:@"mcp__"];
}

static BOOL IsAutoReviewedPermission(NSDictionary *input, NSString *threadID, NSString *toolName) {
    if (!IsAutoReviewedPermissionTool(toolName)) return NO;
    return [TurnApprovalsReviewer(input, threadID) isEqualToString:@"auto_review"];
}

static NSDictionary *ReadState(NSString *statePath) {
    NSData *oldData = [NSData dataWithContentsOfFile:statePath];
    NSDictionary *old = oldData ? [NSJSONSerialization JSONObjectWithData:oldData options:0 error:nil] : nil;
    if (![old isKindOfClass:NSDictionary.class]) old = nil;

    NSString *oldTurn = StringValue(old[@"turn"]) ?: @"";
    BOOL currentVersion = [old[@"schemaVersion"] integerValue] == HookStateVersion;
    NSArray *permissions = currentVersion && [old[@"permissions"] isKindOfClass:NSArray.class] ? old[@"permissions"] : LegacyIDRequests(old[@"permissions"]);
    NSArray *questions = currentVersion && [old[@"questions"] isKindOfClass:NSArray.class] ? old[@"questions"] : LegacyIDRequests(old[@"questions"]);
    return @{
        @"schemaVersion": @(HookStateVersion),
        @"_migrated": @(!currentVersion),
        @"turn": oldTurn,
        @"permissions": [permissions mutableCopy],
        @"questions": [questions mutableCopy],
        @"updatedAt": @((long long)NSDate.date.timeIntervalSince1970)
    };
}

static BOOL WriteStateAtomically(NSDictionary *state, NSString *path, NSString *directory) {
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:state options:NSJSONWritingSortedKeys error:&error];
    if (!data) return NO;

    NSString *tempPath = [directory stringByAppendingPathComponent:
        [NSString stringWithFormat:@".%@.%@.tmp", path.lastPathComponent, NSUUID.UUID.UUIDString]];
    int fd = open(tempPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) return NO;

    const uint8_t *bytes = data.bytes;
    size_t remaining = data.length;
    BOOL ok = YES;
    while (remaining > 0) {
        ssize_t written = write(fd, bytes, remaining);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) { ok = NO; break; }
        bytes += written;
        remaining -= (size_t)written;
    }
    if (ok && fsync(fd) != 0) ok = NO;
    close(fd);

    if (ok && rename(tempPath.fileSystemRepresentation, path.fileSystemRepresentation) != 0) ok = NO;
    if (!ok) unlink(tempPath.fileSystemRepresentation);
    if (ok) {
        int dirFD = open(directory.fileSystemRepresentation, O_RDONLY);
        if (dirFD >= 0) { fsync(dirFD); close(dirFD); }
    }
    return ok;
}

static void UpdateState(NSDictionary *input) {
    NSString *sessionID = StringValue(input[@"session_id"]);
    if (!IsCanonicalUUID(sessionID)) return;
    NSString *threadID = sessionID.lowercaseString;
    NSString *event = StringValue(input[@"hook_event_name"]);
    NSString *home = StringValue([NSProcessInfo.processInfo.environment objectForKey:@"HOME"]);
    if (home.length == 0 || ![home isAbsolutePath]) return;

    NSString *directory = [home stringByAppendingPathComponent:HookStateDirectory];
    NSString *statePath = [directory stringByAppendingPathComponent:[threadID stringByAppendingString:@".json"]];
    if ([event isEqualToString:@"PostToolUse"] && ![NSFileManager.defaultManager fileExistsAtPath:statePath]) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:nil]) return;
    chmod(directory.fileSystemRepresentation, 0700);

    NSString *lockPath = [directory stringByAppendingPathComponent:[threadID stringByAppendingString:@".lock"]];
    int lockFD = open(lockPath.fileSystemRepresentation, O_RDWR | O_CREAT | O_NOFOLLOW, 0600);
    if (lockFD < 0 || flock(lockFD, LOCK_EX) != 0) { if (lockFD >= 0) close(lockFD); return; }

    NSString *turnID = StringValue(input[@"turn_id"]);
    NSDictionary *state = ReadState(statePath);
    NSMutableArray<NSString *> *permissions = [state[@"permissions"] mutableCopy];
    NSMutableArray<NSString *> *questions = [state[@"questions"] mutableCopy];
    NSString *toolName = StringValue(input[@"tool_name"]) ?: @"";
    NSString *stateTurn = StringValue(state[@"turn"]) ?: @"";

    if ([event isEqualToString:@"UserPromptSubmit"]) {
        stateTurn = turnID ?: stateTurn;
        [permissions removeAllObjects];
        [questions removeAllObjects];
    } else if ([event isEqualToString:@"SessionStart"]) {
        stateTurn = turnID ?: @"";
        [permissions removeAllObjects];
        [questions removeAllObjects];
    } else if (turnID.length > 0 && stateTurn.length > 0 && ![turnID isEqualToString:stateTurn]) {
        if ([state[@"_migrated"] boolValue]) {
            NSDictionary *migrated = @{@"schemaVersion": @(HookStateVersion), @"turn": stateTurn,
                                       @"permissions": permissions, @"questions": questions,
                                       @"updatedAt": @((long long)NSDate.date.timeIntervalSince1970)};
            WriteStateAtomically(migrated, statePath, directory);
        }
        flock(lockFD, LOCK_UN);
        close(lockFD);
        return;
    } else if (turnID.length > 0 && stateTurn.length == 0) {
        stateTurn = turnID;
    }

    if ([event isEqualToString:@"UserPromptSubmit"] || [event isEqualToString:@"SessionStart"]) {
        // These events only reset state above.
    } else if ([event isEqualToString:@"PermissionRequest"]) {
        if (!IsAutoReviewedPermission(input, threadID, toolName)) AddRequest(permissions, RequestKey(input, toolName));
    } else if ([event isEqualToString:@"PreToolUse"]) {
        if ([toolName isEqualToString:@"request_user_input"]) {
            AddRequest(questions, RequestKey(input, toolName));
        }
    } else if ([event isEqualToString:@"PostToolUse"]) {
        NSString *requestKey = permissions.count || questions.count ? RequestKey(input, toolName) : nil;
        BOOL removedPermission = RemoveRequest(permissions, requestKey);
        BOOL removedQuestion = RemoveRequest(questions, requestKey);
        if (requestKey && [requestKey hasPrefix:@"id:"]) {
            NSString *digestKey = InputDigestKey(input, toolName);
            if (!removedPermission) removedPermission = RemoveRequest(permissions, digestKey);
            if (!removedQuestion) removedQuestion = RemoveRequest(questions, digestKey);
        }
        if (!removedPermission && !removedQuestion && ![state[@"_migrated"] boolValue]) {
            flock(lockFD, LOCK_UN);
            close(lockFD);
            return;
        }
    } else if ([event isEqualToString:@"Stop"] || [event isEqualToString:@"Interrupt"] || [event isEqualToString:@"SessionEnd"]) {
        [permissions removeAllObjects];
        [questions removeAllObjects];
        if ([event isEqualToString:@"SessionEnd"]) stateTurn = @"";
    } else {
        flock(lockFD, LOCK_UN);
        close(lockFD);
        return;
    }

    NSDictionary *updated = @{@"schemaVersion": @(HookStateVersion), @"turn": stateTurn, @"permissions": permissions, @"questions": questions,
                              @"updatedAt": @((long long)NSDate.date.timeIntervalSince1970)};
    WriteStateAtomically(updated, statePath, directory);
    flock(lockFD, LOCK_UN);
    close(lockFD);
}

int main(void) {
    @autoreleasepool {
        NSData *data = ReadStdin();
        if (!data) return 0;
        NSDictionary *input = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([input isKindOfClass:NSDictionary.class]) UpdateState(input);
    }
    return 0;
}
