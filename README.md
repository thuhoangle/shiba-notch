<p align="center">
  <img src="docs/images/sprite-matcha-cup.png" height="44" alt="">&nbsp;<img src="docs/images/sprite-dachshund-run.gif" height="44" alt="">
</p>

<h1 align="center">ShibaNotch</h1>

<p align="center">
  <b>Your Claude Code and Codex sessions, living in the MacBook notch.</b><br>
  Approve, answer and check in on every agent without leaving the app you're in.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26%2B-000?logo=apple&logoColor=white" alt="macOS 26+">
  <img src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white" alt="Swift 6.2">
  <img src="https://img.shields.io/badge/Claude_Code-hooks-D97757" alt="Claude Code hooks">
  <img src="https://img.shields.io/badge/license-MIT-3DA639" alt="MIT license">
</p>

<p align="center">
  <img src="docs/images/panel-agents.png" width="960" alt="The expanded notch panel on the Sessions tab: five sessions, one of them marked Codex, each with a pixel avatar, its branch, its linked PR and what it is doing right now.">
</p>

ShibaNotch turns the MacBook notch into a control surface for Claude Code and Codex. Every session
reports to it through hooks: what it is running, when it needs you, when it is done. Codex rows
carry a small "Codex" tag. You approve a
command, answer a question or jump to a session from whatever app you are in, and the notch stays
black and quiet when nothing needs you.

https://github.com/user-attachments/assets/cc95c92a-5c30-4a0c-8828-d5a3b01dfd37

## At rest

<p align="center">
  <img src="docs/images/notch-wings.png" width="760" alt="The collapsed notch with a small cat avatar in its left wing.">
</p>

Collapsed, ShibaNotch is the notch. Two small wings grow out of it only while something is going
on: the left one shows the session that most needs you, the right one how many share that state.
Hover the notch, or press <kbd>⌃</kbd><kbd>⌥</kbd><kbd>Space</kbd>, to open the panel.
On a display without a notch, a small pill in the middle of the menu bar shows the same avatar
and count, and the panel opens from it.

## It comes to you

<p align="center">
  <img src="docs/images/banner-approval.png" width="760" alt="An approval banner under the notch: Run this command? pnpm db:migrate --env staging, with a countdown ring, Deny and Allow.">
</p>

When a session asks for permission, the notch drops a banner with the exact command, a countdown
and **Allow** / **Deny** (<kbd>⌘</kbd><kbd>Return</kbd> allows). The ⋯ menu offers **Always allow
in this repo** for commands that are safe to repeat (Claude Code only). If nobody answers within
the approval window, the agent falls back to its own prompt, so the notch never blocks a session.

<p align="center">
  <img src="docs/images/banner-finished.png" width="760" alt="A Finished banner: webapp, Dark mode is in. All 214 tests pass, 6 files +184 −22, 5m 12s, Open.">
</p>

When a turn of 20 seconds or more finishes, a banner says which session, its last line, what it
changed on disk and how long it took. **Open** brings that session forward: the Claude desktop
app, its tmux pane or its terminal. Single-choice questions from `AskUserQuestion` show up as
chips you can click.

## One panel for the whole day

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/images/panel-inbox.png" alt="The Inbox tab: a pending approval with its command, then two finished turns and a failing CI run marked with a chili.">
      <p><b>Inbox</b> collects what is waiting on you: approvals first, oldest first, then finished
      turns and failing CI on your PRs, newest first. Close a CI card with × and it stays away
      until you push a new commit.</p>
    </td>
    <td width="50%" valign="top">
      <img src="docs/images/panel-prs.png" alt="The PRs tab: open and draft pull requests split into Mine and Need my review. A green check marks a PR ready to merge, a green branch one with green CI still waiting on something, a red branch one with failing CI or a conflict, and a gray branch a draft. The Draft group is folded to its header. A key pinned at the bottom of the panel names each icon shown.">
      <p><b>PRs</b> lists your open pull requests and the ones waiting for your review, refreshed
      through <code>gh</code>. One icon per PR says what's next: a green check when it can merge
      now, a green branch when CI passed but review or a rule still holds it, a red branch for
      failing CI or a conflict, a clock while CI runs, and a gray branch for drafts. Drafts
      stay folded under their header until you click it. A key pinned at the bottom of the
      panel names the icons the list uses.</p>
    </td>
  </tr>
</table>

- **Sessions** shows every live session with its branch, linked PR and current tool. Click a row to
  open its detail and send it a message from the notch.
- **Cleaner** finds worktrees and developer caches you can safely reclaim, shows what each would
  cost to delete and asks before it removes anything.
- **Chat** asks Claude or Codex a question from the CLI already on your Mac. Chat answers in an
  empty folder with its tools off. Ask reads a project you pick and changes nothing. Code is a
  full Claude Code session in the project; each edit or command your settings don't already
  allow waits for your OK in the notch. Continue in Terminal picks any chat up in a full
  session. A Claude chat can also move to Claude Desktop; its replies there don't come back,
  so the notch stops sending in it and offers to open it in Claude Desktop or Terminal, or to
  delete the notch's copy. A chat already resumed in Claude Desktop locks the same way.

