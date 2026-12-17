# Updating a relay box's firmware from the host app over USB (request to BattleMesh)

Date: 2026-12-16. From the Cart Dash project, for the BattleMesh 2 developers.
Revision 4, after reviews against battlemesh2 at 4be0d15 and 35c40ba (BM2 side reviews in
`battlemesh2-review/relay-ui-spec-notes-{codex,claude}.md`). Source references are to those
checkouts. The firmware installed on the owner's box and its real USB transcripts are not
yet confirmed.

This lists what Cart Dash needs from the BM2 USB console so a cart owner can update the
relay box's firmware from the dash screen. Nothing here asks BM2 to know about Cart Dash.
Any host on the USB console should be able to use the same commands. BM2 decides the
names and formats; the ones below are suggestions.

## Background

- The relay box is a BM2 node (`waveshare_s3_relay_6ch`) on the head unit's USB port
  (CDC, `CliSource::LOCAL_SERIAL`). Cart Dash holds that port all the time.
- Automatic updates work today: `ota auto <manifest-url>`, a signed image on a LAN server,
  and a check after boot and on Wi-Fi connect.
- On 2026-12-16 the owner published v30, but the box was off Wi-Fi and never checked.
  Turning the key off and on did not restart it, because the head unit keeps USB power up.
  Why it stayed off Wi-Fi is not established: boot auto-connect exists
  (platform/esp32s3/platform.cpp:1037-1058) and a bare `wifi connect` tries the saved
  networks.
- **Relays across a restart:** every boot parks the declared relays off
  (init/AppInit.cpp:1103-1118), and the firmware does not restore them. The apply gate
  checks and reserves low outputs through the reboot (OtaAutoUpdater.cpp:106-132,
  OtaManager.cpp:980-1008), and an unreadable pin can block the apply.

## Problems with today's commands, for a host

1. **Configuring can install.** Saving a URL enables the scheduler and can schedule a
   check at once (features/ota/OtaAutoUpdater.cpp:218). A Wi-Fi connect edge also
   schedules one (features/ota/OtaAuto.cpp:290). An eligible check installs straight away
   (OtaAutoUpdater.cpp:396). A host cannot save a server address, or bring Wi-Fi up to look,
   without possibly starting an install.
2. **`ota auto now` waits silently.** It queues a request, acknowledges once
   (cli/commands/OtaCommand.h:361) and waits for Wi-Fi with no timeout and no output. The
   request stays queued (OtaAuto.cpp:290), so it can install later, after the host gave up
   or the cart started moving. `ota abort` stops manager work but does not clear that
   queued request (OtaCommand.h:540). The hold (`ota auto hold`) is lost on reset.
4. **Cancel and deferral look the same.** A user abort and an apply deferral both end as
   `ABORT_REQUESTED`, which is retried after 5 minutes (OtaAuto.cpp:246-257,
   OtaAutoUpdater.cpp:451-455). APPLYING is published before the locked commit decision
   (OtaManager.cpp:961-1008), so the stage name alone can't say whether cancel is still
   possible.
3. **Outcomes are not durable.** After the reboot, a host sees a re-enumerated USB port, a
   banner and an idle state. None of these says what happened to the request it made.

## User stories

1. **See the firmware**: the version number (29, 30, ...), whether the build is on trial,
   kept or rolled back, the update server, and the box's own automatic-update policy.
2. **Set the update server from the dash** (host and port) without that starting an update.
3. **Check for an update** and see what is offered, without installing.
4. **Install the offered version** and watch each stage through to "kept".
5. **See why it didn't install**, in plain words.
6. **Cancel** an update that hasn't reached the point of no return.
7. **Know the real outcome** after the box restarts, even if the dash missed messages, a
   different box was plugged in, or the dash was restarted mid-update.

## Asks

### A. Configuration is separate from installing

- **Endpoint, automatic policy and manual offers are three separate things.** Saving an
  endpoint, or bringing Wi-Fi up for a preview, must never authorise an install.
- A command to save the endpoint only (for example `ota feed set <url>`), separate from
  turning the automatic schedule on or off (`ota auto on|off`).
- When an automatic feed already exists, a status field says what a change would do. A
  custom path is kept unless the host replaces it explicitly.
- A feed generation number that changes whenever the feed changes.
- The full feed URL (including a custom path) is read back from the box. The host keeps
  only an unsaved draft and no copy of its own.
