# huginn-sync-mac

One-way push of all Calendar.app calendars (local, iCloud, Google, ...) to huginn,
merged into one existing huginn calendar. Like a CalDAV client, the agent lists
your huginn calendars, picks the one named `HUGINN_TARGET` and writes into it by ID.
It never creates a calendar. Title and description are built from templates.

1. In huginn: create the target calendar, then Settings → Devices → create an app password.
2. Build and install (needs Xcode Command Line Tools), from the repo root:
   `make mac-install` (installs to `~/.local/bin`, no sudo)
3. Run once from Terminal to grant calendar access (macOS prompts once):
   ```
   HUGINN_URL=https://huginn.example.com HUGINN_TOKEN=... ~/.local/bin/huginn-sync
   ```
4. Schedule every 15 min: `make mac-launch`. The first run copies the plist to
   `~/Library/LaunchAgents/`; set URL/token/target there and run it again. Rerun
   after any change to rebuild and reload. Log: `/tmp/huginn-sync.log`.

Window: 1 day back, 14 days ahead; keep it small, the whole window goes up in one request (`HUGINN_PAST_DAYS` / `HUGINN_FUTURE_DAYS`).
Optional env vars:
- `HUGINN_TARGET`: name of an existing huginn calendar you can edit (default `Mac`). Must match exactly one.
- `HUGINN_CALENDARS`: comma-separated Calendar.app calendar names to sync, e.g. `me@uw.co.uk,me@yld.com` (default all). Unknown names print a warning. Events from calendars you drop are removed from huginn on the next sync.
- `HUGINN_SKIP`: comma-separated title fragments, e.g. `Mobile Engineering Room,Lunch`; events whose title contains one (case-insensitive) are not synced and get removed from huginn on the next sync.
- `HUGINN_TITLE`: event title template (default `{org}: {title}`).
- `HUGINN_DESC`: description template (default `{description}\n\n---\nFrom: {cal} ({account})`); a literal `\n` becomes a newline, the result is trimmed.
- Placeholders: `{cal}` calendar name, `{org}` email domain of the calendar name (`me@uw.co.uk` gives `uw`, other names stay as is), `{account}` account name, `{title}`, `{description}`, `{location}`, `{organizer}`, `{url}`.

Synced events are read-only in huginn; events removed on the Mac are removed on huginn.
Your own events in the target calendar are never touched.
Events older than the window are kept on huginn, not pruned.

Don't add huginn as a CalDAV account on the Mac running the sync: it would push
huginn's calendars back up into the target and events get duplicated.
Other devices can use huginn over CalDAV and will see the synced events.
