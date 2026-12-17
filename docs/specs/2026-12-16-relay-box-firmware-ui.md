# Relay box firmware updates: UI design (draft for review)

Date: 2026-12-16. Revision 4, after Codex's reviews and the BattleMesh-side reviews
(`battlemesh2-review/relay-ui-spec-notes-{codex,claude}.md`). Status: draft. No code yet.
Firmware side: `2026-12-16-bm2-ota-host-requests.md` (handed to the BattleMesh devs).

## Scope

- Everything lives in the **relay box app** (`apps/cart_dash/lib/src/relay/`), reached from
  Settings › Devices › Relay box. Nothing in Home, the shell or global settings changes.
- No firmware section for a non-BattleMesh box, no box, or the sim box. The sim gets a
  scripted fake for tests only, clearly marked as simulated.
- **The box is the only record of the update server.** The pane reads the full feed URL
  back from the box, custom path included, and keeps only an unsaved draft while the owner
  edits. Nothing is stored in the relay store that could disagree with the box, and nothing
  is built into the app.
  - The owner's cart shows `192.168.1.199:8099` because its box reports that feed.
  - A box with no feed shows an empty field.

## Two modes

**Status only (today's firmware).** This is the mode until BM2 ships the asks.

- The pane shows what the box reports in JSON `ota status`: version, lifecycle, progress,
  bytes, error and release-key presence. Anything missing shows as "unknown".
- No Save, Check or Install buttons. On today's firmware, `ota auto <url>` and
  `ota auto now` can start an install later that the app can't see or cancel (see the BM2
  doc, "Problems with today's commands").
- A short note: "Updates from this screen need newer box firmware. The box may update
  itself when it joins Wi-Fi, if it's set up to."

**Full (firmware with offers and operations).** Only when the box reports the
firmware-update capability or contract revision. No mutating command is sent without it.

## Where it sits

- A **Firmware** section on the relay box page, between Driving and Diagnostics. One
  summary row, for example: `Firmware v29 · last checked today 19:22`, `v30 available`,
  `Updating 40%`, `v30 on trial`, `Outcome unknown, checking...`.
- Tapping it opens the **Firmware** sub-pane inside the relay app, with a back arrow.

## Firmware sub-pane (1280×720)

**Left column: "This box"**

- The running version, large (`v29`), and the build id.
- Lifecycle: `Kept`, `On trial`, `Rolled back to v29`, or `Unknown`.
- Board id, as the box reports it.
- Wi-Fi: the connected network and signal, or `Not connected`, with the saved network names
  when the box reports them.
- **Automatic updates (read-only):** on or off, the feed, the period, a hold, and the
  never-list. This explains an update the box started by itself.
- `Last checked` with its time and result. The pane never says "up to date" unless a check
  just said so.

**Right column: "Update" (Full mode only)**

- Server: host and port, and a `Save and turn on automatic updates` button (owner decision
  3). The pane reads the feed back from the box afterwards.
- The primary button changes with state:
  - `Check for update` → preview. The result shows the offered version, or the reason.
  - `Install v30`: shown only while the offer is valid, and only when parked (below).
  - `Cancel`: while the box says it can still cancel.
- Stage list for the running operation: `Connect Wi-Fi → Check → Download 40% (608 KB of
  1.5 MB) → Verify → Install → Restart → Back on v30 (on trial) → Kept`.
  - A marker on the list shows where cancel stops being possible, taken from the box's
    `abortable` flag, not from the stage name.
  - During the trial: "Don't switch the box off until it's kept." When the trial time is up
    but it isn't kept yet: "Awaiting confirmation".
- Result: from the box's operation result (below), never guessed.

## Rules

**Parked criterion.** Install needs the last 10 s covered by fresh, live controller speed
samples, all at 0 mph, with no gap longer than 2 s. A fresh moving reading always vetoes,
whatever the parking brake says. The brake on its own never establishes standstill.
Stale, simulated or future-dated samples don't count. At cold start, or after any gap, the
10 s window starts again. The owner's "unknown speed counts as parked" setting does not
apply. This is stricter than `MotionRule`, which allows up to 2 mph and debounces for 2 s.

The rest of this block is the **dispatch-only branch**, which the owner chose (decision 4).

- Parked is required **at dispatch**. Through the slot switch it is best effort: the app
  cancels if the cart moves, and the optional expiring authorisation narrows the gap but
  doesn't close it (see the BM2 doc).
