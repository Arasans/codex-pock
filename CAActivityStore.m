#import "CAActivityStore.h"
#import <sqlite3.h>
#import <CommonCrypto/CommonDigest.h>

static const NSTimeInterval CAActivityLaunchClockSkew = 5.0;
static const int CAActivityBusyTimeoutMilliseconds = 200;
static NSString * const CAQuestionReplyOpeningTag = @"<send_user_message_question_reply>";
static NSString * const CAQuestionReplyClosingTag = @"</send_user_message_question_reply>";

static sqlite3 *CAOpenReadOnlyDatabase(NSURL *url) {
    sqlite3 *database = NULL;
    if (!url.isFileURL || sqlite3_open_v2(url.fileSystemRepresentation, &database,
                                           SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI,
                                           NULL) != SQLITE_OK) {
        if (database) sqlite3_close(database);
        return NULL;
    }

    sqlite3_busy_timeout(database, CAActivityBusyTimeoutMilliseconds);
    if (sqlite3_exec(database, "PRAGMA query_only = ON", NULL, NULL, NULL) != SQLITE_OK) {
        sqlite3_close(database);
        return NULL;
    }
    return database;
}

static NSString *CAStringColumn(sqlite3_stmt *statement, int column) {
    const unsigned char *value = sqlite3_column_text(statement, column);
    return value ? [NSString stringWithUTF8String:(const char *)value] : nil;
}

static NSString *CAReadableLabel(NSString *raw) {
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (NSString *part in [raw componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) {
        if (part.length > 0) [words addObject:part];
    }
    NSString *cleaned = [words componentsJoinedByString:@" "];
    if (cleaned.length == 0) return nil;

    __block NSUInteger end = 0;
    __block NSUInteger count = 0;
    [cleaned enumerateSubstringsInRange:NSMakeRange(0, cleaned.length)
                                options:NSStringEnumerationByComposedCharacterSequences
                             usingBlock:^(NSString *substring, NSRange substringRange, NSRange enclosingRange, BOOL *stop) {
        if (count == 80) {
            *stop = YES;
            return;
        }
        end = NSMaxRange(substringRange);
        count++;
    }];
    return [cleaned substringToIndex:end];
}

static NSString *CANormalizedUUID(NSString *value) {
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:value];
    return uuid.UUIDString.lowercaseString;
}

static NSString *CAQuestionKey(NSString *callId, NSInteger index) {
    if (callId.length == 0 || index < 0) return nil;
    return [NSString stringWithFormat:@"%@\n%ld", callId, (long)index];
}

static NSString *CAScopeHash(NSArray *parts) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:parts options:NSJSONWritingWithoutEscapingSlashes error:NULL];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(json.bytes, (CC_LONG)json.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < sizeof(digest); i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static BOOL CAReadActiveThreads(sqlite3 *database,
                                sqlite3_int64 launchMilliseconds,
                                sqlite3_int64 nowMilliseconds,
                                NSMutableDictionary<NSString *, NSNumber *> *activeThreads,
                                NSMutableSet<NSString *> *identities) {
    const char *sql = "SELECT thread_id, observed_at_ms, account_id, user_id FROM active_chat_turns";
    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(database, sql, -1, &statement, NULL) != SQLITE_OK) {
        sql = "SELECT thread_id, observed_at_ms, NULL, NULL FROM active_chat_turns";
        if (sqlite3_prepare_v2(database, sql, -1, &statement, NULL) != SQLITE_OK) return NO;
    }

    sqlite3_int64 earliestCurrentObservation = launchMilliseconds -
        (sqlite3_int64)(CAActivityLaunchClockSkew * 1000.0);
    int result = SQLITE_OK;
    while ((result = sqlite3_step(statement)) == SQLITE_ROW) {
        NSString *thread = CAStringColumn(statement, 0);
        sqlite3_int64 observed = sqlite3_column_int64(statement, 1);
        if (thread.length == 0 || observed < earliestCurrentObservation || observed > nowMilliseconds + 5000) continue;

        NSString *normalizedThread = CANormalizedUUID(thread);
        if (!normalizedThread) continue;
        NSString *account = CAStringColumn(statement, 2), *user = CAStringColumn(statement, 3);
        if (account.length && user.length) [identities addObject:CAScopeHash(@[@"chatgpt", account, user])];
        NSNumber *previous = activeThreads[normalizedThread];
        if (!previous || observed > previous.longLongValue) activeThreads[normalizedThread] = @(observed);
    }
    sqlite3_finalize(statement);
    return result == SQLITE_DONE;
}

