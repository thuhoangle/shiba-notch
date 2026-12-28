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
  <b><a href="https://github.com/thuhoangle/shiba-notch/releases/latest/download/ShibaNotch.dmg">Download for Mac</a></b><br>
  Apple silicon, macOS 26 or later
</p>

<p align="center">
  <img src="docs/images/panel-agents.png" width="960" alt="The expanded notch panel on the Sessions tab: five sessions, one of them marked Codex, each with a pixel avatar, its branch, its linked PR, the tokens it used and what it is doing right now. Below them, how much of Claude's and Codex's 5-hour and weekly limits is used.">
</p>

ShibaNotch turns the MacBook notch into a control surface for Claude Code and Codex. Every session
reports to it through hooks: what it is running, when it needs you, when it is done. Codex rows
carry a small "Codex" tag. You approve a
command, answer a question or jump to a session from whatever app you are in, and the notch stays
black and quiet when nothing needs you.

https://github.com/user-attachments/assets/55c5b2c9-bef3-4c52-a033-a22088674a92

## At rest

<p align="center">
  <img src="docs/images/notch-wings.png" width="760" alt="The collapsed notch with a small cat avatar in its left wing.">
</p>

Collapsed, ShibaNotch is the notch. Two small wings grow out of it only while something is going
on: the left one shows the session that most needs you, the right one how many share that state.
A new avatar moves for a second or two, then holds still. A turn that finished shows for a few
seconds, and failing CI on your own pull requests stays until you open the Inbox.
Hover the notch, or press <kbd>⌃</kbd><kbd>⌥</kbd><kbd>Space</kbd>, to open the panel.
On a display without a notch, a small pill in the middle of the menu bar shows the same avatar
and count, and the panel opens from it. With more than one display, ShibaNotch stays on the
built-in one; Settings → **General** → **Display** moves it to any other, or puts it on all of
them. On all of them, a banner and the shortcut open on the display the pointer is on.

<p align="center">
  <img src="docs/images/notch-limit.png" width="760" alt="The collapsed notch with a yellow ring, most of the way round, about the avatar in its left wing.">
</p>

Once 70% of a plan limit of an agent you have running is used, a ring around the avatar shows how
far along it is: yellow, then red from 90%. With no session open, it counts both Claude and Codex.
With nothing else to show, the wings stay out for the ring and the percentage. Settings →
**General** turns the ring off; the panel and the banner still show your limits.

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

<p align="center">
  <img src="docs/images/banner-limit.png" width="760" alt="A banner under the notch with a red ring: 91% used, Claude, this week. When it resets, and 2 agents working. Dismiss and Show sessions.">
</p>

When a 5-hour or weekly limit reaches 90%, and again when it runs out, a banner says which one,
when it resets and how many agents are still working. Each shows once per limit period.

## One panel for the whole day

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/images/panel-inbox.png" alt="The Inbox tab: a pending approval with its command, then two finished turns and a failing CI run marked with a chili, with Clear all pinned below the list.">
      <p><b>Inbox</b> collects what is waiting on you: approvals first, oldest first, then finished
      turns and failing CI on your PRs, newest first. Close a CI card with × and it stays away
      until you push a new commit. <b>Clear all</b>, pinned below the list, closes every card but
      the approvals and questions.</p>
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

- **Sessions** shows every live session with its branch, linked PR and current tool. Ones that need
  you come first, then working ones, with sessions idle for over 30 minutes at the bottom; rows
  hold still while the pointer is over them. Claude Code sessions already running when the app
  opens are listed too. Click a row to open its detail and send it a message from the notch. Each
  row counts the tokens the session used, without cached input. Claude's and Codex's 5-hour and
  weekly limits sit at the bottom; a limit your plan does not report is left out, and clicking
  **Limits** folds them to one line. Claude's come from the `claude` CLI every 5 minutes, without
  sending a message; Codex's are as of its last answer.
- **Cleaner** finds worktrees and developer caches you can safely reclaim, shows what each would
  cost to delete and asks before it removes anything. It sizes Xcode DerivedData, DeviceSupport
  and simulator caches, the CocoaPods, Gradle, npm, Yarn, pnpm and bun caches, Homebrew and
  Playwright downloads, and lists what it never touches, such as Xcode Archives. The pnpm store
  and Homebrew cache are pruned by their own tools, which keep what projects still use, so they
  stay out of the safe-to-reclaim total.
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

