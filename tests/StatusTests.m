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
            [source acceptRows:sessionRows(activities, requests, nil) fallback:fallback];
        };
        apply(nil, @"unknown");
        assert([state isEqual:@"unknown"]);
        apply(@[], @"idle");
        assert([state isEqual:@"idle"] && source.sessionCount == 0);
        apply(@[a], @"ready");
        assert([state isEqual:@"working"] && [source.targetThread isEqual:threadA]);
        apply(@[b, a], @"ready");
        assert([source.targetThread isEqual:threadB] && source.sessionCount == 2 && source.selectedIndex == 1);
        a[@"autoReview"] = @YES;
        apply(@[a], @"idle");
        assert([state isEqual:@"reviewing"]);
        apply(@[a,b], @"idle");
        assert([state isEqual:@"question"] && source.attentionCount == 0);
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
        assert([state isEqual:@"question"]); // A request without reviewer evidence cannot label another chat.
        permission[@"schemaVersion"] = @2;
        permission[@"permissions"] = @[@"manual:id:call-a"];
        writeMarker();
        apply(@[a, b], @"ready");
        assert([state isEqual:@"permission"] && [source.targetThread isEqual:threadA] && source.attentionCount == 1);
        [a removeObjectForKey:@"autoReview"];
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
        NSDictionary *unread = @{@"thread":threadA, @"turn":turnA, @"state":@"ready", @"observed":@100};
        NSDictionary *busy = @{@"thread":threadB, @"state":@"working", @"observed":@12};
        apply(@[busy, unread], @"ready");
        assert(source.sessionCount == 2 && [source.targetThread isEqual:threadB] && source.attentionCount == 0);
        [source cycleBy:1];
        assert([source.targetThread isEqual:threadA] && [state isEqual:@"ready"]); // A finished turn's permission marker stays ignored.
        apply(@[busy, unread], @"ready");
        assert([source.targetThread isEqual:threadA]);
        apply(@[unread], @"ready");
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
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO thread_items VALUES('%@','%@',3,'update','agentMessage','{\"delivery\":\"async\",\"questions\":null}')", threadA, activeTurn]);
        assert([readActivities().firstObject[@"state"] isEqual:@"working"]); // An asynchronous status update is not a question.
        sqlite3_close(database);
        assert(sqlite3_open(activeURL.fileSystemRepresentation, &database) == SQLITE_OK);
        ExecuteSQL(database, @"ALTER TABLE active_chat_turns ADD COLUMN account_id TEXT DEFAULT 'test-account'");
        ExecuteSQL(database, @"ALTER TABLE active_chat_turns ADD COLUMN user_id TEXT DEFAULT 'test-user'");
        ExecuteSQL(database, @"ALTER TABLE local_thread_catalog ADD COLUMN missing_candidate INTEGER DEFAULT 0");
        ExecuteSQL(database, @"ALTER TABLE local_thread_catalog ADD COLUMN source_kind TEXT DEFAULT 'vscode'");
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO local_thread_catalog(host_id,thread_id,display_title) VALUES('local','%@','Second chat')", threadB]);
        sqlite3_close(database);
        NSURL *stateURL = [codexHome URLByAppendingPathComponent:@"state_5.sqlite"];
        assert(sqlite3_open(stateURL.fileSystemRepresentation, &database) == SQLITE_OK);
        ExecuteSQL(database, @"CREATE TABLE threads(id TEXT, archived INTEGER, attached_thread_parent_id TEXT, recency_at INTEGER, rollout_path TEXT)");
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO threads VALUES('%@',0,NULL,1,NULL), ('%@',0,NULL,2,NULL)", threadA, threadB]);
        ExecuteSQL(database, @"CREATE TABLE thread_read_receipts(thread_id TEXT PRIMARY KEY, first_unread_turn TEXT)");
        NSURL *sidebar = [codexHome URLByAppendingPathComponent:@".codex-global-state.json"];
        NSString *hostKey = @"local:092af2cb59bdd804c6f7f1cd1d85464b682974e43cd517397d25510024034d1c";
        NSString *identity = @"c6ddc4c838afd3f4fa059d281b5272df479af2981e76d0c6d116e7ea1eaa1725";
        void (^writeSidebar)(NSArray *, BOOL) = ^(NSArray *ids, BOOL multiple) {
            NSMutableDictionary *scopes = [@{identity:@{hostKey:ids, @"remote:other":@[threadB]}} mutableCopy];
            if (multiple) scopes[@"other-identity"] = @{hostKey:@[threadB]};
            NSDictionary *snapshot = @{@"electron-thread-read-state-v1":@{@"version":@1, @"unreadByIdentity":scopes}};
            assert([[NSJSONSerialization dataWithJSONObject:snapshot options:0 error:NULL] writeToURL:sidebar atomically:YES]);
        };
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO thread_read_receipts VALUES('%@','old-turn')", threadB]);
        writeSidebar(@[], YES);
        assert(readActivities().count == 1); // Old durable receipts and other accounts do not populate this sidebar.
        writeSidebar(@[threadA,threadB], YES);
        apply(readActivities(), @"idle");
        assert(source.sessionCount == 2 && [source.targetThread isEqual:threadA] && [state isEqual:@"working"]);
        [source cycleBy:1];
        assert([source.targetThread isEqual:threadB] && [state isEqual:@"ready"] && [source.sessionLabel isEqual:@"Second chat"]);
        writeSidebar(@[threadA], YES);
        apply(readActivities(), @"idle");
        assert(source.sessionCount == 1 && [source.targetThread isEqual:threadA]); // Read anywhere, including in another client.
        writeSidebar(@[threadA,threadB], YES);
        assert(readActivities().count == 2); // Explicit mark unread re-adds even a chat without turns.
        ExecuteSQL(database, [NSString stringWithFormat:@"UPDATE threads SET archived=1 WHERE id='%@'", threadB]);
        assert(readActivities().count == 1);

        NSURL *transcript = [codexHome URLByAppendingPathComponent:@"reviewer.jsonl"];
        NSData *context = [NSJSONSerialization dataWithJSONObject:@{@"type":@"turn_context", @"payload":@{@"turn_id":activeTurn, @"approvals_reviewer":@"auto_review"}} options:0 error:NULL];
        NSMutableData *line = [context mutableCopy];
        [line appendBytes:"\n" length:1];
        assert([line writeToURL:transcript atomically:YES]);
        ExecuteSQL(database, [NSString stringWithFormat:@"UPDATE threads SET rollout_path='%@' WHERE id='%@'", transcript.path, threadA]);
        sqlite3_close(database);
        assert(sqlite3_open(historyURL.fileSystemRepresentation, &database) == SQLITE_OK);
        ExecuteSQL(database, @"ALTER TABLE thread_turns ADD COLUMN rollout_ordinal INTEGER DEFAULT 1");
        ExecuteSQL(database, @"ALTER TABLE thread_turns ADD COLUMN rollout_byte_offset INTEGER DEFAULT 0");
        NSURL *pending = [codexHome URLByAppendingPathComponent:[threadA stringByAppendingPathExtension:@"json"]];
        NSMutableDictionary *legacy = [@{@"schemaVersion":@2, @"turn":activeTurn, @"permissions":@[@"id:legacy"]} mutableCopy];
        assert([[NSJSONSerialization dataWithJSONObject:legacy options:0 error:NULL] writeToURL:pending atomically:YES]);
        assert([sessionRows(readActivities(), codexHome, codexHome).firstObject[@"state"] isEqual:@"working"]);
        legacy[@"permissions"] = @[@"manual:id:manual"];
        assert([[NSJSONSerialization dataWithJSONObject:legacy options:0 error:NULL] writeToURL:pending atomically:YES]);
        assert([sessionRows(readActivities(), codexHome, codexHome).firstObject[@"state"] isEqual:@"permission"]);
        ExecuteSQL(database, @"UPDATE thread_turns SET status='completed'");
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO thread_turns VALUES('%@','%@','inProgress',0,0,0)", threadA, NSUUID.UUID.UUIDString.lowercaseString]);
        apply(readActivities(), @"idle");
        assert(source.sessionCount == 1 && [state isEqual:@"working"]); // Live sidebar presence wins when turn history lags.
        sqlite3_close(database);
        assert(sqlite3_open(activeURL.fileSystemRepresentation, &database) == SQLITE_OK);
        ExecuteSQL(database, @"DELETE FROM active_chat_turns");
        writeSidebar(@[threadA], NO);
        apply(readActivities(), @"idle");
        assert(source.sessionCount == 1 && [state isEqual:@"ready"]);
        writeSidebar(@[], NO);
        apply(readActivities(), @"idle");
        assert(source.sessionCount == 0 && [state isEqual:@"idle"]);
        sqlite3_close(database);
        // A migrated installation keeps its old JSON snapshot, even as new reads commit to SQLite's WAL.
        writeSidebar(@[threadA], NO);
        sqlite3 *settings = NULL;
        NSURL *settingsURL = [codexHome URLByAppendingPathComponent:@".codex-global-state.sqlite"];
        assert(sqlite3_open(settingsURL.fileSystemRepresentation, &settings) == SQLITE_OK);
        ExecuteSQL(settings, @"PRAGMA journal_mode=WAL");
        ExecuteSQL(settings, @"PRAGMA wal_autocheckpoint=0");
        ExecuteSQL(settings, @"CREATE TABLE settings(scope TEXT, key TEXT, value TEXT, PRIMARY KEY(scope,key))");
        NSArray *(^states)(void) = ^{ return [readActivities() valueForKey:@"state"]; };
        assert([states() isEqual:@[]]); // Missing setting in a new store beats a stale JSON file.
        void (^saveUnread)(NSArray *) = ^(NSArray *ids) {
            NSDictionary *setting = @{@"version":@1, @"unreadByIdentity":@{identity:@{hostKey:ids}}};
            NSData *json = [NSJSONSerialization dataWithJSONObject:setting options:0 error:NULL];
            sqlite3_stmt *statement = NULL;
            assert(sqlite3_prepare_v2(settings, "INSERT OR REPLACE INTO settings VALUES('global','electron-thread-read-state-v1',?1)", -1, &statement, NULL) == SQLITE_OK);
            sqlite3_bind_text(statement, 1, json.bytes, (int)json.length, SQLITE_TRANSIENT);
            assert(sqlite3_step(statement) == SQLITE_DONE);
            sqlite3_finalize(statement);
        };
        writeSidebar(@[], NO);
        assert(sqlite3_open(activeURL.fileSystemRepresentation, &database) == SQLITE_OK);
        ExecuteSQL(database, [NSString stringWithFormat:@"INSERT INTO active_chat_turns(thread_id,observed_at_ms) VALUES('%@',%lld)", threadA, (long long)(NSDate.date.timeIntervalSince1970 * 1000)]);
        assert(([states() isEqual:@[@"working"]]));
        saveUnread(@[threadA]);
        assert(([states() isEqual:@[@"working"]]));
        ExecuteSQL(database, @"DELETE FROM active_chat_turns");
        sqlite3_close(database);
        assert(([states() isEqual:@[@"ready"]]));
        assert([readActivities().firstObject[@"thread"] isEqual:threadA]);
        assert(([states() isEqual:@[@"ready"]])); // Keep the completed chat on subsequent polls until read.
        saveUnread(@[]);
        assert([states() isEqual:@[]]);
        saveUnread(@[threadA]);
        assert(([states() isEqual:@[@"ready"]])); // Mark as unread re-adds it.
        writeSidebar(@[threadA], NO);
        ExecuteSQL(settings, @"UPDATE settings SET value='invalid JSON'");
        assert(readActivities() == nil); // A failed read must never reintroduce stale JSON.
        sqlite3_close(settings);
        assert([NSFileManager.defaultManager removeItemAtURL:codexHome error:NULL]);
        puts("OK: active turn and forms, mark unread/read, archive exclusion, live precedence and stale approval reconciliation");
    }
}