static BOOL CAReadCurrentTurn(sqlite3 *database, NSString *thread, NSString **turnId) {
    const char *sql = "SELECT turn_id, status FROM thread_turns WHERE thread_id = ?1 ORDER BY rollout_ordinal DESC LIMIT 1";
    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(database, sql, -1, &statement, NULL) != SQLITE_OK) {
        const char *legacySQL = "SELECT turn_id, status FROM thread_turns WHERE thread_id = ?1 ORDER BY started_at DESC LIMIT 1";
        if (sqlite3_prepare_v2(database, legacySQL, -1, &statement, NULL) != SQLITE_OK) return NO;
    }
    sqlite3_bind_text(statement, 1, thread.UTF8String, -1, SQLITE_TRANSIENT);

    int result = sqlite3_step(statement);
    if (result == SQLITE_ROW) {
        NSString *rawTurn = CAStringColumn(statement, 0);
        NSString *normalizedTurn = rawTurn.length > 0 ? CANormalizedUUID(rawTurn) : nil;
        if (normalizedTurn && [CAStringColumn(statement, 1) isEqual:@"inProgress"]) *turnId = normalizedTurn;
        result = SQLITE_DONE;
    }
    sqlite3_finalize(statement);
    return result == SQLITE_DONE;
}

static NSString *CAReadThreadLabel(sqlite3 *database, NSString *thread) {
    const char *sql = "SELECT display_title FROM local_thread_catalog WHERE host_id = 'local' AND thread_id = ?1 LIMIT 1";
    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(database, sql, -1, &statement, NULL) != SQLITE_OK) return nil;
    sqlite3_bind_text(statement, 1, thread.UTF8String, -1, SQLITE_TRANSIENT);

    NSString *label = sqlite3_step(statement) == SQLITE_ROW ? CAReadableLabel(CAStringColumn(statement, 0)) : nil;
    sqlite3_finalize(statement);
    return label;
}

static BOOL CAAttachReadOnlyDatabase(sqlite3 *database, NSURL *url, NSString *schema) {
    if (!url.isFileURL) return NO;
    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(database, "ATTACH DATABASE ?1 AS ?2", -1, &statement, NULL) != SQLITE_OK) return NO;
    NSString *uri = [url.absoluteString stringByAppendingString:@"?mode=ro"];
    sqlite3_bind_text(statement, 1, uri.UTF8String, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(statement, 2, schema.UTF8String, -1, SQLITE_TRANSIENT);
    int result = sqlite3_step(statement);
    sqlite3_finalize(statement);
    return result == SQLITE_DONE;
}

// A Guardian thread can serve more than one review. Match only its latest turn.
static BOOL CAHasActiveGuardianReview(sqlite3 *history, NSString *turn) {
    if (!history || turn.length == 0) return NO;
    static const char *sql =
        "SELECT EXISTS ("
        "  SELECT 1 FROM guardian_state.threads AS guardian"
        "  JOIN thread_turns AS child_turn ON child_turn.thread_id = guardian.id"
        "  WHERE CASE WHEN json_valid(guardian.source)"
        "             THEN json_extract(guardian.source, '$.subagent.other') END = 'guardian'"
        "    AND child_turn.root_turn_id = ?1 AND child_turn.status = 'inProgress'"
        "    AND NOT EXISTS ("
        "      SELECT 1 FROM thread_turns AS newer"
        "      WHERE newer.thread_id = child_turn.thread_id"
        "        AND newer.rollout_ordinal > child_turn.rollout_ordinal"
        "    )"
        ")";
    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(history, sql, -1, &statement, NULL) != SQLITE_OK) return NO;
    sqlite3_bind_text(statement, 1, turn.UTF8String, -1, SQLITE_TRANSIENT);
    BOOL active = sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_int(statement, 0) == 1;
    sqlite3_finalize(statement);
    return active;
}