<p align="center">
  <img src="docs/images/panel-cleaner.png" width="960" alt="The Cleaner tab: 28.16 GB safe to reclaim, a Clean all button, and green Safe tiles for Xcode DerivedData at 18.84 GB, unavailable simulators, simulator caches, the CocoaPods cache, the pnpm store and the bun cache, each with its size. The pnpm store and unavailable simulators tiles read Cleaned by pnpm or xcrun, not in total.">
</p>

- **Shelf** collects files from different folders so you can send them together. Drag files
  onto the notch: it opens on the drop page, and files dropped on **Add to** land on the shelf,
  wherever they came from. Click a
  row to select it; hover for Quick Look, Rename (it renames the file on disk, and the notice
  offers Undo) and Remove. Sort by date added, name, kind or size. The stack at the bottom drags
  every file, or just the selected ones, into Mail, Slack, Finder or any app in one go. The
  shelf only points at your files: Remove and Clear never touch them and offer Undo, and the
  list survives a restart. The Shelf tab's badge counts the files on all your shelves.

  Keep more than one shelf: the chips above the list switch between them, and "+" makes a new
  one. Double-click a chip to rename it; right-click to pin or delete it (the notice
  offers Undo). Drag rows onto another chip, or right-click one and choose **Move to**. When
  you drag files onto the notch, drop them on **Add to** the current shelf, on **New shelf**, or
  on the chip of any other shelf. The arrow beside "+" makes a **Shelf from Clipboard**:
  copied files are listed where they are, while a copied image or text is saved to a file that
  is deleted once it leaves your shelves. A copied password is not saved. Shelves clear
  themselves 24 hours after files were last added, unless you pin them; Settings → General →
  Shelf changes that to 1 hour, 7 days or never, and can keep empty shelves until you delete them.

  The buttons beside the stack work on the selected files, or on the whole shelf when none is
  selected; right-click a row for the same actions. **Share…** opens the system share sheet,
  **AirDrop** sends straight to a device nearby, and **Zip** adds a zip to the shelf. The "…" menu
  has **Move to Folder…**, which offers Undo, and **Copy to Folder…**. Neither overwrites
  anything: when a name is taken you choose Keep Both or Skip. Zips are saved in
  `~/Library/Application Support/ShibaNotch/Made`, never next to your files, and deleted once they
  leave your shelves, so drag or move out the ones you want to keep. One you sent to a session
  stays until that session ends.

  The paper plane is **Send to**: pick a new chat, an open chat or a running session, and the
  files wait in its message field while you type. Nothing is sent until you send it, and the files
  stay on the shelf. Chat takes images, PDFs and text files; a session takes any file, up to 6 at a
  time, and images up to 10 MB. When some files can't go, a line by the field says which and why.

<p align="center">
  <img src="docs/images/panel-shelf.png" width="960" alt="The Shelf tab: chips for a pinned Send to design shelf with 5 files, Invoices Dec with 3 and Clipboard with 2. Below, five files from different folders, two of them selected, and a stack that says Drag 2 selected with three groups of buttons beside it: Remove, Quick Look and Show in Finder; Send to, Share, AirDrop and Zip; then Image actions, dimmed because a movie is selected, and More.">
</p>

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

### Drag to the notch

- **File actions** work on images dragged onto the notch. The drop page shows the shelf on top,
  with a chip for each of your shelves, and the actions under it: **Convert** (PNG, JPEG, HEIC or TIFF), **Resize** (75%, 50% or 25%),
  **Compress**, **Remove background**, **Copy text**, **Make PDF** and **AirDrop**. Convert and
  Resize ask what to make once you drop. Every result is saved next to the original under a new
  name, such as `photo (50%).png`, and nothing is ever overwritten. Compress saves JPEG or HEIC,
  keeps transparency in HEIC, and saves nothing when the file would not get smaller. Copy text
  reads the image's text, Vietnamese included, puts it on the clipboard and saves it as a `.txt`.
  Make PDF puts every dropped image on its own page. AirDrop takes any file. A line under the
  open tab shows the action at work, with Cancel, and then **Show in Finder**. Images already on
  a shelf get the same actions from the wand in the shelf's footer, or **Image Actions** in a
  row's right-click menu.

