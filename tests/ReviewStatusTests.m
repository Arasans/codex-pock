#import "../CAActivityStore.m"
#import <assert.h>
#import <sqlite3.h>

static void RunSQL(sqlite3 *database, NSString *sql) {
    char *error = NULL;
    int result = sqlite3_exec(database, sql.UTF8String, NULL, NULL, &error);
    if (result != SQLITE_OK) fprintf(stderr, "SQLite fixture error: %s\n", error ?: "unknown");
    sqlite3_free(error);
    assert(result == SQLITE_OK);
}

static BOOL ReadAutoReview(NSURL *home, NSString *thread) {
    NSArray *rows = [CAActivityStore activitiesAtHome:home launchDate:[NSDate dateWithTimeIntervalSinceNow:-2.0]];
    for (NSDictionary *row in rows) {
        if ([row[@"thread"] isEqual:thread]) return [row[@"autoReview"] boolValue];
    }
    assert(NO && "fixture activity missing");
    return NO;
}

int main(void) {
    @autoreleasepool {
        NSURL *home = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        NSURL *sqliteDirectory = [home URLByAppendingPathComponent:@"sqlite" isDirectory:YES];
        assert([NSFileManager.defaultManager createDirectoryAtURL:sqliteDirectory withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSString *mainThread = @"40000000-0000-4000-8000-000000000001";
        NSString *guardianThread = @"40000000-0000-4000-8000-000000000002";
        NSString *rootTurn = @"50000000-0000-4000-8000-000000000001";
        NSString *otherTurn = @"50000000-0000-4000-8000-000000000002";
        sqlite3 *db = NULL;

        NSURL *activeURL = [sqliteDirectory URLByAppendingPathComponent:@"codex.db"];
        assert(sqlite3_open(activeURL.fileSystemRepresentation, &db) == SQLITE_OK);
        RunSQL(db, @"CREATE TABLE active_chat_turns(thread_id TEXT, observed_at_ms INTEGER)");
        RunSQL(db, [NSString stringWithFormat:@"INSERT INTO active_chat_turns VALUES('%@', %lld)", mainThread, (long long)(NSDate.date.timeIntervalSince1970 * 1000.0)]);
        RunSQL(db, @"CREATE TABLE local_thread_catalog(host_id TEXT, thread_id TEXT, display_title TEXT)");
        sqlite3_close(db);

        NSURL *historyURL = [home URLByAppendingPathComponent:@"thread_history_1.sqlite"];
        assert(sqlite3_open(historyURL.fileSystemRepresentation, &db) == SQLITE_OK);
        RunSQL(db, @"CREATE TABLE thread_turns(thread_id TEXT, turn_id TEXT, rollout_ordinal INTEGER, status TEXT, started_at INTEGER, root_turn_id TEXT)");
        RunSQL(db, @"CREATE TABLE thread_items(thread_id TEXT, turn_id TEXT, item_id TEXT, rollout_ordinal INTEGER, item_type TEXT, item_json TEXT)");
        RunSQL(db, [NSString stringWithFormat:@"INSERT INTO thread_turns VALUES('%@','%@',1,'inProgress',1,NULL)", mainThread, rootTurn]);
        sqlite3_close(db);

        NSURL *stateURL = [home URLByAppendingPathComponent:@"state_5.sqlite"];
        assert(sqlite3_open(stateURL.fileSystemRepresentation, &db) == SQLITE_OK);
        RunSQL(db, @"CREATE TABLE threads(id TEXT, source TEXT)");
        RunSQL(db, [NSString stringWithFormat:@"INSERT INTO threads VALUES('%@','{\"subagent\":{\"other\":\"guardian\"}}')", guardianThread]);
        sqlite3_close(db);

        // An in-progress Guardian child rooted at the exact active main turn is visible.
        assert(sqlite3_open(historyURL.fileSystemRepresentation, &db) == SQLITE_OK);
        RunSQL(db, [NSString stringWithFormat:@"INSERT INTO thread_turns VALUES('%@','%@',1,'inProgress',1,'%@')", guardianThread, NSUUID.UUID.UUIDString.lowercaseString, rootTurn]);
        sqlite3_close(db);
        assert(ReadAutoReview(home, mainThread));

        // Another root turn must not leak a stale review into this session.
        assert(sqlite3_open(historyURL.fileSystemRepresentation, &db) == SQLITE_OK);
        RunSQL(db, [NSString stringWithFormat:@"UPDATE thread_turns SET root_turn_id='%@' WHERE thread_id='%@'", otherTurn, guardianThread]);
        sqlite3_close(db);
        assert(!ReadAutoReview(home, mainThread));

        // A completed latest child turn clears an older in-progress turn for the same root.
        assert(sqlite3_open(historyURL.fileSystemRepresentation, &db) == SQLITE_OK);
        RunSQL(db, [NSString stringWithFormat:@"UPDATE thread_turns SET root_turn_id='%@' WHERE thread_id='%@'", rootTurn, guardianThread]);
        RunSQL(db, [NSString stringWithFormat:@"INSERT INTO thread_turns VALUES('%@','%@',2,'completed',2,'%@')", guardianThread, NSUUID.UUID.UUIDString.lowercaseString, rootTurn]);
        sqlite3_close(db);
        assert(!ReadAutoReview(home, mainThread));

        // The active status is independent of the existing working/question state.
        assert(sqlite3_open(historyURL.fileSystemRepresentation, &db) == SQLITE_OK);
        RunSQL(db, [NSString stringWithFormat:@"UPDATE thread_turns SET status='inProgress' WHERE thread_id='%@' AND rollout_ordinal=2", guardianThread]);
        sqlite3_close(db);
        NSArray *rows = [CAActivityStore activitiesAtHome:home launchDate:[NSDate dateWithTimeIntervalSinceNow:-2.0]];
        NSDictionary *activity = [rows filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"thread == %@", mainThread]].firstObject;
        assert([activity[@"state"] isEqual:@"working"] && [activity[@"autoReview"] boolValue]);

        assert([NSFileManager.defaultManager removeItemAtURL:home error:NULL]);
        puts("OK: exact Guardian root, active latest turn, terminal clearing, and separate state flag");
    }
}