static NSDictionary *CAUnreadScopes(id state) {
    if (![state isKindOfClass:NSDictionary.class] || ![state[@"version"] isEqual:@1] ||
        ![state[@"unreadByIdentity"] isKindOfClass:NSDictionary.class]) return nil;
    return state[@"unreadByIdentity"];
}

static NSDictionary *CASidebarUnreadScopes(NSURL *codexHome) {
    NSURL *store = [codexHome URLByAppendingPathComponent:@".codex-global-state.sqlite"];
    if ([NSFileManager.defaultManager fileExistsAtPath:store.path]) {
        sqlite3 *db = CAOpenReadOnlyDatabase(store);
        if (!db) return nil;
        sqlite3_stmt *statement = NULL;
        NSDictionary *scopes = nil;
        const char *sql = "SELECT value FROM settings WHERE scope='global' AND key='electron-thread-read-state-v1'";
        if (sqlite3_prepare_v2(db, sql, -1, &statement, NULL) == SQLITE_OK) {
            int result = sqlite3_step(statement);
            if (result == SQLITE_DONE) scopes = @{};
            if (result == SQLITE_ROW) {
                NSData *data = [CAStringColumn(statement, 0) dataUsingEncoding:NSUTF8StringEncoding];
                if (data) scopes = CAUnreadScopes([NSJSONSerialization JSONObjectWithData:data options:0 error:NULL]);
            }
        }
        sqlite3_finalize(statement);
        sqlite3_close(db);
        return scopes;
    }

    // Before the SQLite migration, Codex saved this setting in its global JSON file.
    NSURL *url = [codexHome URLByAppendingPathComponent:@".codex-global-state.json"];
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:url.path error:NULL];
    if (!attributes) return nil;
    NSArray *signature = @[url.path, attributes[NSFileModificationDate], attributes[NSFileSize], attributes[NSFileSystemFileNumber]];
    @synchronized (CAActivityStore.class) {
        static NSArray *previousSignature;
        static NSDictionary *scopes;
        if ([signature isEqual:previousSignature]) return scopes;
        NSData *data = [NSData dataWithContentsOfURL:url];
        id root = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if (![root isKindOfClass:NSDictionary.class]) return nil;
        scopes = CAUnreadScopes(root[@"electron-thread-read-state-v1"]);
        previousSignature = signature;
        return scopes;
    }
}

static BOOL CAReadUnreadChats(sqlite3 *catalog, NSURL *codexHome, NSSet *identities, NSMutableArray *activities) {
    NSDictionary *scopes = CASidebarUnreadScopes(codexHome);
    if (!scopes || identities.count > 1) return NO;
    if (!scopes.count) return YES;
    NSString *identity = identities.anyObject;
    if (!identity && scopes.count == 1) identity = scopes.allKeys.firstObject;
    if (!identity) return NO;
    id hosts = scopes[identity];
    if (!hosts) return YES;
    if (![hosts isKindOfClass:NSDictionary.class]) return NO;
    NSString *local = [@"local:" stringByAppendingString:CAScopeHash(@[@"local", @"local", NSNull.null])];
    NSArray *ids = hosts[local];
    if (!ids) {
        for (NSString *key in hosts) {
            if (![key hasPrefix:@"local:"]) continue;
            if (ids) return NO;
            ids = hosts[key];
        }
    }
    if (!ids) return YES;
    if (![ids isKindOfClass:NSArray.class]) return NO;
    if (!ids.count) return YES;

    NSURL *stateURL = [codexHome URLByAppendingPathComponent:@"state_5.sqlite"];
    if (!CAAttachReadOnlyDatabase(catalog, stateURL, @"app_state")) return NO;
    const char *sql =
        "SELECT DISTINCT s.id, c.display_title, s.recency_at FROM json_each(?1) u "
        "JOIN local_thread_catalog c ON c.thread_id = u.value AND c.host_id = 'local' "
        "JOIN app_state.threads s ON s.id = c.thread_id "
        "WHERE u.type = 'text' AND s.archived = 0 AND c.missing_candidate = 0 "
        "AND s.attached_thread_parent_id IS NULL AND lower(c.source_kind) NOT IN ('subagent', 'sub_agent')";
    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(catalog, sql, -1, &statement, NULL) != SQLITE_OK) return NO;
    NSData *json = [NSJSONSerialization dataWithJSONObject:ids options:0 error:NULL];
    sqlite3_bind_text(statement, 1, json.bytes, (int)json.length, SQLITE_TRANSIENT);
    NSSet *live = [NSSet setWithArray:[activities valueForKey:@"thread"]];
    NSMutableArray *unread = [NSMutableArray array];
    int result;
    while ((result = sqlite3_step(statement)) == SQLITE_ROW) {
        NSString *thread = CANormalizedUUID(CAStringColumn(statement, 0));
        if (!thread || [live containsObject:thread]) continue;
        [unread addObject:@{@"thread": thread, @"label": CAReadableLabel(CAStringColumn(statement, 1)) ?: @"",
                            @"state": @"ready", @"observed": @(sqlite3_column_double(statement, 2))}];
    }
    sqlite3_finalize(statement);
    if (result != SQLITE_DONE) return NO;
    [activities addObjectsFromArray:unread];
    return YES;
}