<p align="center">
  <img src="docs/images/panel-file-actions.png" width="960" alt="The drop page. Under Keep on a shelf: Add to Send to design, 5 files, and New shelf, then chips for the Send to design, Invoices Dec and Clipboard shelves. Under Or act on it, one row: Convert, Resize, Compress, Remove background, Copy text, Make PDF and AirDrop.">
</p>

- **Snap zones** lays windows out. Drag any window by its title bar up to the notch: it opens on
  five small screens, Halves, Full screen, Quarters, Thirds and Focus (one large window with two
  stacked beside it). Let go over a part and the window takes that part of the display the notch
  is on. Snap zones is off until you turn it on in Settings → Features, and it needs
  Accessibility access, which that page asks for.

<p align="center">
  <img src="docs/images/panel-snap-zones.png" width="960" alt="The snap page: Halves, Full screen, Quarters, Thirds and Focus drawn as small screens. The left half of Halves is lit, and the line under them says Left half.">
</p>

### Pick what the notch shows

Settings → Features turns off the parts you don't use. PRs, Chat, Shelf, Cleaner and Simulator
each hide their tab; File actions and Snap zones stop answering drags. Inbox and Sessions always
stay. Turning a tab off keeps its data: PRs still put failing CI in Inbox, and files stay on their
shelves. With Shelf and File actions both off, a file drag no longer opens the notch.

## Meet the cast

Every session gets a pixel avatar for its state, so you can read the notch from across the desk.
The label always repeats the state, so color and motion are never the only signal.

Two themes can play the part. **Zoo** (the default) has a different animal for each state;
**Shibapawpaw** is one shiba with a lot of feelings. Switch between them in Settings →
**Appearance**.

<table align="center">
  <tr>
    <th></th>
    <th><sub>Working</sub></th>
    <th><sub>Waiting for approval</sub></th>
    <th><sub>Needs input</sub></th>
    <th><sub>Idle</sub></th>
    <th><sub>Finished</sub></th>
    <th><sub>CI failing</sub></th>
  </tr>
  <tr>
    <th align="left">Zoo</th>
    <td align="center"><img src="docs/images/sprite-rabbit-run.gif" height="48" alt=""></td>
    <td align="center"><img src="docs/images/sprite-cat-plead.gif" height="48" alt=""></td>
    <td align="center"><img src="docs/images/sprite-shiba-ask.gif" height="48" alt=""></td>
    <td align="center"><img src="docs/images/sprite-otter-sleep.gif" height="48" alt=""></td>
    <td align="center"><img src="docs/images/sprite-martini-olive.gif" height="48" alt=""></td>
    <td align="center"><img src="docs/images/sprite-chili-pepper.gif" height="48" alt=""></td>
  </tr>
  <tr>
    <th align="left">Shibapawpaw</th>
    <td align="center"><img src="docs/images/sprite-shiba-run.gif" height="48" alt=""></td>
    <td align="center"><img src="docs/images/sprite-shiba-leash.gif" height="48" alt=""></td>
    <td align="center"><img src="docs/images/sprite-shiba-ask.gif" height="48" alt=""></td>
    <td align="center"><img src="docs/images/sprite-shiba-sleep.gif" height="48" alt=""></td>
    <td align="center"><img src="docs/images/sprite-shiba-horn.gif" height="48" alt=""></td>
    <td align="center"><img src="docs/images/sprite-shiba-droop.gif" height="48" alt=""></td>
  </tr>
</table>

In Zoo, a finished turn gets a drink of its own: **Dark** (the default) is a martini with bobbing
olives, and **Bright** is a pink lily swaying on its stem. Shibapawpaw always blows the trumpet.
The first-open banner pours a beer that sways and drains to the last drop. Up in the header, the
dachshund or the shiba chases an iced matcha by day and a beer from 4 pm to 9 am; Settings →
**Appearance** changes both hours. With three or more agents working, the shiba runs round the
drink. An empty Sessions tab or Inbox gets a carousel of horses, or of shibas.