<p align="center">
  <img src="docs/images/panel-chat.png" width="960" alt="The Chat tab: a question about Swift actors and a finished answer from Claude Sonnet, with Copy, Continue in Terminal, New chat and Delete.">
</p>

<p align="center">
  <img src="docs/images/panel-chat-code.png" width="960" alt="A Code chat in the api project: Claude explains the change, the status line says Edit is waiting for your OK, and the approval card for editing retry.ts sits under it with Deny and Allow.">
</p>

- **Shelf** collects files from different folders so you can send them together. Drag files
  onto the notch: it opens on the Shelf tab and they land there, wherever they came from. Click a
  row to select it; hover for Quick Look, Rename (it renames the file on disk, and the notice
  offers Undo) and Remove. Sort by date added, name, kind or size. The stack at the bottom drags
  every file, or just the selected ones, into Mail, Slack, Finder or any app in one go. The
  shelf only points at your files: removing one or clearing the shelf never touches them, and
  the list survives a restart. While files wait, the collapsed notch shows a tray and how many.
- **Simulator** (the phone icon, with a green dot while a simulator runs and a red one while it
  records) mirrors the booted iOS Simulator live in the notch. Pick or boot a device, open a URL or deep link, launch your own
  apps, and use the controls bar to pause the mirror, save a screenshot or a recording to the
  Desktop, switch light and dark mode, and set the status bar clock to 9:41. The live view needs
  Screen Recording permission; without it, or with the Simulator window closed, the mirror
  updates every 2 seconds instead. Agents can grab the same screen with `shiba sim-shot`.

<p align="center">
  <img src="docs/images/panel-simulator.png" width="960" alt="The Simulator tab: a live mirror of an iPhone 17 Pro showing a notes app, a controls bar with pause, screenshot, record, dark mode and a highlighted 9:41, and beside it the device picker, a deep link field and three of your apps.">
</p>

Quitting Simulator leaves its devices booted in the background, where they keep using memory.
When Simulator quits with devices still booted, a banner names them and offers **Shut down**,
which shuts down only the devices it names. A device an agent boots without opening Simulator
never brings up the banner, but if Simulator quits while one runs, it is named too, so check the
list before you click.

<p align="center">
  <img src="docs/images/banner-simulator-shutdown.png" width="760" alt="A banner under the notch: iPhone 17 Pro is still running. Simulator quit, but the device stays booted. Not now and Shut down.">
</p>

## Meet the cast

Every session gets a pixel avatar for its state, so you can read the notch from across the desk.
The label always repeats the state, so color and motion are never the only signal.

<table align="center">
  <tr>
    <td align="center"><img src="docs/images/sprite-rabbit-run.gif" height="64" alt=""><br><sub>Working</sub></td>
    <td align="center"><img src="docs/images/sprite-cat-plead.gif" height="64" alt=""><br><sub>Waiting for approval</sub></td>
    <td align="center"><img src="docs/images/sprite-shiba-ask.gif" height="64" alt=""><br><sub>Needs input</sub></td>
    <td align="center"><img src="docs/images/sprite-otter-sleep.gif" height="64" alt=""><br><sub>Idle</sub></td>
  </tr>
</table>

A finished turn gets a drink of its own. **Dark** (the default) is a martini with bobbing
olives; **Bright** is a pink lily swaying on its stem. A failing CI run gets a glinting chili.
Up in the header, the dachshund chases an iced matcha by day and a beer from 4 pm to 9 am;
Settings › Header drink changes both hours.

<table align="center">
  <tr>
    <td align="center"><img src="docs/images/sprite-martini-olive.gif" height="64" alt=""><br><sub>Finished, Dark</sub></td>
    <td align="center"><img src="docs/images/sprite-lily-bloom.gif" height="64" alt=""><br><sub>Finished, Bright</sub></td>
    <td align="center"><img src="docs/images/sprite-chili-pepper.gif" height="64" alt=""><br><sub>CI failing</sub></td>
    <td align="center"><img src="docs/images/sprite-matcha-cup.png" height="64" alt=""><br><sub>Day</sub></td>
    <td align="center"><img src="docs/images/sprite-beer-mug.png" height="64" alt=""><br><sub>Evening</sub></td>
  </tr>
</table>

Settings (<kbd>⌘</kbd><kbd>,</kbd> from the paw menu) switch the avatars between **Pixel** and
**Dots** and the Finished mood between **Dark** and **Bright**. In Dots, the martini, the lily
and the chili draw as a halftone. Reduce Motion keeps every avatar still.

## Requirements