- **Owner decision (Cart Dash side):** saving a server address also turns on automatic
  installs. A separate feed-only save is still useful for other hosts, but Cart Dash uses
  "save and enable".

Already there, no ask:
- Board id: `board` in JSON mode gives `board.id` (BoardDescriptor.cpp:158-162,
  BoardCommand.h:54), which is the manifest `board` string. `version` JSON gives buildId and
  buildDate. The product version and the OTA release number are different things.
- Wi-Fi: `wifi status` gives savedNetworks and the connected network details; `wifi list`
  gives saved names with priority and autoConnect while offline (WiFiCommand.h:157-185,
  392-406). `wifi connect` acknowledges the start and tries to save on success, but the
  save can fail (WiFiManager.cpp:899,951-958), so the host reads the list back.

### B. Offers and operations

- **Preview** (for example `ota offer`): brings Wi-Fi up with the saved networks (with a
  timeout), fetches the manifest, and returns an **offer** without installing:
  `offer id, node id, board, feed generation, offered version, image sha256, running version,
  verdict (install | up to date | refused: ... | deferred: ...), expires at`.
  The offer expires after a short time. It is provisional until the image is verified.
- **A preview must never arm an install**, including through the Wi-Fi connect edge it
  causes. It shares fetch, parsing and `autoVerdict` with the automatic path.
- **The install path:** keep `OtaAutoUpdater::install` → `startAutoUpdate` with NETWORK_WEB,
  the apply gate, the output reservation and the lifecycle as they are, not the manual
  `ota start`. For the new flow, require matching board metadata (the manifest `board`
  field is optional today, OtaAuto.cpp:225). The signed footer's version overrides the
  manifest's (OtaManager.cpp:913-931), so check it against the accepted offer before commit
  and refuse on mismatch.
- **Preview replies at once.** It acknowledges with a preview id and runs in the
  background; the host queries the result (`ota offer <preview id>`) or gets an event. It
  must never hold the console busy while it waits for Wi-Fi or the server, so relay
  commands keep working.
- **Install** (for example `ota install <offer id> <host request id>`): consumes that exact
  offer once. A changed feed or manifest, a different node or an expired offer is refused;
  the host must preview again. The host writes its request id down before sending. BM2
  ties it to the operation atomically before starting anything, so repeating the same
  request returns the same operation and never starts a second one. The reply is a quick
  acceptance, then progress (D); the host's normal command deadline never covers the
  download.
- **Arbitration:** say what happens when a manual install meets an automatic job, a boot
  check or a retry already running or queued. The host needs a refusal it can show, not a
  silent merge.
- **Relays and hold:** if an output is energised, or the host holds, the manual install is
  **refused** (and needs a new operator action), not deferred and silently resumed later.
  Automatic updates keep their own retry rules.
- **Recheck at the switch:** just before switching slots, BM2 rechecks outputs (including
  one switched on mid-download), the hold and any host authorisation, and drops the
  install if any fails.
- **Not needed by Cart Dash now (owner chose starting-only); kept for other hosts. Optional, a negotiated capability:** an install authorisation from the host that expires after a
  short time (for example 60 s). If the node has not committed to the new slot by then,
  it drops the install. The host renews it only while the cart is parked. This bounds, but
  does not close, the gap: the authorisation can still be valid for up to its length after
  the cart moves or USB drops. Cancel is best effort.
- **Cancel** (for example `ota cancel <operation id>`): works on queued and running
  operations, and answers `cancelled`, `too late`, `already ended` or `unknown operation`.
  It also clears a queued manual request. A user cancel is a final outcome, separate from
  a deferral: the cancelled request is never retried. Future automatic checks are separate
  and named as such. Each operation reports an `abortable` flag, so the host shows where
  cancel stops being possible instead of guessing from the stage.
- **Owner decision (Cart Dash side): "never while moving" covers starting an install
  only.** Cart Dash checks parked before it sends install. It doesn't need a host-managed
  mode or a parked authorisation at the final apply gate. The existing output-energised
  deferral at the apply gate stays essential, because automatic installs remain on.

### C. Status in JSON

- **Already there:** JSON `ota status` has state, percent, bytes while downloading, error,
  countersReadable, version and floor (when readable), lifecycle, runningSlot, next and
  trustKey (OtaCommand.h:261-284). Lifecycle values today are `none`, `installing`,
  `health_check` and `confirm_owed`, with specific blockers (OtaLifecycle.cpp:574-588).
  `Auto never` holds one version only; neither it nor a failed verification proves a
  rollback.
