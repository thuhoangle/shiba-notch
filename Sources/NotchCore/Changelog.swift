import Foundation

/// What changed in ShibaNotch that a user can see, newest day first. Settings → What's new shows
/// it. A PR that changes the app adds its line to the top day, or a new day above it.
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

    public struct Day: Equatable, Sendable {
        /// `yyyy-MM-dd`, the day the PRs merged.
        public let isoDate: String
        public let entries: [Entry]

        public var date: Date? {
            try? Date(isoDate, strategy: Date.ISO8601FormatStyle(timeZone: .current)
                .year().month().day().dateSeparator(.dash))
        }
    }

    public static let repository = URL(string: "https://github.com/thuhoangle/shiba-notch")!

    public static func pullRequestURL(_ number: Int) -> URL {
        repository.appendingPathComponent("pull/\(number)")
    }

    public static let days: [Day] = [
        Day(isoDate: "2026-12-19", entries: [
            Entry("A new Shelf tab collects files from any folder. Drag files onto the notch to "
                + "add them, preview, rename, sort or remove them there, then drag them all out "
                + "into any app at once. While files wait, the notch shows a tray.", pullRequest: 47),
            Entry("Draft pull requests fold under their header. Click Draft to show them; "
                + "the panel remembers your choice.", pullRequest: 46,
                  media: .screenshot("panel-prs.png")),
        ]),
        Day(isoDate: "2026-12-18", entries: [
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
        ]),
        Day(isoDate: "2026-12-17", entries: [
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