static BOOL CAReadOutstandingQuestion(sqlite3 *database, NSString *thread, NSString *turn, BOOL *outstanding) {
    // The two branches emit only structured question IDs. The reply branch parses
    // only questionItemId values from the tagged JSON; reply text never leaves SQLite.
    const char *sql =
        "WITH question_events AS ("
        "  SELECT ti.rollout_ordinal, 0 AS event_order, ti.item_id AS call_id, CAST(q.key AS INTEGER) AS question_index "
        "  FROM thread_items AS ti, json_each(ti.item_json, '$.questions') AS q "
        "  WHERE ti.thread_id = ?1 AND ti.turn_id = ?2 AND ti.item_type = 'agentMessage' "
        "    AND json_extract(ti.item_json, '$.delivery') = 'async' "
        "    AND json_type(ti.item_json, '$.questions') = 'array' AND q.type = 'object' "
        "), reply_texts AS ("
        "  SELECT ti.rollout_ordinal, jt.value AS text "
        "  FROM thread_items AS ti, json_tree(ti.item_json) AS jt "
        "  WHERE ti.thread_id = ?1 AND ti.turn_id = ?2 AND ti.item_type = 'userMessage' "
        "    AND jt.type = 'text' AND substr(jt.value, 1, length(?3)) = ?3 "
        "), reply_bodies AS ("
        "  SELECT rollout_ordinal, trim(substr(text, length(?3) + 1, instr(text, ?4) - length(?3) - 1)) AS body "
        "  FROM reply_texts WHERE instr(text, ?4) > 0 "
        "), safe_bodies AS ("
        "  SELECT rollout_ordinal, CASE WHEN json_valid(body) THEN body ELSE 'null' END AS body FROM reply_bodies "
        "), reply_events AS ("
        "  SELECT b.rollout_ordinal, 1 AS event_order, "
        "         json_extract(jt.value, '$[1]') AS call_id, "
        "         CAST(json_extract(jt.value, '$[2]') AS INTEGER) AS question_index "
        "  FROM safe_bodies AS b, json_tree(b.body) AS jt "
        "  WHERE jt.key = 'questionItemId' AND jt.type IN ('array', 'text') "
        "    AND json_valid(jt.value) "
        "    AND json_extract(jt.value, '$[0]') = 'request_user_input_async' "
        "), events AS ("
        "  SELECT * FROM question_events UNION ALL SELECT * FROM reply_events "
        ") "
        "SELECT event_order, call_id, question_index FROM events "
        "ORDER BY rollout_ordinal ASC, event_order ASC";

    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(database, sql, -1, &statement, NULL) != SQLITE_OK) return NO;
    sqlite3_bind_text(statement, 1, thread.UTF8String, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(statement, 2, turn.UTF8String, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(statement, 3, CAQuestionReplyOpeningTag.UTF8String, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(statement, 4, CAQuestionReplyClosingTag.UTF8String, -1, SQLITE_TRANSIENT);

    NSMutableSet<NSString *> *pendingIds = [NSMutableSet set];
    int result = SQLITE_OK;
    while ((result = sqlite3_step(statement)) == SQLITE_ROW) {
        int eventOrder = sqlite3_column_int(statement, 0);
        NSString *callId = CAStringColumn(statement, 1);
        NSInteger questionIndex = (NSInteger)sqlite3_column_int64(statement, 2);
        NSString *key = CAQuestionKey(callId, questionIndex);
        if (!key) continue;
        if (eventOrder == 0) [pendingIds addObject:key];
        else [pendingIds removeObject:key];
    }
    sqlite3_finalize(statement);
    if (result != SQLITE_DONE) return NO;

    *outstanding = pendingIds.count > 0;
    return YES;
}

@implementation CAActivityStore

+ (NSArray<NSDictionary<NSString *, id> *> *)activitiesAtHome:(NSURL *)codexHome
                                                   launchDate:(NSDate *)launchDate {
    if (!codexHome.isFileURL || !launchDate) return nil;

    sqlite3_int64 nowMilliseconds = (sqlite3_int64)(NSDate.date.timeIntervalSince1970 * 1000.0);
    sqlite3_int64 launchMilliseconds = (sqlite3_int64)(launchDate.timeIntervalSince1970 * 1000.0);
    if (launchMilliseconds > nowMilliseconds + 30000) return nil;

    NSURL *activeURL = [codexHome URLByAppendingPathComponent:@"sqlite/codex.db" isDirectory:NO];
    NSURL *historyURL = [codexHome URLByAppendingPathComponent:@"thread_history_1.sqlite" isDirectory:NO];
    sqlite3 *activeDatabase = CAOpenReadOnlyDatabase(activeURL);
    sqlite3 *historyDatabase = CAOpenReadOnlyDatabase(historyURL);
    NSURL *stateURL = [codexHome URLByAppendingPathComponent:@"state_5.sqlite" isDirectory:NO];
    BOOL hasGuardianState = historyDatabase && CAAttachReadOnlyDatabase(historyDatabase, stateURL, @"guardian_state");
    if (!activeDatabase) {
        if (historyDatabase) sqlite3_close(historyDatabase);
        return nil;
    }

    NSMutableDictionary<NSString *, NSNumber *> *activeThreads = [NSMutableDictionary dictionary];
    NSMutableSet *identities = [NSMutableSet set];
    BOOL succeeded = CAReadActiveThreads(activeDatabase, launchMilliseconds, nowMilliseconds, activeThreads, identities);
    NSMutableArray<NSDictionary<NSString *, id> *> *activities = [NSMutableArray array];

    if (succeeded) {
        for (NSString *thread in activeThreads) {
            NSString *turn = nil;
            BOOL hasQuestion = NO;
            BOOL hasCurrentTurn = historyDatabase && CAReadCurrentTurn(historyDatabase, thread, &turn) && turn.length > 0;
            if (hasCurrentTurn)
                CAReadOutstandingQuestion(historyDatabase, thread, turn, &hasQuestion);

            sqlite3_int64 observedMilliseconds = [activeThreads[thread] longLongValue];
            NSMutableDictionary<NSString *, id> *activity = [@{
                @"thread": thread,
                @"turn": hasCurrentTurn ? turn : @"",
                @"state": hasCurrentTurn && hasQuestion ? @"question" : @"working",
                @"autoReview": @(hasCurrentTurn && hasGuardianState && CAHasActiveGuardianReview(historyDatabase, turn)),
                @"observed": @((double)observedMilliseconds / 1000.0)
            } mutableCopy];
            NSString *label = CAReadThreadLabel(activeDatabase, thread);
            if (label.length > 0) activity[@"label"] = label;
            [activities addObject:activity];
        }
    }

    if (succeeded && !CAReadUnreadChats(activeDatabase, codexHome, identities, activities) && !activities.count) succeeded = NO;

    sqlite3_close(activeDatabase);
    sqlite3_close(historyDatabase);
    if (!succeeded) return nil;

    [activities sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
        BOOL leftQuestion = [left[@"state"] isEqualToString:@"question"];
        BOOL rightQuestion = [right[@"state"] isEqualToString:@"question"];
        if (leftQuestion != rightQuestion) return leftQuestion ? NSOrderedAscending : NSOrderedDescending;
        return [right[@"observed"] compare:left[@"observed"]];
    }];
    return activities;
}

@end
