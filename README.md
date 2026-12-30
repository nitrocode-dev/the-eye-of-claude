# The Eye Of Claude

A creepy little app for Mac and Windows that shows what [Claude Code](https://claude.com/claude-code) is doing right now. Every running chat and helper agent gets its own eye, drawn out of the real code that chat is working on.

![A chat watching over its two helpers](docs/helpers.jpg)

- **The eye shows the mood.** It scans while reading, darts around while working, drifts up while thinking, and looks around your screen and back at you when it is waiting for you.
- **It reacts.** An eye goes bloodshot when something fails, and slowly shuts when its chat closes. Past 70% of your 5 hour limit, all the eyes get redder and droopier.
- **It turns green when Claude is planning,** with the words "plan mode" passing through the pupil.
- **It watches over its helpers.** Helper agents are small eyes in a row under their chat, each with its own code. The big eye looks at whoever is busy, and the number in its pupil is how many are working.
- **Under each eye:** the chat's name, what it is doing, how long it has been at it, the model and effort, and the code typing itself out.
- **Along the top:** how much of your 5 hour and weekly limits you have used (see below).
- **Start at Login** is in the app's menu, off until you turn it on.
- **Click the text under an eye** to bring that chat's window to the front. Chats in the Claude desktop app open there. On a Mac it finds the exact window in Terminal and iTerm, and other terminal apps just come forward. On Windows it brings the terminal window forward, but cannot switch tabs. macOS asks for permission the first time.
- **Light mode**, with the button in the top right corner or Cmd+L. For the masochists, I added a white mode that I personally hate, but maybe you guys like it?

| One chat | Light mode |
|---|---|
| ![One big eye](docs/one.jpg) | ![Light mode](docs/light.jpg) |

## Install

### Windows

1. Download the Windows zip from the [releases page](https://github.com/nitrocode-dev/the-eye-of-claude/releases/latest) and unzip it.
2. Run `TheEyeOfClaude.exe` and keep the files beside it. Windows may warn you because the app is not signed: click **More info**, then **Run anyway**.
3. Right-click the window for light mode, full screen and Start with Windows.

You need Windows 10 or 11. Claude Code inside WSL is not supported.

### Mac

You need macOS 13 or newer, on Apple silicon or Intel.

1. Download **The Eye Of Claude.dmg** from the [latest release](https://github.com/nitrocode-dev/the-eye-of-claude/releases/latest) and open it.
2. Drag The Eye Of Claude onto the Applications folder.
3. Open it. The first time, macOS will say it cannot verify the app, because it is not signed with a paid Apple developer account. Click Done, go to System Settings > Privacy & Security, scroll down and click **Open Anyway**. You only do this once per version.

### Or build it yourself

This skips the warning. You need Apple's command line tools (`xcode-select --install`).

```sh
git clone https://github.com/nitrocode-dev/the-eye-of-claude.git
cd the-eye-of-claude
./build.sh
```

That builds the app and puts it in your Applications folder as **The Eye Of Claude**, replacing any older copy. `./build.sh dmg` makes the installer instead.

It has only been tried on one Apple silicon Mac running macOS 26.

## Updates

Each time it opens, the app asks GitHub whether there is a newer release. If there is, an "Update" button appears at the top right and takes you to the release page. To update, install the new version over the old one, or run `git pull && ./build.sh` if you built it yourself.

## Usage bars

The usage bars read `~/.cache/claude-statusbar/last_stdin.json`, a file saved by the `claude-statusbar` status line (`cs`). Without it, everything else still works and the bars stay hidden.

## Privacy

The app only reads, and changes nothing: the chat logs in `~/.claude/projects` and the usage file above. If you turn on cloud chats, it also reads the text in the Claude app's window, but not what you are typing there. None of it leaves your Mac. The only time the app goes online is the update check, a plain request to GitHub that says nothing about you or your chats.

It does put whatever Claude reads or writes on screen, including any passwords or keys, so think before you share your screen.

## Good to know

- Works with Claude Code in a terminal and in the Code tab of the Claude desktop app. Chats that run in the cloud save no logs on your computer. On a Mac, **Show Cloud Chats Open in the Claude App** in the app's menu gives the one open in the Claude window an eye, by reading that window's text. It needs the Accessibility permission, which macOS asks for again after each update, shows one such chat at a time, and unfolds the chat's list of background tasks once, to see every helper. The list does not say who runs which command, so the app matches them by name. A chat in the desktop app loses its eye after an hour of quiet, until you use it again. On Windows they get no eye. On a Mac you can turn off eyes for desktop app chats with **Show Desktop App Chats** in the app's menu.
- Code shows up just after Claude writes it, because Claude Code saves each step once it is finished.
- The logs do not say when Claude is waiting for a permission, so the eye keeps saying it is running a command.
- The log format is not documented, so a Claude Code update could break things. The parsing is all in `events.js`; `node check.js` runs its tests.
- As many eyes as you need. When it gets crowded they shrink, and the code and then the names make way.

An unofficial fan project, not made or endorsed by Anthropic.

## License

MIT, see [LICENSE](LICENSE).
