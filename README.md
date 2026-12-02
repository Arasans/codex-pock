# Codex Pock

See what Codex is doing on your MacBook Pro’s Touch Bar. Swipe between active and unread local chats. Tap to open the selected chat.

**[Download the macOS installer](https://github.com/Arasans/codex-pock/releases/latest/download/CodexPock.zip)** · [Release notes](https://github.com/Arasans/codex-pock/releases/latest)

![Examples of Codex Pock status labels.](docs/status-preview.png)

## Install

You’ll need a **MacBook Pro with a Touch Bar**, [Pock](https://pock.app/), and the [ChatGPT desktop app with Codex](https://chatgpt.com/download/). The installer uses Apple’s `/usr/bin/python3`. If macOS prompts you to install Command Line Tools, finish that installation before continuing. You can also install the tools with `xcode-select --install`.

1. Download **CodexPock.zip** using the link above. Double-click the ZIP in Finder and open the extracted **CodexPock** folder.
2. Double-click **Install.command**. Keep it beside the other extracted files. The installer adds the widget, registers its hooks, and restarts Pock. For an upgrade, run the new installer the same way.
3. Open **Settings → Hooks** in Codex. Review and trust the entries that run **CodexPockHook** so the widget can show user-routed tool requests. Upgrading from 1.2.x adds a **PreToolUse** entry for `request_permissions` that may need your trust. If your current chat hasn’t picked up the hooks, start a new one. [Codex hook documentation](https://learn.chatgpt.com/docs/hooks)
4. Start a local task in Codex. Look for its status on your Touch Bar and tap to return to that chat. To add or move the button manually, choose **Customize Pock…** from Pock’s menu and drag **Codex Status** into position.

The installer runs under your account, preserves other configured hooks, and adds the button to your existing Pock layout when one is available. The release is ad-hoc signed and has not been notarized by Apple. If macOS blocks it, review the source and use Apple’s **Privacy & Security → Open Anyway** flow if you trust the download. [Apple’s guide to opening downloaded software](https://support.apple.com/en-us/102445)

## Widget preferences

In the Pock menu, open **Manage Widgets…** and select **Codex Agent Status**. Changes take effect immediately and are saved for the next launch.

| Control | Options | Default |
| --- | --- | --- |
| **Check status every** | 1, 2, 5, 10, or 30 seconds | 2 seconds |
| **Automatically cycle through chats** | Advance the Touch Bar selection when at least two chats are listed | Off |
| **Show each chat for** | 3, 5, 10, 15, or 30 seconds | 5 seconds |
| **Status colors** | Choose the indicator color for Working, Ready, Question, Needs approval, or Auto-review | Blue, green, orange, yellow, purple |

Polling controls how quickly the widget picks up changes from Codex. Cycling changes which chat you see. You can still swipe while cycling is on, and a swipe starts a full interval for the new selection. Tap to open the displayed chat. Use the manager’s reset button to restore the defaults.

## What the button means

| Touch Bar label | What’s happening |
| --- | --- |
| **Working** | Codex has an active local turn. The button pulses unless Reduce Motion is on. |
| **Question** | An active chat has a native interactive question. Tap to answer in Codex. |
| **Needs approval** | A tool is waiting for your approval. Tap to open that chat in Codex. |
| **Auto-review** | Codex’s automatic reviewer is working on this turn. |
| **Ready** | Codex marks this chat as unread and it has no active turn. Tap to open it. |
| **No unread** | Codex is open, but there is no active or unread chat. Tap to start a new chat. |
| **Offline** | The desktop app is closed. Tap to open it. |
| **Unknown** | The widget can’t read the local status yet. |

## How it works

Codex Pock runs inside Pock. Codex invokes **CodexPockHook** for selected lifecycle events. The hook matches requests to a session and turn, then writes small private markers using a file lock and atomic replacement. The widget polls at the interval you choose. It finds active chats from desktop presence and matches request markers to the exact chat and turn. It uses the native question events and the current turn’s reviewer setting to distinguish a user prompt from an automatically routed request.

For **Auto-review**, the widget looks up the automatic reviewer’s own turn in the local index. Its latest turn must still be running and must belong to the displayed chat’s current turn. Once the reviewer finishes, the next poll restores the chat’s current status. A review can start and finish between polls. Choose **1 second** to see more short reviews.

When a background chat finishes and Codex marks it unread, the next status check shows **Ready**. It stays in the list until Codex records it as read. Choosing **Mark as unread** updates the same sidebar list. At the next poll an inactive chat appears as **Ready**, even if it is old or has no turns. **Mark as read** removes the chat from that list and from the widget. Active work or a pending response stays visible until the turn ends.

## Architecture

```mermaid
flowchart LR
    C[Codex desktop] -->|lifecycle events| H[CodexPockHook]
    H -->|locked, atomic request markers| M[(Local marker files)]
    W[Pock Touch Bar widget] -->|polls at the selected interval| S[Status check]
    M -->|match by session and turn| S
    A[(codex.db, read only)] -->|active presence and titles| S
    T[(thread_history_1.sqlite, read only)] -->|exact turn, question and reviewer lifecycle| S
    D[(state_5.sqlite, read only)] -->|reviewer identity, archive state and transcript location| S
    U[(Desktop global settings, read only)] -->|current identity and local host| S
    X[Bounded current-turn transcript read] -->|reviewer routing| S
    S --> W
    W -->|tap selected chat| N[NSWorkspace chat deep link]
    N --> C
```

Pock hosts the widget. Codex starts the hook for each matching event. All status data stays on the Mac. Tapping opens the selected thread through `NSWorkspace` and a Codex deep link. If the target is unavailable, it opens a new-chat composer.

## Browse chats

![Two positions of the same button: Release notes is working with one other chat needing attention; Website tests has a question.](docs/sessions-preview.png)

Swipe **left** for the next chat and **right** for the previous one. The counter shows your position, such as **1/2**. An **!1** badge means one *other* chat needs an answer or your approval. Automatic reviews do not count toward this badge. Tap to open the displayed chat. The title is shown even when there is only one chat. The widget looks up the title by the same thread ID it opens on tap. A missing title appears as **Codex**.

Every detected active local chat stays in the list, along with all unread, unarchived top-level chats in the local catalog. There is no age or count limit on unread chats. For **Ready**, the widget reads the desktop sidebar’s `electron-thread-read-state-v1` list from the global settings row in `.codex-global-state.sqlite`, scopes it to the local host and account, and matches those IDs to available chats. Older desktop installations that have no SQLite settings store use `.codex-global-state.json`. Historical server read receipts may still contain entries the sidebar no longer shows. If there is only one chat, the widget omits the counter. If there are no active or unread chats, it shows **No unread** and tapping starts a new chat.

Swiping keeps your selection while that chat remains in the list. Both directions wrap around. When the selected chat leaves the list, the widget prioritizes permission requests, then questions, automatic reviews, ongoing work, and unread chats. Within a priority it prefers the most recently observed activity.

A human-routed request shows **Needs approval** on its own chat. The hook remembers a confirmed human reviewer even when the widget cannot yet look up the transcript. If the turn index lags, the widget checks that the same turn is still active before showing the request. For tools that support automatic review, the widget waits for the current turn to identify the reviewer. It can find that setting after large instruction records. A request with a matching tool ID clears as soon as the local index shows the command is running with a process ID or the tool has finished. Other requests clear on the matching tool result or at turn end. [Codex auto-review](https://learn.chatgpt.com/docs/sandboxing/auto-review)

## Compatibility and privacy

The widget and hook are universal binaries for Apple silicon and Intel. The widget targets macOS 10.15 or later. The current desktop app with Codex requires macOS 14 or later. The integration was tested on an Apple silicon Mac with a physical Touch Bar, Pock 0.9.0-22, and desktop app build 26.1120.50957. [Desktop app requirements](https://help.openai.com/en/articles/9275200-downloading-the-chatgpt-macos-app)

The widget reads local Codex SQLite databases in read-only mode to identify active turns, unread chats, matching display titles, unanswered interactive forms, and archive state. Request markers are matched by exact session and turn. Reviewer checks use only bounded current-turn transcript data and the local state database as a fallback. The hook stores turn IDs and request fingerprints under `~/Library/Application Support/CodexPock/requests/`; it does not save prompts, answers, or raw tool arguments. Neither component sends activity to a server.

Status detection depends on Codex’s local storage format, readable reviewer metadata when available, and hook events. It recognizes native interactive questions in active local turns. Plain-text questions and web-only chats are outside that scope. Some native app and connector prompts do not produce a supported hook. A chat can still show **Working** while one of those prompts is open. When the desktop has multiple saved identities and its active account cannot be determined, the widget omits unread results. A delayed turn index can leave an active chat on **Working** until the current turn and its status are available.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| The installer can’t find Pock | Install Pock in Applications, or run `POCK_APP="/path/to/Pock.app" ./Install.command` from the extracted folder. |
| The button doesn’t appear | Make sure Pock is running and showing its Touch Bar. Open **Customize Pock…** and look for **Codex Status**. |
| The button stays on **Unknown** | Start a local Codex turn and wait a few seconds. If the issue began after an app update, include the Codex and Pock versions in a [GitHub issue](https://github.com/Arasans/codex-pock/issues). |
| A permission request doesn’t appear | Check **Codex → Settings → Hooks** for untrusted or disabled **CodexPockHook** entries. Start a fresh chat after trusting them. |
| **Needs approval** stays visible after review | The decision can precede the recorded tool result. The widget checks the same chat, turn, and tool ID for execution or completion. Requests without a tool ID clear on a matching hook result or turn end. |
| A chat title is missing | Codex may not have a readable local title yet. The widget uses **Codex** as the fallback title. |
| Tapping opens a new chat | The widget falls back to the new-chat composer when there’s no active chat target or the chat link can’t be opened. |

## Uninstall

1. Remove **Codex Status** through Pock’s **Customize Pock…** menu, then quit Pock.
2. Open `~/.codex/hooks.json` in a text editor. Remove only the hook handlers that run `~/Library/Application Support/CodexPock/CodexPockHook` (the command uses your full home path). Keep any other handlers, even when they share an event. Save the file as valid JSON.
3. In Finder, use **Go → Go to Folder…** to find the widget at `~/Library/Application Support/Pock/Widgets/CodexAgentWidget.pock`. Move it and the widget’s support folder, `~/Library/Application Support/CodexPock/`, to the Trash. Reopen Pock.

## Build and test

With Xcode Command Line Tools installed, run these commands from the repository root. The build creates the same installer layout under `build/CodexPock.zip`.

```sh
./build.sh
xcrun clang -fobjc-arc -framework AppKit -lsqlite3 tests/StatusTests.m CAActivityStore.m CAPreferences.m -o build/status-tests
./build/status-tests
xcrun clang -fobjc-arc -framework AppKit -lsqlite3 tests/ReviewStatusTests.m -o build/review-tests
./build/review-tests
xcrun clang -fobjc-arc -framework AppKit -lsqlite3 tests/ApprovalStatusTests.m CAActivityStore.m CAPreferences.m -o build/approval-tests
./build/approval-tests
xcrun clang -fobjc-arc -framework AppKit tests/PreferencesTests.m CAPreferences.m -o build/preferences-tests
./build/preferences-tests
xcrun clang -fobjc-arc -framework Foundation tests/SwipeGestureTests.m -o build/swipe-tests
./build/swipe-tests
xcrun clang -fobjc-arc -framework AppKit -framework QuartzCore -lsqlite3 tests/TouchResponderTests.m CAStatusSource.m CAActivityStore.m CAPreferences.m -o build/responder-tests
./build/responder-tests
xcrun clang -fobjc-arc -framework AppKit -lsqlite3 tests/AutoCycleTests.m CAActivityStore.m -o build/auto-cycle-tests
./build/auto-cycle-tests
/usr/bin/python3 -m unittest discover -s tests -v
```

The hook tests use temporary directories for installation and configuration checks.

## License

[MIT](https://github.com/Arasans/codex-pock/blob/main/LICENSE)
