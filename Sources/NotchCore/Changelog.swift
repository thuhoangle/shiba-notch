import Foundation

/// What changed in ShibaNotch that a user can see, newest version first. Settings → What's new
/// shows it. A PR that changes the app adds its line at the top of the `version: nil` release, or
/// adds that release above the others. The PR that raises `VERSION` fills in the number.
public enum Changelog {
    /// A picture under an entry. `screenshot` names a file in `docs/images`, which
    /// `scripts/bundle-app.sh` copies into the app's `Resources/WhatsNew`.
    public enum Media: Equatable, Sendable {
        case sprite(PixelSprite)
        case screenshot(String)
    }

    public struct Entry: Equatable, Sendable {
        public let text: String
        public let pullRequest: Int?
        public let media: Media?

        public init(_ text: String, pullRequest: Int? = nil, media: Media? = nil) {
            self.text = text
            self.pullRequest = pullRequest
            self.media = media
        }
    }

    public struct Release: Equatable, Sendable {
        /// `nil` until the release gets its number; `scripts/release.sh` refuses to build then.
        public let version: String?
        public let entries: [Entry]
    }

    public static let repository = URL(string: "https://github.com/thuhoangle/shiba-notch")!

    public static func pullRequestURL(_ number: Int) -> URL {
        repository.appendingPathComponent("pull/\(number)")
    }

