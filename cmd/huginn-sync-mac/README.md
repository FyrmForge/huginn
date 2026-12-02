# huginn-sync-mac

One-way push of all Calendar.app calendars (local, iCloud, Google, ...) to huginn,
merged into one huginn calendar. Title and description are built from templates.

1. In huginn: Settings → Devices → create an app password.
2. Build (needs Xcode Command Line Tools):
   ```
   swiftc -O sync.swift -o huginn-sync \
     -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
   sudo cp huginn-sync /usr/local/bin/
   ```
3. Run once from Terminal to grant calendar access (macOS prompts once):
   ```
   HUGINN_URL=https://huginn.example.com HUGINN_TOKEN=... huginn-sync
   ```
4. Schedule every 15 min: edit URL/token in `com.fyrmforge.huginn-sync.plist`, then
   ```
   cp com.fyrmforge.huginn-sync.plist ~/Library/LaunchAgents/
   launchctl load ~/Library/LaunchAgents/com.fyrmforge.huginn-sync.plist
   ```
   Log: `/tmp/huginn-sync.log`.

Window: 1 day back, 14 days ahead; keep it small, the whole window goes up in one request (`HUGINN_PAST_DAYS` / `HUGINN_FUTURE_DAYS`).
Optional env vars:
- `HUGINN_TARGET`: name of the huginn calendar (default `Mac`).
- `HUGINN_TITLE`: event title template (default `{cal}: {title}`).
- `HUGINN_DESC`: description template (default `{description}\n\n---\nFrom: {cal} ({account})`); a literal `\n` becomes a newline, the result is trimmed.
- Placeholders: `{cal}` calendar name, `{account}` account name, `{title}`, `{description}`, `{location}`, `{organizer}`, `{url}`.

The synced calendar shows up in huginn read-only; events removed on the Mac are removed on huginn.
Events older than the window are kept on huginn, not pruned.

Don't add huginn as a CalDAV account on the Mac running the sync: it would push
huginn's calendars (including its own mirrors) back up and calendars multiply.
Other devices can use huginn over CalDAV and will see the Mac calendars.
