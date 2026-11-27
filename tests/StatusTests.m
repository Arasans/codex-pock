#import "../CAStatusSource.m"
#import <assert.h>
#import <sqlite3.h>

static void ExecuteSQL(sqlite3 *database, NSString *sql) {
    char *error = NULL;
    int result = sqlite3_exec(database, sql.UTF8String, NULL, NULL, &error);
    if (result != SQLITE_OK) fprintf(stderr, "SQLite fixture error: %s\n", error ?: "unknown");
    sqlite3_free(error);
    assert(result == SQLITE_OK);
}

int main(void) {
    @autoreleasepool {
        NSURL *requests = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
        assert([NSFileManager.defaultManager createDirectoryAtURL:requests withIntermediateDirectories:NO attributes:nil error:NULL]);
        NSString *threadA = @"20000000-0000-4000-8000-000000000001";
        NSString *threadB = @"20000000-0000-4000-8000-000000000002";
        NSString *turnA = NSUUID.UUID.UUIDString.lowercaseString;
        NSMutableDictionary *a = [@{@"state":@"working", @"thread":threadA, @"turn":turnA, @"observed":@12} mutableCopy];
        NSDictionary *b = @{@"state":@"question", @"thread":threadB, @"observed":@15};
        assert([currentStatus(nil, requests)[@"state"] isEqual:@"unknown"]);
        assert([currentStatus(@[], requests)[@"state"] isEqual:@"ready"]);
        assert([currentStatus(@[a], requests)[@"state"] isEqual:@"working"]);
        assert([currentStatus((@[a, b]), requests)[@"thread"] isEqual:threadB]);
        NSDictionary *permission = @{@"turn":turnA, @"permissions":@[@"example"], @"questions":@[]};
        NSURL *marker = [requests URLByAppendingPathComponent:[threadA stringByAppendingPathExtension:@"json"]];
        assert([[NSJSONSerialization dataWithJSONObject:permission options:0 error:NULL] writeToURL:marker atomically:YES]);
        assert([currentStatus((@[a, b]), requests)[@"state"] isEqual:@"permission"]);
        assert([currentStatus((@[a, b]), requests)[@"thread"] isEqual:threadA]);
        a[@"turn"] = NSUUID.UUID.UUIDString;
        assert([currentStatus(@[a], requests)[@"state"] isEqual:@"working"]);
        // A marker can only signal a request for an active matching turn.
        assert([currentStatus(@[], requests)[@"state"] isEqual:@"ready"]);
        assert([NSFileManager.defaultManager removeItemAtURL:requests error:NULL]);
        puts("OK: idle, unavailable, working, question, permission, priority, stale turn");

        NSURL *codexHome = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        NSURL *sqliteDirectory = [codexHome URLByAppendingPathComponent:@"sqlite" isDirectory:YES];
        assert([NSFileManager.defaultManager createDirectoryAtURL:sqliteDirectory withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSURL *activeURL = [sqliteDirectory URLByAppendingPathComponent:@"codex.db"];
        NSURL *historyURL = [codexHome URLByAppendingPathComponent:@"thread_history_1.sqlite"];
        sqlite3 *database = NULL;
        assert(sqlite3_open(activeURL.fileSystemRepresentation, &database) == SQLITE_OK);
        ExecuteSQL(database, @"CREATE TABLE active_chat_turns(thread_id TEXT, observed_at_ms INTEGER)");
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO active_chat_turns VALUES('%@', %lld)", threadA, (long long)(NSDate.date.timeIntervalSince1970 * 1000.0)]);
        sqlite3_close(database);

        assert(sqlite3_open(historyURL.fileSystemRepresentation, &database) == SQLITE_OK);
        ExecuteSQL(database, @"CREATE TABLE thread_turns(thread_id TEXT, turn_id TEXT, status TEXT, started_at INTEGER)");
        ExecuteSQL(database, @"CREATE TABLE thread_items(thread_id TEXT, turn_id TEXT, rollout_ordinal INTEGER, item_id TEXT, item_type TEXT, item_json TEXT)");
        NSString *activeTurn = @"30000000-0000-4000-8000-000000000001";
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO thread_turns VALUES('%@', '%@', 'inProgress', 1)", threadA, activeTurn]);
        NSDate *launchDate = [NSDate dateWithTimeIntervalSinceNow:-2.0];
        NSArray<NSDictionary *> *(^readActivities)(void) = ^{
            return [CAActivityStore activitiesAtHome:codexHome launchDate:launchDate];
        };
        assert([readActivities().firstObject[@"state"] isEqual:@"working"]);
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO thread_items VALUES('%@', '%@', 1, 'call-1', 'agentMessage', '{\"delivery\":\"async\",\"questions\":[{\"title\":\"Continue?\"}]}')", threadA, activeTurn]);
        assert([readActivities().firstObject[@"state"] isEqual:@"question"]);
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO thread_items VALUES('%@', '%@', 2, 'reply-1', 'userMessage', '{\"content\":[{\"type\":\"text\",\"text\":\"<send_user_message_question_reply>{\\\"questionItemId\\\":[\\\"request_user_input_async\\\",\\\"call-1\\\",0]}</send_user_message_question_reply>\"}]}')", threadA, activeTurn]);
        assert([readActivities().firstObject[@"state"] isEqual:@"working"]);
        sqlite3_close(database);
        assert([NSFileManager.defaultManager removeItemAtURL:codexHome error:NULL]);
        puts("OK: active turn, unanswered form, structured form reply");
    }
}