<table align="center">
  <tr>
    <td align="center"><img src="docs/images/sprite-lily-bloom.gif" height="48" alt=""><br><sub>Finished, Bright (Zoo)</sub></td>
    <td align="center"><img src="docs/images/sprite-beer-drink.gif" height="48" alt=""><br><sub>First open</sub></td>
    <td align="center"><img src="docs/images/sprite-matcha-cup.png" height="48" alt=""><br><sub>Day</sub></td>
    <td align="center"><img src="docs/images/sprite-beer-mug.png" height="48" alt=""><br><sub>Evening</sub></td>
    <td align="center"><img src="docs/images/sprite-shiba-circle-matcha.gif" height="48" alt=""><br><sub>Three agents, day</sub></td>
    <td align="center"><img src="docs/images/sprite-shiba-circle-beer.gif" height="48" alt=""><br><sub>Three agents, evening</sub></td>
  </tr>
</table>

<p align="center">
  <img src="docs/images/sprite-shiba-carousel.gif" width="320" alt="Eight shibas, drawn in gray pixels, gallop round an oval."><br>
  <sub>Nothing to show, in Shibapawpaw. The app draws them as white dots.</sub>
</p>

Settings (<kbd>⌘</kbd><kbd>,</kbd> from the paw menu) has a sidebar with General, Appearance,
Agents and What's new. **Appearance** picks the theme, switches the avatars between **Pixel** and
**Dots** and Zoo's Finished mood between **Dark** and **Bright**, and picks the menu bar icon. In
Dots, the martini, the lily and the chili draw as a halftone. Reduce Motion keeps every avatar
still.

## Requirements