    public static let releases: [Release] = [
        Release(version: "0.6.2", entries: [
            Entry("Storage's safe-to-reclaim total no longer counts the pnpm store and Homebrew "
                + "cache: their tools keep what projects still use, so those tiles now read "
                + "\"Cleaned by pnpm\" or \"Cleaned by brew\" instead.",
                  pullRequest: 85, media: .screenshot("panel-cleaner.png")),
            Entry("Storage no longer shows an error when ~/hconfig/repos.conf is missing; it "
                + "notes that there are no worktrees to scan and still lists the caches.",
                  pullRequest: 86),
            Entry("Before / After shows only the latest turn's images, leaves out pages that "
                  + "did not change or are JSON, and its right arrow goes to the next turn.",
                  pullRequest: 84),
        ]),
        Release(version: "0.6.1", entries: [
            Entry("PRs in Settings → Features has the same icon as the PRs tab.",
                  pullRequest: 82),
            Entry("Clear all sits under the Inbox list, so the cards start right below the tabs.",
                  pullRequest: 81, media: .screenshot("panel-inbox.png")),
        ]),
        Release(version: "0.6.0", entries: [
            Entry("Inbox has Clear all, which closes every card but the approvals and questions.",
                  pullRequest: 79, media: .screenshot("panel-inbox.png")),
            Entry("Settings → General can install updates automatically. ShibaNotch still "
                + "restarts only after your approvals, chats and recordings are done.",
                  pullRequest: 76),
            Entry("Drag a window to the notch and drop it on a layout: halves, full screen, "
                + "quarters, thirds or focus. Turn Snap zones on in Settings → Features; it "
                + "needs Accessibility access.",
                  pullRequest: 77, media: .screenshot("panel-snap-zones.png")),
            Entry("Drop images on the notch to convert, resize, compress, remove the background, "
                + "copy their text or make a PDF. The result is saved next to the original. Images "
                + "on a shelf get the same actions from the wand in its footer.",
                  media: .screenshot("panel-file-actions.png")),
            Entry("Settings → Features hides the tabs and drag actions you don't use. Inbox and "
                + "Sessions always stay."),
            Entry("Settings → General → Display picks which display the notch lives on, or "
                + "puts it on all of them. An external display shows it as a pill in the menu "
                + "bar.",
                  pullRequest: 75),
        ]),
        Release(version: "0.5.0", entries: [
            Entry("Sessions lists every running Claude Code session, even one opened before "
                + "ShibaNotch. Those that need you or are working come first, and ones idle for "
                + "over 30 minutes move to the bottom instead of disappearing.",
                  pullRequest: 72, media: .screenshot("panel-agents.png")),
        ]),
        Release(version: "0.4.0", entries: [
            Entry("Cleaner now sizes simulator caches, iOS DeviceSupport and the CocoaPods, "
                + "Gradle, npm and Yarn caches. DeviceSupport and Gradle stay out of Clean all, "
                + "since they take a while to come back.",
                  pullRequest: 68, media: .screenshot("panel-cleaner.png")),
            Entry("The collapsed notch no longer shows a tray for files on your shelves, so you "
                + "can keep them there. The Shelf tab still counts them.", pullRequest: 67),
            Entry("Pick who plays the avatars in Settings → Appearance: Zoo keeps the animals, "
                + "Shibapawpaw is one shiba in every role, down to the header and the empty "
                + "tabs. In both, the collapsed notch now shows failing CI until you open the "
                + "Inbox, and a new avatar there moves for a moment before it holds still.",
                  pullRequest: 65, media: .sprite(.shibaLeash)),
        ]),
        Release(version: "0.3.0", entries: [
            Entry("See your plan limits before you hit them. From 70% used, a ring around the "
                + "notch's avatar fills up; the Sessions tab lists Claude's and Codex's 5-hour "
                + "and weekly limits and the tokens each session used; a banner warns at 90% and "
                + "at the limit. Settings → General turns the ring off.",
                  pullRequest: 61, media: .screenshot("banner-limit.png")),
            Entry("When your saved shelves can't be read or set aside, the Shelf tab says that "
                + "changes won't be saved until the app restarts.", pullRequest: 58),
        ]),
        Release(version: "0.2.0", entries: [
            Entry("Send to puts the files on a shelf into a new chat, an open chat or a running "
                + "session's reply, ready for you to type and send. It is in the shelf's footer "
                + "and in a row's right-click menu.",
                  pullRequest: 54, media: .screenshot("panel-shelf.png")),
            Entry("What's new groups these changes by version, so after an update you see what it "
                + "brought.", pullRequest: 55),
        ]),
        Release(version: "0.1.0", entries: [
            Entry("Share, AirDrop or zip the files on a shelf from its footer, or move and copy "
                + "them to a folder from the … menu. Right-click a row for the same actions. A "
                + "move offers Undo, and nothing is ever overwritten.",
                  pullRequest: 51, media: .screenshot("panel-shelf.png")),
            Entry("ShibaNotch updates itself: a banner offers each new version, and one click "
                + "downloads it and restarts. Settings → General checks on demand. The first-open "
                + "banner now has a beer that drains to the last drop.",
                  pullRequest: 52, media: .screenshot("banner-update.png")),
            Entry("The first time you open ShibaNotch, confetti bursts out of the notch and a "
                + "banner offers to connect Claude Code or Codex.",
                  pullRequest: 50, media: .screenshot("banner-welcome.png")),
            Entry("Keep several shelves. Switch, rename and pin them from the chips, drag rows "
                + "between them, drop files on a new one, or make one from the clipboard. "
                + "Shelves you don't pin clear themselves after 24 hours; Settings changes that.",
                  pullRequest: 49, media: .screenshot("panel-shelf.png")),
            Entry("Settings has a sidebar with General, Appearance, Agents and What's new. "
                + "Avatars, the menu bar icon and the header drink moved to Appearance, and "
                + "agent files moved to Agents.", pullRequest: 48),
            Entry("A new Shelf tab collects files from any folder. Drag files onto the notch to "
                + "add them, preview, rename, sort or remove them there, then drag them all out "
                + "into any app at once. While files wait, the notch shows a tray.", pullRequest: 47,
                  media: .screenshot("panel-shelf.png")),
            Entry("Draft pull requests fold under their header. Click Draft to show them; "
                + "the panel remembers your choice.", pullRequest: 46,
                  media: .screenshot("panel-prs.png")),
            Entry("The PR icon key stays pinned at the bottom of the panel, so you see it "
                + "without scrolling to the end of a long list.", pullRequest: 44,
                  media: .screenshot("panel-prs.png")),
            Entry("Each PR shows one icon for what's next: a green check when it can merge now, "
                + "a green branch when CI passed but it still waits on review, a red branch for "
                + "failing CI or a conflict, a clock while CI runs, and a gray branch for drafts. "
                + "A key under the list names each icon.",
                  pullRequest: 43, media: .screenshot("panel-prs.png")),
            Entry("Pull requests you approved leave Need my review, a dismissed approval brings "
                + "the PR back, and a refresh button next to the tabs reloads the list.",
                  pullRequest: 41, media: .screenshot("panel-prs.png")),
            Entry("Failing CI cards in Inbox have a close button; a closed card comes back "
                + "only when you push a new commit.", pullRequest: 39,
                  media: .screenshot("panel-inbox.png")),
            Entry("Quitting Simulator with devices still booted brings up a banner that offers "
                + "to shut them down.", pullRequest: 38,
                  media: .screenshot("banner-simulator-shutdown.png")),
            Entry("Codex sessions show in Sessions with a Codex tag, and their approvals "
                + "come to the notch. Connect Codex in Settings → Agents. The approval banner "
                + "now keeps its whole question when the project name is long.", pullRequest: 36,
                  media: .screenshot("panel-agents.png")),
            Entry("The Simulator tab mirrors the running iOS Simulator, with a device picker, "
                + "deep links, your apps, and pause, screenshot, record, dark mode and 9:41.",
                  pullRequest: 37, media: .screenshot("panel-simulator.png")),
            Entry("A chat moved to Claude Desktop locks in the notch, with buttons to open it "
                + "there or in Terminal; chats Desktop already resumed lock too.",
                  pullRequest: 33),
            Entry("Settings has a What's new tab listing these changes, with pictures.",
                  pullRequest: 34),
            Entry("Inbox cards for failing CI show a pixel chili, and tab counts fit their "
                + "text.", pullRequest: 32, media: .sprite(.chiliPepper)),
            Entry("The Agents tab is now Sessions; approvals and the PR badge take less "
                + "room.", pullRequest: 29,
                  media: .screenshot("panel-agents.png")),
            Entry("Open a notch chat in Claude Desktop; buttons show hover hints.",
                  pullRequest: 28),
            Entry("Displays without a notch get a pill in the menu bar instead of a drawn "
                + "notch.", pullRequest: 27),
            Entry("A new app icon, and a choice of menu bar icon in Settings.", pullRequest: 23),
            Entry("The Chat tab has Chat, Ask and Code modes and a project picker.",
                  pullRequest: 22, media: .screenshot("panel-chat-code.png")),
            Entry("Turns with no Before/After captures no longer show an empty row.",
                  pullRequest: 21),
            Entry("Finished sessions get a martini or a lily, and the header pours a beer "
                + "after 4 pm.", pullRequest: 18, media: .sprite(.martiniOlive)),
            Entry("Deny an approval with a note, type an answer to a question, and attach "
                + "images to a reply.", pullRequest: 17,
                  media: .screenshot("banner-approval.png")),
            Entry("Attach images, PDFs and text files to a chat message.", pullRequest: 16),
            Entry("Settings → Agents connects and disconnects the Claude Code hooks.",
                  pullRequest: 15),
            Entry("The Chat tab: quick questions to Claude or Codex.", pullRequest: 14,
                  media: .screenshot("panel-chat.png")),
            Entry("Before/After captures of a session's local page.", pullRequest: 10),
            Entry("Sessions show their title instead of the folder name.", pullRequest: 9),
            Entry("A Changes view for each turn's diff, and Clean worktree for merged "
                + "sessions.", pullRequest: 6),
            Entry("First version: approvals, session status and open PRs in the notch.",
                  media: .screenshot("panel-inbox.png")),
        ]),
    ]
}
