# Codex Pock

See what Codex is doing on your MacBook Pro’s Touch Bar. The button pulses while Codex works. When a chat asks a question or needs permission, tap the button to open that chat.

**[Download the macOS installer](https://github.com/Arasans/codex-pock/releases/latest/download/CodexPock.zip)** · [Release notes](https://github.com/Arasans/codex-pock/releases/latest)

![The same Touch Bar button in four states: Ready, Working, Question, and Permission needed.](docs/status-preview.png)

## Install

You’ll need a **MacBook Pro with a Touch Bar**, [Pock](https://pock.app/), and the [ChatGPT desktop app with Codex](https://chatgpt.com/download/). The installer uses Apple’s `/usr/bin/python3`. If macOS prompts you to install Command Line Tools, finish that installation before continuing. You can also install the tools with `xcode-select --install`.

1. Download **CodexPock.zip** using the link above. Double-click the ZIP in Finder and open the extracted **CodexPock** folder.
2. Double-click **Install.command**. Keep it beside the other extracted files. The installer adds the widget, registers its hooks, and restarts Pock. For an upgrade, run the new installer the same way.
3. Open **Settings → Hooks** in Codex. Review and trust the entries that run **CodexPockHook** so the widget can show tool approval requests. If your current chat hasn’t picked up the hooks, start a new one. [Codex hook documentation](https://learn.chatgpt.com/docs/hooks)
4. Start a local task in Codex. Look for **Codex · Working** on your Touch Bar and tap it to return to the chat. To add or move the button manually, choose **Customize Pock…** from Pock’s menu and drag **Codex Status** into position.

The installer runs under your account, preserves other configured hooks, and adds the button to your existing Pock layout when one is available. The release is ad-hoc signed and has not been notarized by Apple. If macOS blocks it, review the source and use Apple’s **Privacy & Security → Open Anyway** flow if you trust the download. [Apple’s guide to opening downloaded software](https://support.apple.com/en-us/102445)

## What the button means

| Touch Bar label | What’s happening |
| --- | --- |
| **Working** | Codex is working on a local turn. The button pulses unless Reduce Motion is on. |
| **Ready** | Codex is open with no detected active turn. Tapping opens a new, empty Codex chat. |
| **Question** | A chat has an interactive question. Tap to answer it in Codex. |
| **Permission needed** | A tool has requested approval. Tap to review the request in Codex. |
| **Offline** | The desktop app is closed. Tap to open it. |
| **Unknown** | The widget can’t read the local status yet. |

The widget checks about every two seconds. With several active chats, a permission request takes priority over a question, followed by ongoing work. The button opens the selected chat. Without a chat target, it opens the new-chat composer.

## Compatibility and privacy

The widget and hook are universal binaries for Apple silicon and Intel. The widget targets macOS 10.15 or later. The current desktop app with Codex requires macOS 14 or later. The integration was tested on an Apple silicon Mac with a physical Touch Bar, Pock 0.9.0-22, and desktop app build 26.1120.50957. [Desktop app requirements](https://help.openai.com/en/articles/9275200-downloading-the-chatgpt-macos-app)

The widget reads local Codex SQLite databases in read-only mode to detect active desktop turns and interactive forms. The hook stores turn IDs and pending-request markers under `~/Library/Application Support/CodexPock/requests/`. It does not save prompts, answers, or tool arguments. Neither component sends activity to a server.

Status detection depends on Codex’s local storage format and hook events. It covers active local desktop turns. Plain-text questions, finished turns, and web-only chats are outside that scope.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| The installer can’t find Pock | Install Pock in Applications, or run `POCK_APP="/path/to/Pock.app" ./Install.command` from the extracted folder. |
| The button doesn’t appear | Make sure Pock is running and showing its Touch Bar. Open **Customize Pock…** and look for **Codex Status**. |
| The button stays on **Unknown** | Start a local Codex turn and wait a few seconds. If the issue began after an app update, include the Codex and Pock versions in a [GitHub issue](https://github.com/Arasans/codex-pock/issues). |
| A permission request doesn’t appear | Check **Codex → Settings → Hooks** for untrusted or disabled **CodexPockHook** entries. Start a fresh chat after trusting them. |
| **Permission needed** stays visible after approval | The marker can remain until the tool returns or the turn ends, especially with simultaneous requests for the same tool. |
| Tapping opens a new chat | The widget falls back to the new-chat composer when there’s no target or the active chat link can’t be opened. |

## Uninstall

1. Remove **Codex Status** through Pock’s **Customize Pock…** menu, then quit Pock.
2. Open `~/.codex/hooks.json` in a text editor. Remove only the hook handlers that run `~/Library/Application Support/CodexPock/CodexPockHook` (the command uses your full home path). Keep any other handlers, even when they share an event. Save the file as valid JSON.
3. In Finder, use **Go → Go to Folder…** to find the widget at `~/Library/Application Support/Pock/Widgets/CodexAgentWidget.pock`. Move it and the widget’s support folder, `~/Library/Application Support/CodexPock/`, to the Trash. Reopen Pock.

## Build and test

With Xcode Command Line Tools installed, run these commands from the repository root. The build creates the same installer layout under `build/CodexPock.zip`.

```sh
./build.sh
xcrun clang -fobjc-arc -framework AppKit -lsqlite3 tests/StatusTests.m CAActivityStore.m -o build/status-tests
./build/status-tests
/usr/bin/python3 -m unittest discover -s tests -v
```

The hook tests use temporary directories for installation and configuration checks.

## License

[MIT](https://github.com/Arasans/codex-pock/blob/main/LICENSE)