- Any Mac on macOS 26 or later (displays without a notch get a pill in the menu bar)
- Swift 6.2 (Xcode 26), only to build it yourself
- [Claude Code](https://docs.claude.com/en/docs/claude-code), Codex, or both, with the ShibaNotch
  hooks installed
- [`gh`](https://cli.github.com), logged in, for the PRs tab
- The `claude` or `codex` CLI, signed in, for the Chat tab
- `jq` for click-to-focus (it ships in `/usr/bin` since macOS 15)

## Install and update

### From a disk image

For Apple silicon Macs. On an Intel Mac, build it from source.

1. Download [`ShibaNotch.dmg`](https://github.com/thuhoangle/shiba-notch/releases/latest/download/ShibaNotch.dmg),
   open it and drag ShibaNotch to Applications.
2. Open ShibaNotch from Applications. It is not notarized by Apple, so macOS blocks the first
   open. Go to System Settings › Privacy & Security, click **Open Anyway**, and confirm.
3. Confetti bursts out of the notch, and a banner offers to connect Claude Code or Codex.

<p align="center">
  <img src="docs/images/banner-welcome.png" width="960" alt="The first-open banner under the notch, with pixel confetti flying out from both sides: a mug of beer, ShibaNotch is in your notch, Connect Claude Code or Codex, Not now and Connect.">
</p>

ShibaNotch looks for a new version once a day. When there is one, a banner offers it after every
other banner has had its turn. Click **Update**: it downloads the new version, checks its
signature, and restarts once your approvals, chats and simulator recordings are done. **Not now**
puts it off until the next daily check. Your settings and connected agents stay.

<p align="center">
  <img src="docs/images/banner-update.png" width="760" alt="A banner under the notch with the dachshund facing the text: ShibaNotch 0.2.0 is out. You have 0.1.0. It restarts when done. Not now and Update.">
</p>

Settings → **General** shows your version, checks on demand with **Check for Updates**, and turns
the daily check off. Turn on **Install updates automatically** to skip the banner: a new version
downloads on its own and restarts ShibaNotch under the same rule. Updates need ShibaNotch in an Applications folder. A copy from before
updates existed has to be replaced by hand once: quit it from the paw menu, drag the new one to
Applications and click **Replace**.

To make a disk image without releasing it, run `scripts/make-dmg.sh` (it needs
[`uv`](https://docs.astral.sh/uv/)) and send people `build/ShibaNotch.dmg`. It runs on the kind of
Mac that built it: one made on Apple silicon does not open on an Intel Mac.

### From source

```bash
scripts/install.sh
```

The script builds a release bundle, quits the running ShibaNotch, moves the old
`~/Applications/ShibaNotch.app` to the Trash, copies the new build in with `ditto` and opens it.
It prints the install path and the commit it came from (`-dirty` means uncommitted changes went
in). Run it again from any checkout to update.

After an update, Settings → **What's new** lists what each version brought, newest first, each line
with a link to its PR and, where one helps, a picture. A build from source can also show changes
that are **Not released yet**.

`~/Applications` needs no admin password, and Spotlight, Raycast and the Apps view index it.

### Connect your agents

Open Settings → **Agents** and click **Connect** next to Claude Code. It adds ShibaNotch's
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

To start ShibaNotch at login, open Settings → **General** and turn on **Open at login**. If the
status reads "Waiting for approval", click **Open Login Items Settings…** and allow it there. Turn
it on from the installed copy: macOS registers whichever bundle is running.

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
<summary><b>Uninstall</b></summary>

1. Click **Disconnect** for each agent in Settings → Agents, or later remove the
   `notch-hook.sh` entries from `~/.claude/settings.json` and `~/.codex/hooks.json` by hand.
2. Turn off **Open at login** in Settings → General, or remove ShibaNotch in System
   Settings › General › Login Items.
3. Quit ShibaNotch from the paw menu.
4. `trash ~/Applications/ShibaNotch.app`
5. Optional: `trash ~/.config/shiba-notch "$HOME/Library/Application Support/ShibaNotch"`

</details>

## Development

```bash
swift test
```

<details>
<summary><b>Stable code signing</b></summary>

Only if you build from source or release: the disk image is already signed.

`scripts/bundle-app.sh` signs with a keychain identity named `ShibaNotch Local` (override with
`SIGN_IDENTITY`). Without one it signs ad hoc, and macOS can forget the app's Automation grants and
**Open at login** after each build.

To create the identity once:

1. In Keychain Access, choose **Keychain Access › Certificate Assistant › Create a Certificate…**
2. Name it `ShibaNotch Local`, with Identity Type **Self-Signed Root** and Certificate Type
   **Code Signing**.
3. Run `scripts/install.sh`. If macOS asks whether `codesign` may use the key, click **Allow**.
   **Always Allow** skips the prompt on later builds, but then any program running as you can sign
   a swapped binary as ShibaNotch and keep its permissions.

The first signed build is a new signer, so grant Automation again when asked. On the Mac that
releases, restore a lost certificate from its backup: a new one with the same name is a different
signer.

</details>

<details>
<summary><b>Release a version</b></summary>

Updates use [Sparkle](https://sparkle-project.org) and a GitHub Release, so they cost nothing.
An installed copy takes an update only if it is signed with the update key or with the same
`ShibaNotch Local` certificate (see Stable code signing).

Once, on the Mac that releases:

1. Run `swift build`, then `.build/artifacts/sparkle/Sparkle/bin/generate_keys`. It keeps the
   private key in your login keychain and prints the public one.
2. Put the public key in `update_key` in `scripts/bundle-app.sh`.
3. Back up the private key: `generate_keys -x <file>` writes it out. Store that file and an export
   of the certificate somewhere safe, outside the repo. Anyone who has either can ship an update
   to every copy. If you lose one, the other can still sign a release that replaces it. If you
   lose both, everyone has to reinstall by hand.

For each release:

1. Raise the number in `VERSION`, give the same number to the `version: nil` release at the top of
   `Sources/NotchCore/Changelog.swift`, and merge that to `master`. `scripts/release.sh` stops if
   the two differ.
2. Run `scripts/release.sh`. It builds `build/release/ShibaNotch.dmg`, signed with the update key,
   and the feed `appcast.xml` that lists it, and publishes nothing.
3. Run `scripts/release.sh --publish` from an up-to-date `master`. It builds them again, asks you
   to type the version, then creates the GitHub Release. Installed copies offer it at their next
   daily check.

</details>

- `scripts/mock-hooks.sh single|queue|short|approval|diff|all` sends fake hook events to the
  running app, to check banners by eye.
- `scripts/readme-shots.sh` re-renders every image in `docs/images` from the real panel views,
  fed the made-up sessions in `Sources/ShibaNotch/StagedFixtures.swift`. It needs `ffmpeg` for the
  sprite GIFs and leaves a running ShibaNotch alone.
- `scripts/gen-dmg-background.py` draws the disk image's window, with the cast on the grass;
  `scripts/dmg-settings.py` places the icons on it.
- Sprites live as JSON in `design/sprites`; `scripts/gen-sprites.py` turns them into Swift. A
  sprite with a `halftone` map (palette key to dot size, 0 to 1) draws as a halftone in the Dots
  style instead of an outline.

## License

[MIT](LICENSE)
