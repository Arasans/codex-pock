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
        __block NSString *state = nil;
        __block NSUInteger updates = 0;
        CAStatusSource *source = [[CAStatusSource alloc] initWithUpdate:^(NSString *value) {
            state = value;
            ++updates;
        }];
        void (^apply)(NSArray *, NSString *) = ^(NSArray *activities, NSString *fallback) {
            [source acceptRows:sessionRows(activities, requests) fallback:fallback];
        };
        apply(nil, @"unknown");
        assert([state isEqual:@"unknown"]);
        apply(@[], @"ready");
        assert([state isEqual:@"ready"] && source.sessionCount == 0);
        apply(@[a], @"ready");
        assert([state isEqual:@"working"] && [source.targetThread isEqual:threadA]);
        apply(@[b, a], @"ready");
        assert([source.targetThread isEqual:threadB] && source.sessionCount == 2 && source.selectedIndex == 1);
        NSURL *marker = [requests URLByAppendingPathComponent:[threadA stringByAppendingPathExtension:@"json"]];
        NSMutableDictionary *permission = [@{@"turn":turnA, @"permissions":@[@"fallback:Bash:old"], @"questions":@[]} mutableCopy];
        void (^writeMarker)(void) = ^{
            assert([[NSJSONSerialization dataWithJSONObject:permission options:0 error:NULL] writeToURL:marker atomically:YES]);
        };
        writeMarker();
        apply(@[a, b], @"ready");
        assert([state isEqual:@"question"]);  // Never resurrect pre-upgrade orphan markers.
        permission[@"permissions"] = @[@"id:call-a"];
        writeMarker();
        apply(@[a, b], @"ready");
        assert([state isEqual:@"permission"]); // A legacy request with an exact call ID is still actionable.
        permission[@"schemaVersion"] = @2;
        writeMarker();
        apply(@[a, b], @"ready");
        assert([state isEqual:@"permission"] && [source.targetThread isEqual:threadA] && source.attentionCount == 1);
        [source cycleBy:-1];
        assert([source.targetThread isEqual:threadB] && [state isEqual:@"question"] && source.attentionCount == 1);
        a[@"observed"] = @90;
        apply(@[b, a], @"ready");
        assert([source.targetThread isEqual:threadB]); // Polls leave a swiped-to chat selected.
        [source cycleBy:1];
        assert([source.targetThread isEqual:threadA] && source.selectedIndex == 0);
        a[@"turn"] = NSUUID.UUID.UUIDString;
        apply(@[a,b], @"ready");
        assert([state isEqual:@"working"]); // Markers from closed turns have no effect.
        NSUInteger previousUpdates = updates;
        a[@"label"] = @"Release notes";
        apply(@[a,b], @"ready");
        assert(updates == previousUpdates + 1 && [source.sessionLabel isEqual:@"Release notes"]);
        apply(@[a,b], @"ready");
        assert(updates == previousUpdates + 1); // An identical poll leaves the button alone.
        apply(@[b], @"ready");
        assert([source.targetThread isEqual:threadB] && source.selectedIndex == 0 && source.attentionCount == 0);
        [source cycleBy:1];
        assert([source.targetThread isEqual:threadB]);
        apply(@[], @"offline");
        assert([state isEqual:@"offline"] && !source.targetThread);
        NSDictionary *recent = @{@"thread":threadA, @"turn":turnA, @"state":@"ready", @"observed":@100};
        NSDictionary *busy = @{@"thread":threadB, @"state":@"working", @"observed":@12};
        apply(@[busy, recent], @"ready");
        assert(source.sessionCount == 2 && [source.targetThread isEqual:threadB] && source.attentionCount == 0);
        [source cycleBy:1];
        assert([source.targetThread isEqual:threadA] && [state isEqual:@"ready"]); // A finished turn's permission marker stays ignored.
        apply(@[busy, recent], @"ready");
        assert([source.targetThread isEqual:threadA]);
        apply(@[recent], @"ready");
        assert(source.sessionCount == 1 && [state isEqual:@"ready"]);
        assert([NSFileManager.defaultManager removeItemAtURL:requests error:NULL]);
        puts("OK: status, old markers, priority, session count, selection, navigation and attention");

        NSURL *codexHome = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        NSURL *sqliteDirectory = [codexHome URLByAppendingPathComponent:@"sqlite" isDirectory:YES];
        assert([NSFileManager.defaultManager createDirectoryAtURL:sqliteDirectory withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSURL *activeURL = [sqliteDirectory URLByAppendingPathComponent:@"codex.db"];
        NSURL *historyURL = [codexHome URLByAppendingPathComponent:@"thread_history_1.sqlite"];
        sqlite3 *database = NULL;
        assert(sqlite3_open(activeURL.fileSystemRepresentation, &database) == SQLITE_OK);
        ExecuteSQL(database, @"CREATE TABLE active_chat_turns(thread_id TEXT, observed_at_ms INTEGER)");
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO active_chat_turns VALUES('%@', %lld)", threadA, (long long)(NSDate.date.timeIntervalSince1970 * 1000.0)]);
        ExecuteSQL(database, @"CREATE TABLE local_thread_catalog(host_id TEXT, thread_id TEXT, display_title TEXT)");
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO local_thread_catalog VALUES('local','%@','  Release   notes  ')", threadA]);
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
        assert([readActivities().firstObject[@"label"] isEqual:@"Release notes"]);
        assert([readActivities().firstObject[@"state"] isEqual:@"working"]);
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO thread_items VALUES('%@', '%@', 1, 'call-1', 'agentMessage', '{\"delivery\":\"async\",\"questions\":[{\"title\":\"Continue?\"}]}')", threadA, activeTurn]);
        assert([readActivities().firstObject[@"state"] isEqual:@"question"]);
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO thread_items VALUES('%@', '%@', 2, 'reply-1', 'userMessage', '{\"content\":[{\"type\":\"text\",\"text\":\"<send_user_message_question_reply>{\\\"questionItemId\\\":[\\\"request_user_input_async\\\",\\\"call-1\\\",0]}</send_user_message_question_reply>\"}]}')", threadA, activeTurn]);
        assert([readActivities().firstObject[@"state"] isEqual:@"working"]);
        sqlite3_close(database);
        assert(sqlite3_open(activeURL.fileSystemRepresentation, &database) == SQLITE_OK);
        ExecuteSQL(database, @"ALTER TABLE local_thread_catalog ADD COLUMN missing_candidate INTEGER DEFAULT 0");
        ExecuteSQL(database, @"ALTER TABLE local_thread_catalog ADD COLUMN source_kind TEXT DEFAULT 'vscode'");
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO local_thread_catalog(host_id,thread_id,display_title) VALUES('local','%@','Second chat')", threadB]);
        sqlite3_close(database);
        NSURL *stateURL = [codexHome URLByAppendingPathComponent:@"state_5.sqlite"];
        assert(sqlite3_open(stateURL.fileSystemRepresentation, &database) == SQLITE_OK);
        ExecuteSQL(database, @"CREATE TABLE threads(id TEXT, originator TEXT, archived INTEGER, attached_thread_parent_id TEXT, recency_at INTEGER)");
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO threads VALUES('%@','Codex Desktop',0,NULL,strftime('%%s','now')), ('%@','Codex Desktop',0,NULL,strftime('%%s','now'))", threadA, threadB]);
        sqlite3_close(database);
        assert(sqlite3_open(historyURL.fileSystemRepresentation, &database) == SQLITE_OK);
        ExecuteSQL(database, @"ALTER TABLE thread_turns ADD COLUMN rollout_ordinal INTEGER DEFAULT 1");
        ExecuteSQL(database, @"ALTER TABLE thread_turns ADD COLUMN completed_at INTEGER");
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO thread_turns VALUES('%@','%@','completed',1,2,strftime('%%s','now')-1800)", threadB, NSUUID.UUID.UUIDString.lowercaseString]);
        apply(readActivities(), @"ready");
        assert(source.sessionCount == 2 && [source.targetThread isEqual:threadA] && [state isEqual:@"working"]);
        [source cycleBy:1];
        assert([source.targetThread isEqual:threadB] && [state isEqual:@"ready"] && [source.sessionLabel isEqual:@"Second chat"]);
        ExecuteSQL(database, [NSString stringWithFormat:@"UPDATE thread_turns SET completed_at=strftime('%%s','now')-86401 WHERE thread_id='%@'", threadB]);
        assert(readActivities().count == 1);
        ExecuteSQL(database, @"UPDATE thread_turns SET status='completed', completed_at=strftime('%s','now')");
        assert(readActivities().count == 2); // Both chats remain browsable after the last active turn ends.
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO thread_turns VALUES('%@','%@','inProgress',0,0,NULL)", threadA, NSUUID.UUID.UUIDString.lowercaseString]);
        for (NSDictionary *row in readActivities()) assert([row[@"state"] isEqual:@"ready"]); // An orphaned older turn cannot reactivate the chat.
        sqlite3_close(database);
        assert(sqlite3_open(stateURL.fileSystemRepresentation, &database) == SQLITE_OK);
        ExecuteSQL(database, [NSString stringWithFormat:@"UPDATE threads SET archived=1 WHERE id='%@'", threadB]);
        assert(readActivities().count == 1);
        ExecuteSQL(database, [NSString stringWithFormat:@"UPDATE threads SET attached_thread_parent_id='%@' WHERE id='%@'", threadB, threadA]);
        assert(readActivities().count == 0);
        sqlite3_close(database);
        assert([NSFileManager.defaultManager removeItemAtURL:codexHome error:NULL]);
        puts("OK: active turn and forms, recent chat navigation, expiry, archived and child chat exclusion");
    }
}