- **Strict branch (commit too), if the owner picks it:** a recent authorisation can outlast
  motion or a disconnect by up to its length. BM2 must say what it can actually detect at
  the switch, and the doc must state the remaining gap. If BM2 can't meet the guarantee,
  Install stays unavailable in that mode. Questions 3 and 4 interact: in the strict
  host-managed mode the box's automatic installs can't be on. Feed-only save and turning
  automatic updates on stay separate protocol actions either way, and the tests cover
  whichever combination the owner picks.

- Cart Dash core rechecks this immediately before sending the install, not only when the
  button is drawn.
- If the box supports an expiring install authorisation, the app renews it only while
  parked. If the cart moves, speed goes stale or the head unit disconnects, renewals stop.
  The box refuses the switch only if the authorisation has expired when it checks; one
  that is still valid at that moment lets the switch go ahead. Tests cover both sides of
  expiry.
- If the cart starts moving during a download, the app sends Cancel (this reduces risk).
  After the point of no return it does nothing and lets the box finish.
- Check (preview) is allowed while moving; it installs nothing.

**Relays.**

- The app never turns an accessory off for an update, and it leaves lighting controls
  enabled. (BM2 parks the outputs off when it reboots.)
- If an output is on, the box refuses the manual install. The pane says
  "An output is on; turn it off to update" and names the accessories only when the output
  mask is fresh and the mapping is verified.
- Lighting automation, momentary pulses and the moving-lock reassert keep running as they
  do today (restore after an update restart: see below). Any of these can switch an output on and cause a refusal.
  That is acceptable.
- **What happens to the relays:** the box parks every relay off when it restarts, and the
  firmware doesn't turn them back on. Before Install the pane says: "Turn off
  relay-controlled accessories before updating. The box restarts with relays off. Check
  your accessories after it reconnects."
- **Restore after an update restart:** Cart Dash's opted-in restore
  (`accessory_service.dart:189-232`) could turn latching accessories back on from
  remembered state when the box reconnects. Draft: suppress that restore on the reconnect
  after an update or a rollback and offer the existing one-tap restore instead. The
  remembered state is likely stale. Names come from fresh readings only.
  - **Ordering:** `AccessoryService.onReady` reads the outputs and restores at once, so the
    decision can't wait for the firmware pane. Before the first restore write, the service
    asks the same bound node whether it just rebooted for an update: a stored request for
    that node, or the box's own record of an automatic update. If the answer is yes, or the
    outcome is missing, there are zero automatic restore writes.
  - This holds after an app restart and after a second reboot for a rollback.
  - An automatic update with no local request is detected the same way, from the box's
    record.
  - An ordinary reconnect keeps today's restore policy.
  - Test: remembered ON, physically OFF after an update → no automatic restore writes; the
    explicit one-tap restore offers only fresh, mapped latching channels.

**Status polling.** Polling `ota status` (every 5 s in status-only mode) shares the USB
console with relay commands. An in-flight poll can still delay the next relay command, so:
polls run at lower priority, at most one is outstanding, and a test measures relay-command
latency against a budget when a poll reply is slow or missing.

**Today's firmware and other hosts.** This app sends no legacy update requests. Today's
JSON status has no pending-request flag, so if another host (a laptop on the console) may
have queued an update, the pane says "An update may still be queued" unless the box
confirms otherwise, never "failed".

**Outcome after the restart.**

- Before sending install, the app writes the box's node id, the offer id, a new host request
  id and the target version, per box, in the relay store. It looks the operation up by that
  request id, so a lost reply or an app restart can't start a second install.
- After the box reconnects, the app asks the same node for `ota op <id>`. Only that
  answer settles the result. A re-enumerated port, a boot banner or an idle state proves
  nothing.
- **Outcome unknown** if:
  - a different node is plugged in;
  - the link was given up;
  - the box has no record of the operation;
  - the box doesn't answer in time.

  The pane says so and offers "Ask the box again". It doesn't offer a retry until the box
  answers.
- On trial, kept, `confirm pending retry` and rolled back are shown separately. A confirm
  error is not a rollback. "On trial" means eligible to
  confirm after the box's stated time, not a countdown promise.
- If Cart Dash restarts mid-update, it finds the stored operation for that box on start
  and resumes asking.
- There's no "never bricks" promise on screen.

**Notices.** The final result shows in the relay app (summary row and pane) and as a
short toast (owner decision 1). Home and the relay widget otherwise don't change.

## Code shape