- **Ask:** add the automatic block as fields (feed URL, enabled, period, hold, never-list,
  last check result: trigger, manifest version, running version, verdict).
- **Ask:** document the lifecycle values above, add an explicit rolled-back outcome, and the
  confirm state with its meaning: the time after which the node is
  eligible to confirm, and whether confirmation is pending a retry
  (OtaAutoUpdater.cpp:298).

### D. Progress events

- **Ask:** one structured, sequenced line per stage change and per progress step, tagged
  with the operation id, trigger, abortability and retry policy. There is no `[EVT] OTA`
  category today, and `[EVT]` lines need Debug logging; these must not. They go on the USB
  console by default or after a host command such as `ota events on`. For example:
  `[EVT] OTA op=7 stage=DOWNLOADING pct=40 bytes=608000 total=1522496 ver=30`.
  Stages: WIFI_CONNECTING, CHECKING, DOWNLOADING, VERIFYING, APPLYING, REBOOTING, then
  ERROR (with the `OtaError` name) or REFUSED (with the reason).
  `OTA_STATE_CHANGED` exists on the internal bus but is outside the event logger's mask.
- Events are a convenience. The host treats `ota op` as the authority (B).

### E. Which source may run what

- The automatic-config changes and key changes are serial-only today (OtaCommand.h:402).
  `abort` and `confirm` (lines 138 and 149) are not. Require `LOCAL_SERIAL` explicitly for
  each new verb and test the transport matrix.
- **Plain HTTP:** the feed is plain HTTP on the LAN, so anyone at the dash can point the box
  at any host. The signature check is what protects the box; that stays required.
- **Downgrades:** over the air only a higher version installs. Going back means a newer
  build with the old code, or a cable flash. For every new command,
  state which sources may run it, and test that.
- **Release key:** a box with no key needs authorised key provisioning
  (`ota trustkey set`, serial-only). A cable flash should not be the only way.

## Not asked of BM2

- The owner's server address, the screen, the plain-language messages and the cart's
  motion and parked rules stay in Cart Dash.
- Cart Dash never turns accessories off for an update. The node's own output checks stay
  as they are.

## Acceptance (what Cart Dash will test against)

With a newer manifest (v30) on the server for each case:

1. With automatic updates on and a boot check or retry pending: saving the endpoint,
   a preview that brings Wi-Fi up, and a Wi-Fi reconnect after a preview install nothing,
   including nothing that would be attributed to the automatic path. Saving the endpoint does not install. Bringing Wi-Fi up for a preview does not install.
   A Wi-Fi reconnect after a preview does not install a manual offer.
2. Preview with the box off Wi-Fi either returns an offer for v30 or a Wi-Fi failure within
   the timeout.
3. Install with that offer reports ordered stages through REBOOTING. After re-enumeration
   `ota op` on the same node reports v30 installed-on-trial, then kept.
4. Install with an expired offer, or after the feed changed, is refused.
5. An output energised at install time is refused, not deferred.
6. Cancel on both sides of the box's commit boundary: before it, `cancelled`; after it,
   `too late`. When the `abortable` snapshot races the commit, the cancel reply decides.
7. With a manifest at or below the running version, the preview says up to date.
8. A crash before confirmation shows `rolled back` in `ota op`.
9. The new mutating commands are refused from BLE and TCP.
10. USB drops after install is accepted but before any reply, and the host restarts:
    looking up its request id finds the operation; resending it starts nothing new.
11. An offline preview (no Wi-Fi) leaves the console free: a relay command sent meanwhile
    is answered normally.
12. An output switched on mid-download stops the install at the switch.
13. A confirm error leaves `confirm pending retry`, distinct from `rolled back`.
14. A cancelled request is never retried, including after 5 minutes online.
15. A signed footer version that differs from the accepted offer is refused before commit.
16. Saving while Wi-Fi is up, and an offline timeout followed by a reconnect, behave as the
    owner's decisions above say.
17. Motion or a USB disconnect during an automatic deferral, or during a manual download
    (manual installs with an output on are refused, not deferred), and dropped USB events,
    leave the box's operation record correct.
18. Power lost during the trial period ends as a rollback reported by `ota op`.
