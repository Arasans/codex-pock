#import "CAActivityStore.h"
#import <sqlite3.h>

static const NSTimeInterval CAActivityLaunchClockSkew = 5.0;
static const int CAActivityBusyTimeoutMilliseconds = 200;
static NSString * const CAQuestionReplyOpeningTag = @"<send_user_message_question_reply>";
static NSString * const CAQuestionReplyClosingTag = @"</send_user_message_question_reply>";

static sqlite3 *CAOpenReadOnlyDatabase(NSURL *url) {
    sqlite3 *database = NULL;
    if (!url.isFileURL || sqlite3_open_v2(url.fileSystemRepresentation, &database,
                                           SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX,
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

static NSString *CANormalizedUUID(NSString *value) {
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:value];
    return uuid.UUIDString.lowercaseString;
}

static NSString *CAQuestionKey(NSString *callId, NSInteger index) {
    if (callId.length == 0 || index < 0) return nil;
    return [NSString stringWithFormat:@"%@\n%ld", callId, (long)index];
}

static BOOL CAReadActiveThreads(sqlite3 *database,
                                sqlite3_int64 launchMilliseconds,
                                sqlite3_int64 nowMilliseconds,
                                NSMutableDictionary<NSString *, NSNumber *> *activeThreads) {
    const char *sql = "SELECT thread_id, observed_at_ms FROM active_chat_turns";
    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(database, sql, -1, &statement, NULL) != SQLITE_OK) return NO;

    sqlite3_int64 earliestCurrentObservation = launchMilliseconds -
        (sqlite3_int64)(CAActivityLaunchClockSkew * 1000.0);
    int result = SQLITE_OK;
    while ((result = sqlite3_step(statement)) == SQLITE_ROW) {
        NSString *thread = CAStringColumn(statement, 0);
        sqlite3_int64 observed = sqlite3_column_int64(statement, 1);
        if (thread.length == 0 || observed < earliestCurrentObservation || observed > nowMilliseconds + 5000) continue;

        NSString *normalizedThread = CANormalizedUUID(thread);
        if (!normalizedThread) continue;
        NSNumber *previous = activeThreads[normalizedThread];
        if (!previous || observed > previous.longLongValue) activeThreads[normalizedThread] = @(observed);
    }
    sqlite3_finalize(statement);
    return result == SQLITE_DONE;
}

static BOOL CAReadCurrentTurn(sqlite3 *database, NSString *thread, NSString **turnId) {
    const char *sql = "SELECT turn_id FROM thread_turns WHERE thread_id = ?1 AND status = 'inProgress' ORDER BY started_at DESC LIMIT 1";
    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(database, sql, -1, &statement, NULL) != SQLITE_OK) return NO;
    sqlite3_bind_text(statement, 1, thread.UTF8String, -1, SQLITE_TRANSIENT);

    int result = sqlite3_step(statement);
    if (result == SQLITE_ROW) {
        NSString *rawTurn = CAStringColumn(statement, 0);
        NSString *normalizedTurn = rawTurn.length > 0 ? CANormalizedUUID(rawTurn) : nil;
        if (normalizedTurn) *turnId = normalizedTurn;
        result = SQLITE_DONE;
    }
    sqlite3_finalize(statement);
    return result == SQLITE_DONE;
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
    if (!activeDatabase || !historyDatabase) {
        if (activeDatabase) sqlite3_close(activeDatabase);
        if (historyDatabase) sqlite3_close(historyDatabase);
        return nil;
    }

    NSMutableDictionary<NSString *, NSNumber *> *activeThreads = [NSMutableDictionary dictionary];
    BOOL succeeded = CAReadActiveThreads(activeDatabase, launchMilliseconds, nowMilliseconds, activeThreads);
    NSMutableArray<NSDictionary<NSString *, id> *> *activities = [NSMutableArray array];

    if (succeeded) {
        for (NSString *thread in activeThreads) {
            NSString *turn = nil;
            if (!CAReadCurrentTurn(historyDatabase, thread, &turn)) {
                succeeded = NO;
                break;
            }
            // A fresh-looking presence row without a live turn is stale metadata.
            if (turn.length == 0) continue;

            BOOL hasQuestion = NO;
            if (!CAReadOutstandingQuestion(historyDatabase, thread, turn, &hasQuestion)) {
                succeeded = NO;
                break;
            }

            sqlite3_int64 observedMilliseconds = [activeThreads[thread] longLongValue];
            [activities addObject:@{
                @"thread": thread,
                @"turn": turn,
                @"state": hasQuestion ? @"question" : @"working",
                @"observed": @((double)observedMilliseconds / 1000.0)
            }];
        }
    }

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