- **Console guard.** `ConsoleGuard` prohibits `ota` and `wifi` everywhere today
  (`packages/cart_core/lib/src/relay/console_guard.dart:90`). A dedicated firmware path allows
  only the approved typed operations: status, offer, install by offer id, cancel by
  operation id, op result, feed set. Every other port keeps its prohibitions. Arguments are
  typed and validated: board id, host, port, URL length (BM2's 127 characters) and command
  length. The reconnect line-kill length invariant is kept.
- **Session.** Uses the existing command queue and event demultiplexer
  (`mesh_node_session.dart:277,415`). Install expects a quick acceptance reply with the
  operation id, then events or status snapshots. The normal command deadline never covers
  a download, so it can't trigger a reprovision mid-update.
- **Port.** One optional `BoxFirmwarePort` in `packages/cart_core/lib/src/relay/ports.dart`,
  exposed through `BoxAdminScope`. It has:
  - `state` and `changes`;
  - `capabilities` (status-only or full, and the firmware level);
  - `preview()` → a quick acknowledgement, then an `Offer` or a typed refusal through
    `changes`; it never holds the command queue while the box waits for Wi-Fi;
  - `install(Offer)` → `Operation`;
  - `cancel(Operation)` → cancelled, too late or unknown;
  - `resultByRequest(hostRequestId)`: looks up the operation by the request id saved
    before sending, so a lost install reply or an app restart still finds it. Session
    restore calls it for any stored request;
  - `previewResult(previewId)`: fetches a preview result whose event was missed;
  - `setFeed(host, port)`.

  It is `null` when the box can't do any of this. Lifecycle state lives in the bound
  session/service, so changing panes doesn't lose it.
- **Parsing.** A `BoxFirmware` model and parsers in `packages/cart_mesh`, tested against
  recorded transcripts from the real box once BM2 ships.
- **UI.** `apps/cart_dash/lib/src/relay/firmware/`: the summary row, the pane and the
  plain-language messages.

## Plain-language messages

| Box says | Screen says |
|---|---|
| up to date | You're on the newest version the server has (v29). |
| refused: another board | The server has firmware for a different box. |
| refused: no release key | This box can't accept network updates until its release key is set up. |
| refused: failed before | v30 failed on this box before. Publish a newer version, or update by cable. |
| refused: output on | An output is on; turn it off to update. |
| refused: offer expired / feed changed | The offer changed; check again. |
| WIFI_FAILED | The box couldn't join Wi-Fi. |
| HTTP_CONNECT_FAILED | Couldn't reach the server at <host>:<port>. |
| HASH_MISMATCH / SIG_INVALID / INVALID_FOOTER | The file on the server is damaged or unsigned; nothing was installed. |
| rolled back | v30 didn't start cleanly; the box went back to v29. |
| outcome unknown | The box hasn't said how the update went. |

## Tests

- **Status-only mode** against a recorded JSON `ota status` from the real box.
- **Full mode** with a scripted fake:
  - preview, install, restart and `ota op` → kept;
  - refusals: output on, expired offer, wrong board;
  - cancel while queued, cancel too late;
  - a missed banner;
  - a second box plugged in after the restart → unknown;
  - the box reports a rollback after its reboot → rolled back;
  - a confirm error → confirm pending retry (not rolled back);
  - authorisation still valid at the switch → it switches; expired → refused;
  - power loss mid-download;
  - Cart Dash restarted mid-update.
- **Motion:**
  - moving at install → button disabled;
  - starts moving during the download → cancel sent;
  - stale speed → no install.
- **Guard:** every other port still refuses `ota` and `wifi`.
- **Queue:** an offline preview while a relay command is sent → the relay command is
  answered on time.
- **Lost reply:** USB drops after the install is accepted, before any reply, then the app
  restarts → it finds the same operation by request id and starts nothing new.
- **Confirm error** → `confirm pending retry`, not rolled back.

## Owner decisions (2026-12-16)

1. **Result notice:** a short toast when the update finishes, for example "Relay box
   updated to v30" or "Relay box update failed: <reason>". Nothing else on Home changes.
2. **Parked rule:** as written above: 10 s of fresh 0 mph from the controller, the brake
   alone not enough, the "unknown speed counts as parked" setting ignored. A GPS-only cart
   can check but not install.
3. **Saving the server turns on automatic installs.** Save sends the feed and enables
   automatic updates in one step. The button says "Save and turn on automatic updates".
4. **"Never while moving" covers starting an install only** (the dispatch-only branch). The
   owner's reasoning: a failed or interrupted update falls back to the running firmware.
   The strict host-managed branch is not built.
   - What remains: an automatic or retried install could restart the box while driving.
     The box defers any install while a relay coil is energised, so accessories that are
     on aren't cut. A restart with every relay already off changes nothing physical. The
     residual case is an accessory switched on during the few seconds of the switch.
