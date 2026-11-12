# Real-node serial transcripts — the wire-contract lock

Raw-byte captures from a live bench Heltec V3, recorded by
`tool/record_transcript.py` (Mac, `/dev/cu.usbserial-0001`, 115200 8N1,
DTR/RTS forced low before open). Every capture is REAL hardware output —
no synthetic fixtures were needed.

**Firmware at capture time** (worktree HEAD, 2026-08-19):

```
da9823b Merge indicator-ui sweep — the record stops arguing with itself
```

Node banner reports `Build: v0.16.0-135-g2e86d89-dirty`, `Version: 2.0.0-alpha`.
Captured node id: `56979EDBCF94AF44` (the V3 currently enumerated on
usbserial-0001 this session — port↔unit mapping on this bench shifts; trust the
`identity` line inside the capture, not the bench map). Live mesh peers during
capture: `89E23971C06E3B42` (score ~84–91, at times the mesh authority) and
`F1A9EF6F522D9DB8`.

## File format

- `<name>.bin` — raw bytes, concatenated exactly in OS-delivery order. THE fixture.
- `<name>.jsonl` — sidecar chunk log: `{"t": secs-since-open, "rx": n, "hex": …}`
  per read chunk (real tearing boundaries, replayable), `{"t":…, "tx": "cmd"}`
  per command written (commands are sent as `cmd + "\r"`), `{"meta": …}` notes.

## NEVER-REGENERATE RULE (plan §S2)

These fixtures are a MEASUREMENT of the wire contract at the firmware commit
above. Do not re-record them to make a failing test green. A test that fails
against these bytes means either the parser regressed or the firmware's wire
contract drifted — find out which. New firmware behavior gets a NEW capture
file recorded at the new commit, added alongside these, never replacing them.

## Captures — what each contains (all four REAL, all succeeded)

### `cold_boot.bin` (20 s, no commands sent)
CP2102 port open → auto-reset → full ESP-ROM boot lines (`ESP-ROM:esp32s3-…`,
`rst:0x1 (POWERON)`), two `E (235) esp_core_dump_flash` error lines, the
`=== BattleMesh ESP32-S3 Platform ===` preamble, the versioned
`BattleMesh 2.0` banner block, `[OK] …` init lines, identity/network-key
load, through steady-state INFO logs. This is the boot-banner detection fixture.

### `provisioning.bin` (boot + `json on`, `log debug`, `identity`, `status`, `peers` @ 2 s gaps)
The exact §5.3 PROVISIONING sequence. Contains: command echo, JSON replies for
every provisioning command (`{"mode":"json",…}`, identity with 16-hex
`nodeId`, status, a 2-peer `peers` reply with `delivery` populated), the
`"> "` prompt with no trailing newline, and — once `log debug` lands —
async `[DBG]`/`[EVT] BEACON.RX` lines arriving between responses.

### `sends.bin` (boot + `json on`, `log debug`, `send hello-from-fixture`, `dm send 89E23971C06E3B42 fixture-dm`, 20 s tail)
Every §5.4 ack shape, live:
- broadcast: `[INF][DM] Broadcast sent (18 bytes, TTL=4, counter=1)` then
  `{"sent":true,"bytes":47}` — note the INF line arrives BEFORE the JSON ack.
- first-contact DM (the keyx doctrine, end to end):
  `[INF][DM] KEY_REQUEST sent …` → `{"sent":false,"queued":true,"dst":"89E23971C06E3B42"}`
  → `[EVT] DM.QUEUED dst=89E23971C06E3B42 len=10` → key exchange chatter
  (`KEY_RESPONSE: cert verified`, session establishment DBG lines) →
  `[INF][DM] Encrypted message to 89E23971… (10 bytes, TTL=4)` →
  **`[INF][DM] Pending DM sent after key exchange (55 bytes)`** (the FIFO-flip
  line). Also contains `[DBG][RADIO] LBT: Channel busy, retry …` noise mid-command.

### `interleave.bin` (boot + `json on`, `log debug`, then `peers` ×20 @ 3 s gaps, ~75 s)
20 consecutive `peers` JSON replies under debug-level chatter. Async
`[DBG][BEACON]`/`[DBG][PROTO]`/`[EVT] BEACON.RX`/`PACKET_RX`/`PACKET_TX`
lines interleave densely between reply and prompt and directly after prompts
(`> [DBG][RADIO] Loop …` on one line — prompt immediately followed by async
content with no newline between). Peer count changes across the run (1 → 2
as the second peer is rediscovered post-reset), so replies are not identical.

## Honest limitations

- Every capture starts with a reset+banner (CP2102 auto-reset on open) —
  that is by design; it is the resetsOnOpen profile the session FSM must handle.
- No capture caught an async line strictly BETWEEN a command's echo and its
  JSON reply (the CLI answers faster than the beacon cadence); interleave
  coverage is reply↔prompt adjacency and prompt-then-async-on-same-line.
  Synthesize that exact tear in MockTransport tests if the classifier needs it.
- No mid-command reboot capture (plan S2 lists one; not scripted here — a
  `reboot` special-case capture can be added later as a new file).
- The `[DM]/[BC] From <id>:` INBOUND direction is not in these captures — the
  second node was a DM destination only (its serial must not be opened);
  cover inbound rendering with MockTransport until a two-node capture session.
- One earlier mis-run sent all 20 `peers` as a single command line; that file
  was replaced before commit (this session, same firmware) — the committed
  `interleave.bin` is the corrected 20-command run.