- Any Mac on macOS 26 or later (displays without a notch get a pill in the menu bar)
- Swift 6.2 (Xcode 26) to build
- [Claude Code](https://docs.claude.com/en/docs/claude-code), Codex, or both, with the ShibaNotch
  hooks installed
- [`gh`](https://cli.github.com), logged in, for the PRs tab
- The `claude` or `codex` CLI, signed in, for the Chat tab
- `jq` for click-to-focus (it ships in `/usr/bin` since macOS 15)

## Install and update

```bash
scripts/install.sh
```

The script builds a release bundle, quits the running ShibaNotch, moves the old
`~/Applications/ShibaNotch.app` to the Trash, copies the new build in with `ditto` and opens it.
It prints the install path and the commit it came from (`-dirty` means uncommitted changes went
in). Run it again from any checkout to update.

After an update, Settings → **What's new** lists what changed, newest day first, each line with
a link to its PR and, where one helps, a picture.

`~/Applications` needs no admin password, and Spotlight, Raycast and the Apps view index it.

Then open Settings → **Agents** and click **Connect** next to Claude Code. It adds ShibaNotch's
hooks to `~/.claude/settings.json`, pointing at the copy of `notch-hook.sh` inside the installed
app, after saving a backup beside the file. [hooks/README.md](hooks/README.md) lists exactly
what it writes and explains what each hook sends.

For Codex, click **Connect** next to Codex. It adds the same kind of entries to
`~/.codex/hooks.json`, after any hooks already there. Codex runs a new hook only after you trust
it: the next Codex session asks you to review the ShibaNotch entries (in a session that is already
open, type `/hooks`).

To let agents and scripts send screenshots, notices and files, link `hooks/shiba` onto your
PATH; see [the `shiba` command](hooks/README.md#the-shiba-command), which also has a
`CLAUDE.md` snippet.

While ShibaNotch is quitting, hooks get no answer and Claude Code falls back to its own
permission prompts.

To start ShibaNotch at login, open Settings (<kbd>⌘</kbd><kbd>,</kbd> from the paw menu) and turn
on **Open at login**. If the status reads "Waiting for approval", click **Open Login Items
Settings…** and allow it there. Turn it on from the installed copy: macOS registers whichever
bundle is running.

## Configure

`~/.config/shiba-notch/config.json` is optional; every key has a default.

```json
{
  "watchedRepos": ["acme/webapp"],
  "prRefreshSeconds": 180,
  "approvalWindowSeconds": 30
}
```

| Key | Default | What it does |
| --- | --- | --- |
| `watchedRepos` | `[]` | `owner/name` repos whose open PRs are listed next to your own |
| `prRefreshSeconds` | `180` | How often the PRs tab asks `gh`; at least 30 |
| `approvalWindowSeconds` | `30` | How long a hook waits for a notch click before Claude Code asks instead |

<details>
<summary><b>One copy at a time</b></summary>

Only one ShibaNotch can own the hook socket. When a copy starts, it asks every other running copy
(installed or a worktree's `build/` bundle) to quit, waits up to 5 s for the socket to free, force
quits a copy that does not answer, then takes over. If something else still holds the socket after
that, it shows an alert and exits.

</details>

<details>
<summary><b>Stable code signing</b></summary>

`scripts/bundle-app.sh` signs with a keychain identity named `ShibaNotch Local` (override with
`SIGN_IDENTITY`). Without one it signs ad hoc and prints a warning. An ad hoc signature changes on
every build, so macOS can treat each build as a new app and drop its Automation grants and its
login item.

To create the identity once:

1. Open Keychain Access (`/System/Library/CoreServices/Applications/Keychain Access.app`).
2. Choose **Keychain Access › Certificate Assistant › Create a Certificate…**
3. Name `ShibaNotch Local`, Identity Type **Self-Signed Root**, Certificate Type
   **Code Signing**. Click **Create**, keep the login keychain.
4. Check that it shows up: `security find-identity -p codesigning`
5. Run `scripts/install.sh`. If macOS asks whether `codesign` may use the key, click
   **Allow**. **Always Allow** skips the prompt on later builds, but then any program running as
   you can sign a swapped binary as ShibaNotch and keep its permissions.

The first signed build is a new signer, so grant Automation again when asked. Later builds keep
the grants.

</details>

<details>
<summary><b>Uninstall</b></summary>

1. Click **Disconnect** for each agent in Settings → Agents, or later remove the
   `notch-hook.sh` entries from `~/.claude/settings.json` and `~/.codex/hooks.json` by hand.
2. Turn off **Open at login** in Settings, or remove ShibaNotch in System Settings › General ›
   Login Items.
3. Quit ShibaNotch from the paw menu.
4. `trash ~/Applications/ShibaNotch.app`
5. Optional: `trash ~/.config/shiba-notch "$HOME/Library/Application Support/ShibaNotch"`

</details>

## Development

```bash
swift test
```

- `scripts/mock-hooks.sh single|queue|short|approval|diff|all` sends fake hook events to the
  running app, to check banners by eye.
- `scripts/readme-shots.sh` re-renders every image in `docs/images` from the real panel views,
  fed the made-up sessions in `Sources/ShibaNotch/StagedFixtures.swift`. It needs `ffmpeg` for the
  sprite GIFs and leaves a running ShibaNotch alone.
- Sprites live as JSON in `design/sprites`; `scripts/gen-sprites.py` turns them into Swift. A
  sprite with a `halftone` map (palette key to dot size, 0 to 1) draws as a halftone in the Dots
  style instead of an outline.

## License

[MIT](LICENSE)
