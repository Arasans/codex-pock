#import "../CAStatusSource.m"
#import <assert.h>
#import <sqlite3.h>

static void RunSQL(sqlite3 *database, NSString *sql) {
    char *error = NULL;
    int result = sqlite3_exec(database, sql.UTF8String, NULL, NULL, &error);
    if (result != SQLITE_OK) fprintf(stderr, "SQLite fixture error: %s\n", error ?: "unknown");
    sqlite3_free(error);
    assert(result == SQLITE_OK);
}

int main(void) {
    @autoreleasepool {
        NSString *human = @"a0000000-0000-4000-8000-000000000001", *automatic = @"b0000000-0000-4000-8000-000000000002";
        NSString *humanTurn = NSUUID.UUID.UUIDString, *autoTurn = NSUUID.UUID.UUIDString;
        NSURL *home = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        assert([NSFileManager.defaultManager createDirectoryAtURL:home withIntermediateDirectories:YES attributes:nil error:NULL]);
        sqlite3 *history = NULL, *catalog = NULL;
        assert(sqlite3_open([home URLByAppendingPathComponent:@"thread_history_1.sqlite"].fileSystemRepresentation, &history) == SQLITE_OK);
        assert(sqlite3_open([home URLByAppendingPathComponent:@"state_5.sqlite"].fileSystemRepresentation, &catalog) == SQLITE_OK);
        RunSQL(history, @"CREATE TABLE thread_items(thread_id TEXT, turn_id TEXT, item_id TEXT, item_type TEXT, item_json TEXT)");
        RunSQL(history, @"CREATE TABLE thread_turns(thread_id TEXT, turn_id TEXT, rollout_byte_offset INTEGER)");
        RunSQL(catalog, @"CREATE TABLE threads(id TEXT, rollout_path TEXT)");

        NSString *digest = @"sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
        NSArray *chats = @[@{@"thread":human, @"turn":humanTurn, @"state":@"working"},
                           @{@"thread":automatic, @"turn":autoTurn, @"state":@"working"}];
        void (^saveMarker)(NSDictionary *, NSArray *) = ^(NSDictionary *chat, NSArray *keys) {
            NSURL *marker = [home URLByAppendingPathComponent:[chat[@"thread"] stringByAppendingPathExtension:@"json"]];
            NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"schemaVersion":@2, @"turn":chat[@"turn"], @"permissions":keys} options:0 error:NULL];
            assert([data writeToURL:marker atomically:YES]);
        };
        void (^saveContext)(NSDictionary *, NSString *) = ^(NSDictionary *chat, NSString *reviewer) {
            NSURL *path = [home URLByAppendingPathComponent:[chat[@"thread"] stringByAppendingPathExtension:@"jsonl"]];
            // Exercise a context near the 256 KiB boundary with the preceding record spanning chunks.
            NSString *padding = [@" " stringByPaddingToLength:262120 withString:@"x" startingAtIndex:0];
            NSString *prefix = [NSString stringWithFormat:@"{\"type\":\"response_item\",\"padding\":\"%@\"}\n", padding];
            NSDictionary *context = @{@"type":@"turn_context", @"payload":@{@"turn_id":chat[@"turn"], @"approvals_reviewer":reviewer}};
            NSMutableData *data = [[prefix dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
            [data appendData:[NSJSONSerialization dataWithJSONObject:context options:0 error:NULL]];
            [data appendBytes:"\n" length:1];
            assert([data writeToURL:path atomically:YES]);
        };
        for (NSDictionary *chat in chats) {
            NSURL *path = [home URLByAppendingPathComponent:[chat[@"thread"] stringByAppendingPathExtension:@"jsonl"]];
            RunSQL(catalog, [NSString stringWithFormat:@"INSERT INTO threads VALUES('%@','%@')", chat[@"thread"], path.path]);
            RunSQL(history, [NSString stringWithFormat:@"INSERT INTO thread_turns VALUES('%@','%@',0)", chat[@"thread"], chat[@"turn"]]);
            saveMarker(chat, @[digest]);
        }
        NSArray *(^states)(void) = ^{ return [sessionRows(chats, home, home) valueForKey:@"state"]; };
        saveContext(chats[0], @"user");
        assert(([states() isEqual:@[@"permission", @"working"]])); // No routing evidence yet for the second chat.
        saveContext(chats[1], @"auto_review");
        assert(([states() isEqual:@[@"permission", @"working"]]));
        assert([CAApprovalTurnReviewer(home.path, automatic, autoTurn, nil) isEqual:@"auto_review"]);
        assert(CAApprovalTurnReviewer(home.path, automatic, humanTurn, nil) == nil);
        saveMarker(chats[0], @[]);
        assert(([states() isEqual:@[@"working", @"working"]]));

        saveMarker(chats[0], @[@"id:run", @"manual:id:edit"]);
        RunSQL(history, [NSString stringWithFormat:@"INSERT INTO thread_items VALUES('%@','%@','run','commandExecution','{\"status\":\"inProgress\"}')", human,humanTurn]);
        RunSQL(history, [NSString stringWithFormat:@"INSERT INTO thread_items VALUES('%@','%@','edit','fileChange','{\"status\":\"completed\"}')", automatic,autoTurn]);
        RunSQL(history, [NSString stringWithFormat:@"INSERT INTO thread_items VALUES('%@','old','edit','fileChange','{\"status\":\"completed\"}')", human]);
        assert(([states() isEqual:@[@"permission", @"working"]]));
        RunSQL(history, @"UPDATE thread_items SET item_json='{\"status\":\"inProgress\",\"processId\":\"123\"}' WHERE item_id='run'");
        assert(([states() isEqual:@[@"permission", @"working"]])); // Still waiting for edit.
        RunSQL(history, [NSString stringWithFormat:@"INSERT INTO thread_items VALUES('%@','%@','edit','fileChange','{\"status\":\"declined\"}')", human,humanTurn]);
        assert(([states() isEqual:@[@"working", @"working"]]));
        // The sidebar may see a live chat before thread_history has indexed its new turn.
        NSDictionary *unindexed = @{@"thread":human, @"turn":@"", @"state":@"working"};
        saveMarker(chats[0], @[@"manual:id:new-prompt"]);
        NSURL *rollout = [home URLByAppendingPathComponent:[human stringByAppendingPathExtension:@"jsonl"]];
        NSString *start = [NSString stringWithFormat:@"{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"%@\"}}\n", humanTurn];
        assert([start writeToURL:rollout atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        NSArray *(^laggedStates)(void) = ^{ return [sessionRows(@[unindexed, chats[1]], home, home) valueForKey:@"state"]; };
        assert(([laggedStates() isEqual:@[@"permission", @"working"]]));
        NSString *end = [start stringByReplacingOccurrencesOfString:@"task_started" withString:@"turn_aborted"];
        assert([[start stringByAppendingString:end] writeToURL:rollout atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        assert(([laggedStates() isEqual:@[@"working", @"working"]]));
        NSString *next = [start stringByReplacingOccurrencesOfString:humanTurn withString:NSUUID.UUID.UUIDString];
        assert([[start stringByAppendingString:next] writeToURL:rollout atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        assert(([laggedStates() isEqual:@[@"working", @"working"]]));
        sqlite3_close(history);
        sqlite3_close(catalog);
        assert([NSFileManager.defaultManager removeItemAtURL:home error:NULL]);
        puts("OK: human vs automatic review, large turn preambles and exact-session approval resolution");
    }
}
