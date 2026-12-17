# Claude Code hooks for ShibaNotch

`notch-hook.sh` forwards each hook payload to the app over
`~/Library/Application Support/ShibaNotch/notch.sock`.

- `notch-hook.sh event` posts status updates (prompt sent, tool running, notification, stop,
  session end). It gives up after 1 second, prints nothing and always exits 0, so a closed app
  never slows a session down.
- `notch-hook.sh approval` posts a permission request and prints the notch's answer. If the app
  is not running, times out or errors, it prints `{}` and Claude Code shows its own terminal
  prompt as usual. If nobody clicks in the notch within `approvalWindowSeconds` (default 30,
  set in `~/.config/shiba-notch/config.json`), the app answers `{}` the same way.
- `StopFailure` with matcher `rate_limit` makes the Usage section re-read the transcripts at
  once, so "Limit reached · resets HH:MM" shows without waiting for the 5-minute refresh. It
  also marks the session idle, since the turn has ended, and sets the session's
  `limitReached` with what it was doing when it stopped.
- Both modes add a `focus` object to the payload with `host_session_id`, `entrypoint`,
  `term_program` and `tmux_pane`, read from `CLAUDE_CODE_HOST_SESSION_ID`,
  `CLAUDE_CODE_ENTRYPOINT`, `TERM_PROGRAM` and `TMUX_PANE`; unset ones are left out. Clicking a
  session row uses it to switch the Claude desktop app to that session, or to switch the tmux
  pane, or to bring the terminal forward. The merge uses `jq`, then `python3`; with neither the
  payload is posted unchanged and click-to-focus falls back to activating Claude. On a Mac
  without the Command Line Tools, `/usr/bin/python3` is a stub that offers to install them, so
  keep `jq` (shipped in `/usr/bin` since macOS 15) on PATH.
- The app treats end-of-input on an approval connection as the hook having gone away and answers
  `{}` at once. A custom client must keep its write side open until the reply arrives; curl does.

## Install

Merge this into `~/.claude/settings.json`, replacing
`/path/to/shiba-notch` with the clone's path:

```json
{
  "hooks": {
    "PermissionRequest": [
      {
        "matcher": "",
        "hooks": [
          { "type": "command", "command": "/path/to/shiba-notch/hooks/notch-hook.sh approval", "timeout": 130 }
        ]
      }
    ],
    "UserPromptSubmit": [
      { "matcher": "", "hooks": [{ "type": "command", "command": "/path/to/shiba-notch/hooks/notch-hook.sh event", "timeout": 5 }] }
    ],
    "PreToolUse": [
      { "matcher": "", "hooks": [{ "type": "command", "command": "/path/to/shiba-notch/hooks/notch-hook.sh event", "timeout": 5 }] }
    ],
    "Notification": [
      { "matcher": "", "hooks": [{ "type": "command", "command": "/path/to/shiba-notch/hooks/notch-hook.sh event", "timeout": 5 }] }
    ],
    "Stop": [
      { "matcher": "", "hooks": [{ "type": "command", "command": "/path/to/shiba-notch/hooks/notch-hook.sh event", "timeout": 5 }] }
    ],
    "StopFailure": [
      { "matcher": "rate_limit", "hooks": [{ "type": "command", "command": "/path/to/shiba-notch/hooks/notch-hook.sh event", "timeout": 5 }] }
    ],
    "SessionEnd": [
      { "matcher": "", "hooks": [{ "type": "command", "command": "/path/to/shiba-notch/hooks/notch-hook.sh event", "timeout": 5 }] }
    ]
  }
}
```

The approval `timeout` (130 s) is longer than the script's own `curl --max-time 120`, so the
script always gets to print `{}` before Claude Code kills it.

## Plan limits from the status line

Claude Code passes the 5-hour and weekly limit (`rate_limits.five_hour` / `.seven_day`, Pro,
Max and Ultra plans, after the session's first response) only to the statusLine command. This
covers CLI use without the desktop app, whose `plan-usage-history.json` the Usage section
reads otherwise: when the statusLine report is newer than the plan file, the Usage tab's plan
bars use it. `statusline-tee.sh` posts that JSON to `POST /statusline` on the notch socket
in the background (1 second cap, output discarded), then runs the original statusLine command
with the same stdin, so the status line looks exactly as before. With the app closed nothing
changes.

Put the tee in front of the existing command in `~/.claude/settings.json`. If the current
setting is

```json
{ "statusLine": { "type": "command", "command": "~/.claude/statusline.sh" } }
```

it becomes

```json
{ "statusLine": { "type": "command", "command": "/path/to/shiba-notch/hooks/statusline-tee.sh ~/.claude/statusline.sh" } }
```

Arguments after the script name are the original command and its arguments. An inline command
with pipes or quotes goes through a shell: `statusline-tee.sh bash -c '<original command>'`.
With no statusLine before, use the tee alone; it prints nothing.

## Why the app does not install these itself

shiba's `~/.claude/settings.json` is a symlink into the dotfiles repo. A program that rewrites
it would either replace the symlink with a plain file or leave an unreviewed change in the
dotfiles repo. The hooks block and the statusLine line stay a manual, reviewed edit.
