#import <Foundation/Foundation.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <stdio.h>

static NSString * const HookStateDirectory = @"Library/Application Support/CodexPock/requests";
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

static NSString *UniqueRequestKey(NSDictionary *input, NSString *toolName) {
    NSString *toolUseID = StringValue(input[@"tool_use_id"]);
    if (toolUseID.length > 0) return [@"id:" stringByAppendingString:toolUseID];
    return [NSString stringWithFormat:@"fallback:%@:%@", toolName, NSUUID.UUID.UUIDString.lowercaseString];
}

static BOOL IsFallbackForTool(NSString *key, NSString *toolName) {
    NSString *prefix = [NSString stringWithFormat:@"fallback:%@:", toolName];
    return [key hasPrefix:prefix];
}

static BOOL CanRemoveRequest(NSArray<NSString *> *requests, NSDictionary *input, NSString *toolName) {
    NSString *toolUseID = StringValue(input[@"tool_use_id"]);
    if (toolUseID.length > 0 && [requests containsObject:[@"id:" stringByAppendingString:toolUseID]]) return YES;
    NSUInteger fallbackCount = 0;
    for (NSString *key in requests) {
        if (IsFallbackForTool(key, toolName) && ++fallbackCount > 1) return NO;
    }
    return fallbackCount == 1;
}

static void RemoveRequest(NSMutableArray<NSString *> *requests, NSDictionary *input, NSString *toolName) {
    NSString *toolUseID = StringValue(input[@"tool_use_id"]);
    if (toolUseID.length > 0) {
        NSString *key = [@"id:" stringByAppendingString:toolUseID];
        if ([requests containsObject:key]) {
            [requests removeObject:key];
            return;
        }
    }

    NSMutableArray<NSString *> *fallbacks = [NSMutableArray array];
    for (NSString *key in requests) {
        if (IsFallbackForTool(key, toolName)) [fallbacks addObject:key];
    }
    // PermissionRequest does not document tool_use_id. Clear a fallback only when
    // exactly one same-tool request is outstanding; ambiguity must not clear another call.
    if (fallbacks.count == 1) [requests removeObject:fallbacks.firstObject];
}

static NSDictionary *ReadState(NSString *statePath) {
    NSData *oldData = [NSData dataWithContentsOfFile:statePath];
    NSDictionary *old = oldData ? [NSJSONSerialization JSONObjectWithData:oldData options:0 error:nil] : nil;
    if (![old isKindOfClass:NSDictionary.class]) old = nil;

    NSString *oldTurn = StringValue(old[@"turn"]) ?: @"";
    NSArray *permissions = [old[@"permissions"] isKindOfClass:NSArray.class] ? old[@"permissions"] : @[];
    NSArray *questions = [old[@"questions"] isKindOfClass:NSArray.class] ? old[@"questions"] : @[];
    return @{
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
        flock(lockFD, LOCK_UN);
        close(lockFD);
        return;
    } else if (turnID.length > 0 && stateTurn.length == 0) {
        stateTurn = turnID;
    }

    if ([event isEqualToString:@"UserPromptSubmit"] || [event isEqualToString:@"SessionStart"]) {
        // These events only reset state above.
    } else if ([event isEqualToString:@"PermissionRequest"]) {
        NSString *key = UniqueRequestKey(input, toolName);
        if (![permissions containsObject:key]) [permissions addObject:key];
    } else if ([event isEqualToString:@"PreToolUse"]) {
        if ([toolName isEqualToString:@"request_user_input"]) {
            NSString *key = UniqueRequestKey(input, toolName);
            if (![questions containsObject:key]) [questions addObject:key];
        }
    } else if ([event isEqualToString:@"PostToolUse"]) {
        if (CanRemoveRequest(permissions, input, toolName)) {
            RemoveRequest(permissions, input, toolName);
        } else if (CanRemoveRequest(questions, input, toolName)) {
            RemoveRequest(questions, input, toolName);
        } else {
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

    NSDictionary *updated = @{@"turn": stateTurn, @"permissions": permissions, @"questions": questions,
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
