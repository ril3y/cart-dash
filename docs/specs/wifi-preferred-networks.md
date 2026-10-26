# Wi-Fi preferred networks: home first, phone hotspot as fallback

**Status:** DESIGN, 2026-10-26. Research and design only. Nothing on the unit was changed. Every
device read was read-only (`dumpsys`, `settings get`, `getprop`, `ip link`, and pulls of system
binaries for offline reading). No Wi-Fi keys were printed or stored.

Owner's words: *"If you pair your phone's hotspot can we set up wifi connections to use first then
a fallback, i.e. I want to use the wifi for stuff like apps but if I drive away I have my phone
normally but not the house wifi."*

Evidence tags: **verified** = seen on the K706 (ROCO, UIS7862, Android 10/SDK 29);
**code** = read in this unit's own `wifi-service.jar` / `Bluetooth.apk` / `gocsdk_zj` (decompiled
or `strings`, read-only, not copied) or in Cart Dash; **docs** = Android/Apple behaviour from
documentation or general knowledge; **inferred** = reasoning not yet tested.

The home network's name is written as `<home>` in this file. The phone hotspot is `<hotspot>`.

---

## 1. Answer in one paragraph

Android on this unit **will not switch from the phone hotspot back to home Wi-Fi on its own** while
the hotspot connection works. The unit's Wi-Fi stack is built with "network selection while
connected" turned **off**. Every scan while connected logs `Switching networks in connected state is
not allowed. Skip network selection.` (**verified**). Android picks among saved networks only when
it is **disconnected**. So the home → hotspot direction mostly works today: you drive out of range,
home drops, and Android joins any saved network it can see. The hotspot → home direction never
happens until the hotspot itself drops. Cart Dash therefore has to run a small policy of its own:
an ordered preferred list, scans while it is on a lower-ranked network, switching with hysteresis,
and a data saver while on the metered hotspot. Its targetSdk 28 legacy WifiManager calls can do the
switching. Bluetooth PAN from the phone is a real and working path on this firmware, but it is slow
and it **outranks Wi-Fi as Android's default network**. It is a later, opt-in fallback, not the
first plan.

---

## 2. Findings

### 2.1 What is on the unit now

| Fact | Evidence | Tag |
|---|---|---|
| Wi-Fi is on and connected to `<home>`, 5 GHz (5765 MHz, ch 153), RSSI −38 to −45 dBm, 390 Mbps, `Metered hint: false`, NetworkAgent score 60, `NOT_METERED&…&VALIDATED` | `dumpsys wifi` (`mWifiInfo`), `dumpsys connectivity` | verified |
| Three saved networks: id 0 `"1"` (open/PSK, 8 associations, validated internet, created 01-01 by uid 1000); id 1 `QF-GSM_5G` (hidden, never connected; factory AP); id 2 `<home>` (created by uid 1000). All have `PRIO: 0` and `autoJoin: true`. None was created by Cart Dash. `"1"` has a connect choice of `QF-GSM_5G` (the only stored "prefer X") | `dumpsys wifi` "Configured networks" | verified |
| No phone hotspot is saved yet, unless `"1"` is the owner's phone (see open questions) | same | verified / open |
| `WifiConfigManager - Last selected network ID -1` (nothing "user-selected" since boot) | same | verified |
| Scoring params: `rssi2=-83:-80:-73:-60` and `rssi5=-80:-77:-70:-57` (exit:entry:sufficient:good) | `dumpsys wifi` "ScoringParams" | verified |
| PNO/selection: `currentConnectionBonus 16 sameNetworkBonus 24 secureNetworkBonus 80 initialScoreMax 112`, 5 GHz bonus 40 | `WifiConnectivityManager` log | verified |
| At boot (disconnected) the selector scored both `<home>` BSSIDs and joined the 5 GHz one (232 vs 180) | same log, 05:20:08 | verified |
| While connected, every scan result is ignored: `Switching networks in connected state is not allowed` | same log, 05:20:23/33/43 | verified |
| Cart Dash is targetSdk 28 and holds CHANGE_WIFI_STATE, ACCESS_WIFI_STATE, ACCESS_FINE/BACKGROUND_LOCATION, WRITE_SECURE_SETTINGS. It does **not** hold NETWORK_SETTINGS | `dumpsys package` | verified |
| `wifi_scan_throttle_enabled`, `hidden_api_policy*`, `wifi_auto_roam_switch` are unset (defaults) | `settings get global` | verified |
| `ro.wifi.sup_sprd.auto_roam=false`; `ro.boot.wificountrycode=CN` | `getprop` | verified |
| A stock `com.android.settings` package is installed alongside `QF_CarSettings` | `pm list packages` | verified |
| Net policy: `Restrict background: false`, `Metered ifaces: {}` | `dumpsys netpolicy` | verified |

### 2.2 How Android 10 on this unit picks a network (question 1)

From this unit's own `wifi-service.jar` (decompiled to the scratchpad; **code**):

1. **`WifiConfiguration.priority` is ignored.** It is not read anywhere in selection. The saved
   network evaluator scores each visible saved network as RSSI score (up to 112) + 5 GHz bonus
   (40) + secure bonus (80) + "same network" / "current connection" bonuses + a **last-selection
   bonus**. (**code**, plus **verified** in the log.)
2. **Selection runs only when disconnected.** `WifiNetworkSelector.isNetworkSelectionNeeded()`
   returns false when connected unless `mEnableAutoJoinWhenAssociated` is true. That flag is read
   from a framework resource (AOSP `config_wifi_framework_enable_associated_network_selection`),
   and this firmware overlays it to **false**. `WifiConnectivityManager.startPeriodicScan()` also
   returns early when connected with the flag off, so Android **does not even run its own periodic
   scans** while connected. (**code** + **verified** log line.) It is a resource, not a setting:
   WRITE_SECURE_SETTINGS cannot flip it. Changing it would need a runtime resource overlay on
   `/system` (root, remount). That is out of scope.
3. Even if the flag were on, Android would stay on a hotspot that is "sufficient": RSSI above the
   sufficient threshold (−73 dBm at 2.4 GHz, −70 at 5 GHz) with traffic, or no internet problems.
   A working hotspot almost always counts as sufficient. (**code**,
   `isCurrentNetworkSufficient`.)
4. **`wifi_auto_roam_switch` is not cross-network.** It is a Unisoc setting that only toggles
   supplicant `bgscan` (roaming between access points of the *same* network). It is also gated by
   `ro.wifi.sup_sprd.auto_roam`, which is false here. Not useful. (**code** + **verified** prop.)
5. **Last-selection bonus.** `WifiConfigManager.enableNetwork(id, disableOthers=true, uid)` calls
   `setLastSelectedNetwork(id)` **before** its permission check. The evaluator adds
   `max(LAST_SELECTION_AWARD − minutesSince, 0)` to that network (AOSP default 480, so it decays
   over about 8 h; this unit's value was not resolved). It is kept in memory only (it was −1 after
   this boot). Consequence: whichever network Cart Dash last connected to strongly wins the next
   disconnected selection. (**code**; award value **docs**.)
6. **"User connect choice" (the persistent "prefer X over Y") is not set by Cart Dash.**
   `ClientModeImpl.connectToUserSelectNetwork()` calls `setUserConnectChoice()` only when the
   caller holds NETWORK_SETTINGS. Cart Dash doesn't, so its connects leave no lasting preference
   behind. (**code**.)
7. **Cart Dash can connect to networks it did not create.** In `connectToUserSelectNetwork()`, a
   failed `canModifyNetwork` check only logs "Allowing uid … with insufficient permissions to
   connect" and **still starts the connection**. So `enableNetwork(id, true)` + `reconnect()` work
   on the system-created `<home>` entry. (**code**; to be confirmed on the unit, see §8.)
8. **Cart Dash cannot modify networks it did not create.** `canModifyNetwork` allows uid 1000,
   device owner, the creator, or NETWORK_SETTINGS. `updateNetwork` on `<home>` (created by uid
   1000) fails. So today's `WifiChannel.connect()` with a password on an existing system-saved
   network returns −1 → "Could not add". (**code**.) The design below has Cart Dash **create**
   (own) the hotspot entry so that it can set the metered flag on it.
9. **On Android 10, `disableOthers=true` no longer disables the other networks.** It only marks
   last-selected. `<home>` stays enabled for auto-join after Cart Dash connects to the hotspot, and
   the other way round. (**code**, `WifiConfigManager.enableNetwork`.)

**What this means in the cart** (inferred from the above; not yet driven):

| Situation | What Android does alone | Good? |
|---|---|---|
| On `<home>`, drive away | Stays on `<home>` until the link actually drops (RSSI ~−80 to −90 at the edge, sluggish for 10–30 s). Then it scans while disconnected and joins `<hotspot>` if it is visible and above the entry RSSI (−80 at 2.4 GHz, −77 at 5 GHz) | Mostly. Slow, dead zone at the edge |
| On `<hotspot>`, drive home | Stays on `<hotspot>` indefinitely | **No.** Metered data used at home |
| Head unit wakes (ACC on) at home, phone hotspot on | Disconnected selection: highest score wins. `<home>` 5 GHz strong ≈ 232; `<hotspot>` near the cart could score ≈ 180–232, **plus** up to +480 if Cart Dash last selected it | Unpredictable |
| Phone hotspot not advertising (iPhone screen closed) | Nothing to join | Phone side, see §5 |

### 2.3 Metered flag (question 2)

- Android decides "metered" per Wi-Fi network from `WifiConfiguration.meteredOverride` (user/app
  override) or else `meteredHint`. `meteredHint` comes from the DHCP vendor option
  `ANDROID_METERED`, which **Android phones' hotspots send** and **iPhones do not**. (**docs**;
  `ClientModeImpl` calls `WifiConfiguration.isMetered(config, wifiInfo)`, **code**.) An iPhone
  hotspot will look **unmetered** to Android unless overridden. (**inferred**.)
- Three ways to set the override:
  1. **Owner, no code:** the stock Settings app is installed (**verified**). Wi-Fi → `<hotspot>` →
     Advanced → Metered → "Treat as metered". It runs as system, so it works on any saved network.
     (**docs**; the screen still has to be reached on this unit, for example
     `am start -a android.settings.WIFI_SETTINGS`, not tested.)
  2. **Cart Dash on a network it created:** set `meteredOverride = 1` and `updateNetwork`.
     `WifiConfigManager` copies `meteredOverride` from the caller's config (**code**, line 547).
     The field is `@SystemApi`/hidden in the SDK, so Cart Dash sets it by reflection. Whether the
     hidden-API filter lets a targetSdk 28 app touch it is **not verified**. If it is blocked, Cart
     Dash already holds WRITE_SECURE_SETTINGS and can add a **narrow** exemption:
     `settings put global hidden_api_blacklist_exemptions "Landroid/net/wifi/WifiConfiguration;->meteredOverride"`.
     That is a one-off provisioning step; never use a blanket `hidden_api_policy=1`.
  3. **Cart Dash's own view (always):** whatever Android thinks, Cart Dash treats a network as
     metered when the owner's list says so (§3.4). The data saver therefore never depends on the
     Android flag.
- Android's flag matters for **other apps** (mini-apps, the Play-less app store, system download
  manager). Cart Dash's flag covers Cart Dash. Do both.

### 2.4 Scan budget (question 2)

- Android stops scanning on its own while connected (above). Cart Dash must call `startScan()`.
- Throttle: foreground apps get **4 scans per 120 s**; background apps get **1 per 30 min**
  (`ScanRequestProxy`, **code**). Cart Dash is the launcher and is normally foreground.
- `wifi_scan_throttle_enabled` (global) turns the throttle off (**code**). Cart Dash may write it
  (WRITE_SECURE_SETTINGS). The policy below fits inside the throttle (one scan per 35 s), so this
  is a safety valve, not a requirement.
- Scan results from **any** requester land in `getScanResults()`. Something on the unit scanned
  every ~10 s in the first minute after boot (**verified**, 05:20:23–05:20:43). Whether that
  continues in steady state is **not verified**, so don't count on it. Use the result timestamp
  and don't assume freshness.

### 2.5 Bluetooth PAN (question 4)

**How it is wired on this unit** (all read-only):

| Piece | What it does | Tag |
|---|---|---|
| `com.qf.bluetooth` `BTReceiver` | `com.qf.action.connect_pan` → `connectPan()`; `disconnect_pan` → `disconnectPan()` | code |
| `SuDingBTModule8761` (the external module in use, `rw.zj.bt.type=extra`) | `connectPan()` sends `AT#NC`, `disconnectPan()` sends `AT#ND` to the `gocsdk_zj` daemon. Replies `NC`/`NA` set `sys.qf.bt.pan.state` true/false and broadcast `com.qf.action.bt.pan.change` | code |
| `Platform7862.configInit` | `setBtPanFeature(true)` on this SoC for both BT modes | code |
| `com.qf.bluetooth` Settings fragment | a PAN on/off toggle stored in `persist.suding.bt.set.pan` | code |
| `gocsdk_zj` (vendor daemon, running) | Implements BT PAN-U itself: opens `/dev/tun`, brings up a tap interface **`bt-pan`**, runs `dhcpcd` (fallback static `192.168.44.153`, gw `192.168.44.1`, DNS `114.114.114.114`), then broadcasts `pan_ext_action_tether_start_request` / `…_stop_request`. Reads `persist.suding.bt.set.pan` when the phone's HFP link comes up (`hfp slc established pan_dump`), so with the toggle on it probably auto-connects PAN whenever the phone connects | code (`strings`) / inferred |
| AOSP `com.android.bluetooth` (patched, running) | `AdapterApp` listens for `pan_ext_action_tether_*` and calls `QFBluetoothTetheringNetworkFactory.startReverseTether("bt-pan")`. That registers a real **NetworkAgent**: TRANSPORT_BLUETOOTH, INTERNET, NOT_RESTRICTED, NOT_ROAMING, 24 Mbps nominal, **score 69**, **no NOT_METERED**. Gated by `persist.sys.qf.btpan.enable` (default true) | code |
| Current state | `persist.suding.bt.set.pan`, `persist.sys.bt.pan.feature`, `sys.qf.bt.pan.state` all unset; no `bt-pan` interface; `/dev/tun` exists | verified |

**Assessment:**

- It is **wired end to end**. A PAN connection should give every app on the unit internet over the
  phone, with no Wi-Fi hotspot at all. (**inferred**; not driven, because it would add a default
  network and could take over from Wi-Fi.)
- **It outranks Wi-Fi.** Score 69 beats Wi-Fi's 60 in Android 10's ConnectivityService. With PAN
  up, Android's **default network becomes the phone even at home**. Apps would use phone data
  while home Wi-Fi sits idle. (**code** + **docs**.) PAN must be connected **only when no
  preferred Wi-Fi network is up**, and disconnected (`com.qf.action.disconnect_pan`) as soon as
  one is. Leaving the vendor auto-PAN toggle on would undo the whole "home first" goal.
- Android does treat it as **metered** (no NOT_METERED), which is correct.
- Speed: Bluetooth Classic PAN gives roughly 0.5–2 Mbps in practice. Fine for telemetry sync, time,
  and light map tiles. Poor for app downloads or streaming. (**docs**.)
- Battery and convenience: on the phone, BT tethering costs less than a Wi-Fi hotspot. It needs no
  "keep the hotspot screen open" dance on an iPhone (see §5), and the phone is already paired and
  auto-connects for calls and music. (**docs** / **inferred**.)
- Risk: the BT module is shared with calls and music. PAN plus A2DP plus HFP on one RTL8761 link
  may stutter audio. Untested.
- Requires the phone to offer NAP: iPhone does when Personal Hotspot is on; Android needs
  "Bluetooth tethering" switched on. (**docs**.)

**Verdict:** design for Wi-Fi first (§3). Add PAN as a third rung, "Phone via Bluetooth", in a
later slice. Cart Dash then fully owns the `connect_pan`/`disconnect_pan` calls, keeps the vendor
auto toggle off, and tests audio coexistence first.

---

## 3. Design

### 3.1 Shape

```
Cart Dash settings (owner)                 HeadUnit profile (k706.json)
  wifi.preferred: [ {ssid, rank, metered,    wifi: { kind: legacy_wifimanager,
                     auto, minRssi?}, … ]           associatedSelection: false,   <- tells the app it must
  wifi.dataSaver: onMetered | always | off          scanThrottle: {fg: 4/120s},      run its own policy
  wifi.panFallback: false                           canCreateNetworks: true,
                                                    meteredOverride: "reflect" }
                                                  btPan: { kind: qf_gocsdk, score: 69, … } (later)
            \                                          /
             v                                        v
        WifiPolicy (pure Dart, testable)  ── decisions ──>  WifiChannel.kt (executes: scan,
        inputs: state, scans, speed, clock                    connect(netId), setMetered,
        output: Action + reason string                        list saved, caps/validated)
                     |
                     v
        NetworkUsage (app-wide) : unmetered | metered | offline  -> map tiles, downloads, sync
```

- **`WifiPolicy`** is a pure Dart state machine (in `apps/cart_dash/lib/src/wifi/`) fed by
  `WifiSource` state, scan lists, cart speed and a clock. It returns an action
  (`stay | scan | connect(ssid) | pause`) plus a **human reason**. Pure means it can be unit-tested
  with a fake clock, like the rest of the app's logic.
- **`WifiChannel.kt`** grows the primitives the policy needs. It makes no decisions.
- **`NetworkUsage`** is one app-wide `ValueListenable` that map tiles, downloads and sync read
  ("may I use the network for big things right now?").

### 3.2 Policy rules and thresholds

Ranks: index in `wifi.preferred` (0 = best). `rank(current)` is the connected network's rank, or ∞
for an unlisted network or no connection. Thresholds start from this unit's own ScoringParams
(**verified**: sufficient −73/−70, entry −80/−77) and sit a few dB inside them, so Cart Dash
decides before Android would give up.

| Rule | Condition | Action | Why |
|---|---|---|---|
| **R0 Manual pin** | Owner tapped a network in the Wi-Fi pane | Policy holds that network; no automatic moves until it disconnects, 30 min pass, or the owner taps "Resume automatic" | Never fight the owner |
| **R1 Upgrade** (hotspot → home) | Connected to rank *k*; a saved network of rank < *k* is seen with RSSI ≥ **−70 dBm** (5 GHz) / **−67 dBm** (2.4 GHz) in **2 consecutive scans ≥ 20 s apart**, and (cart speed ≤ **8 km/h** **or** RSSI ≥ **−60**) | `connect(better)` | Driving past the house doesn't trigger; parking in the driveway does |
| **R1v Verify** | After an R1 switch | Must reach VALIDATED within **20 s**. If not, reconnect the previous network and put the better one in **cooldown 5 min** | A home AP that is up but has no internet must not strand the cart |
| **R2 Pre-emptive downgrade** (home → hotspot) | Connected to rank *k*; current RSSI ≤ **−78 dBm** (5 GHz) / **−80** (2.4 GHz) for **10 s**, **or** not VALIDATED for **30 s**; and a lower-ranked preferred network is seen ≥ **−75 dBm** | `connect(that)` | Skip the 10–30 s dead zone at the edge of home range |
| **R3 Lost link** | Disconnected | Wait **10 s** (Android's own disconnected selection usually wins here). Still down → `connect(best visible preferred)` | Don't race Android when it is about to succeed |
| **R4 Scans** | On rank > 0: scan every **35 s** (fits 4/120 s). On rank 0 with RSSI ≤ −72: every **35 s**. On rank 0 and strong: no scans. Disconnected: Android scans | `scan` | Battery and throttle |
| **R5 Anti-flap** | ≥ **4** policy switches in **10 min** | Freeze on the current network for **10 min**; reason "Held on X — signal unstable" | Edge-of-range ping-pong |
| **R6 Spacing** | Less than **60 s** since the last policy switch | No switch (except R3) | Hysteresis in time |
| **R7 Wake** | ACC on / screen on, policy starts | Run R1 immediately with the dwell waived if speed = 0 | After a sleep at home, the hotspot may have won the boot-time selection (last-selection bonus) |
| **R8 Off switch** | `wifi.preferred` is empty, or every entry has `auto: false` | Policy idle; plain Android behaviour | Opt-in |

Implementation notes:

- `connect(ssid)` uses the existing legacy path (`disconnect` → `enableNetwork(id, true)` →
  `reconnect`). Each call also sets Android's last-selected network, which helps the next
  disconnected selection (§2.2 item 5). That is fine because the policy chooses deliberately.
- The upgrade drops the connection for about 2–5 s. Do not upgrade during an active foreground
  download (ask `NetworkUsage` for a busy flag), or delay up to 2 min.
- Speed comes from the same source the dash shows (controller speed, else GPS). If neither is
  available, treat it as "unknown" and require RSSI ≥ −60 for R1.
- **adb caveat:** the dev adb link rides on `<home>`. Any switch to the hotspot cuts it. Policy
  tests at the desk must use a second AP, or run with the policy off.

### 3.3 Data saver (question 2)

`NetworkUsage.mode`:

- `unmetered`: the connected network is in the list with `metered: false`, **or** Android reports
  `NOT_METERED` and the network is not in the list.
- `metered`: the list says `metered: true`, **or** Android reports metered (e.g. an Android phone's
  DHCP hint), **or** the transport is Bluetooth.
- `offline`: no validated network.

What each consumer does when `metered` (policy `wifi.dataSaver = onMetered`, the default):

| Consumer | Unmetered | Metered |
|---|---|---|
| Online map tiles (`src/map/map_tiles.dart`) | normal | Tiles **in view only**, no prefetch or zoom-ahead; offline areas first; cache-first with long max-age |
| Offline map area downloads (`src/map/offline/`) | allowed | **Paused**, with a "Waiting for home Wi-Fi" chip; owner can override per download |
| App / mini-app downloads | allowed | Ask first ("~N MB on phone data?") |
| Trip / charge log server sync (future) | immediate | Small deltas only (≤ 256 KB per 15 min); bulk upload queued for unmetered |
| Time sync | allowed | allowed (tiny) |
| Streaming (future) | allowed | allowed but shows a "phone data" badge |

`always` treats every network as metered. `off` disables the saver. Android's own flag (§2.3) makes
other apps on the unit behave too.

### 3.4 Settings data (owner's networks)

Stored in `DashSettings` (the same pattern as `_sources`, `settings.dart`), **never** in a profile
file that might be shared:

```json
"wifi": {
  "preferred": [
    { "ssid": "<home>",    "metered": false, "auto": true },
    { "ssid": "<hotspot>", "metered": true,  "auto": true }
  ],
  "dataSaver": "onMetered",
  "panFallback": false
}
```

- Order = rank. Passwords are **not** stored by Cart Dash. They live only in Android's
  WifiConfigStore, entered through the existing join sheet.
- Adding a network to the list from the join sheet creates it **via Cart Dash** (`addNetwork`), so
  Cart Dash is the creator and may later set `meteredOverride`. For networks already saved by the
  system (`<home>` today), Cart Dash can still rank and connect them (§2.2 item 7) but cannot edit
  them. That is fine for home, which is unmetered anyway.
- If the owner wants Cart Dash to own `<home>` too, "Forget and re-add" from the pane would do it.
  **Not** to be done while `<home>` is the adb link.

### 3.5 UI (question 5)

The Wi-Fi pane (`wifi_page.dart`) gains a **Preferred networks** section above the scan list:

```
┌ Wi-Fi ──────────────────────────────────────────── [on] ┐
│ Connected: <home>  ▂▄▆█  5 GHz  · Internet ✓            │
│ Why: Preferred #1, in range (−44 dBm)                    │
│                                                          │
│ PREFERRED NETWORKS                     Automatic [on]    │
│  1  <home>        Unmetered   ▂▄▆█  in range       ≡  ⋯ │
│  2  <hotspot>     Metered     —     not seen       ≡  ⋯ │
│     + Add a network to this list                         │
│                                                          │
│ Data saver: [On metered networks ▾]                      │
│   On phone data: map prefetch, offline downloads and     │
│   large syncs wait for home Wi-Fi.                       │
│                                                          │
│ OTHER NETWORKS NEARBY                                    │
│  …existing scan list…                                    │
└──────────────────────────────────────────────────────────┘
```

- Drag handle `≡` reorders. `⋯` holds Metered/Unmetered, Auto-join on/off, Remove from list, and
  Forget (forget only for networks Cart Dash created).
- **"Why"** line, straight from the policy's reason string. Examples: "Preferred #1, in range",
  "Fell back: <home> lost", "Waiting to switch to <home> (stable signal 12/20 s)",
  "Held on <hotspot>: signal unstable (resumes 10:42)", "Pinned by you · Resume automatic".
- A small **"phone data"** badge in the top status bar when `NetworkUsage` is metered, so the owner
  sees it without opening the pane.
- Tapping a network in "Other networks" = manual pin (R0). The pane says so.
- Hidden when `HeadUnit.wifi()` is null, as today.

---

## 4. Where it lives in the hardware-profiles model (question 6)

| What | Layer | Example |
|---|---|---|
| Can the app manage Wi-Fi at all (`legacy_wifimanager`, targetSdk ≤ 28) | **Head unit profile** (exists: `"wifi"` block in `k706.json`) | `kind`, `requiresTargetSdkMax` |
| Does Android switch networks while connected | **Head unit profile** | `"associatedSelection": false` (verified). If a future unit has it true, the policy still runs, but R1 could be relaxed |
| Scan throttle, scoring thresholds, 5 GHz support, country code | **Head unit profile** | `"scanThrottle": {"fgPer120s": 4}`, `"sufficientRssi": {"2g": -73, "5g": -70}`, `"bands": ["2g","5g"]` |
| How to set metered (`reflect` / `settingsApp` / none) | **Head unit profile** | `"meteredOverride": "reflect"` with `"verified": null` until slice 2 proves it |
| BT PAN path (vendor broadcasts, prop names, NetworkAgent score) | **Head unit profile**, a new `"btPan"` capability block (null = absent) | `{ "kind": "qf_gocsdk", "connect": "com.qf.action.connect_pan", "disconnect": "com.qf.action.disconnect_pan", "stateProp": "sys.qf.bt.pan.state", "stateAction": "com.qf.action.bt.pan.change", "autoProp": "persist.suding.bt.set.pan", "outranksWifi": true, "verified": null }` |
| The owner's networks, order, metered flags, data saver, PAN fallback on/off | **User settings** (`DashSettings`), **not** the cart profile | Networks belong to the owner's home and phone, not to the cart hardware. A cart profile can be copied to a second cart; home SSIDs shouldn't go with it |
| Policy rules R0–R8 and data-saver behaviour | **App logic** (code) | Same on every unit |

The `wifi()` capability stays `WifiSource?`. The policy is constructed only when `wifi() != null`.
PAN would be a separate nullable `btPan()` accessor on `K706HeadUnit` (head-unit-abstraction.md,
Design 2 pattern).

---

## 5. What the owner does on the phone (question 3)

**iPhone** (**docs**; behaviour varies by iOS version; to be confirmed with the owner's phone):

1. Settings → Personal Hotspot → **Allow Others to Join: on**. Set a simple password.
2. **Maximize Compatibility: on** (iPhone 12 and later default to 5 GHz). The K706 does 5 GHz
   (**verified**), but 2.4 GHz reaches further around a cart and avoids the unit's `CN` country
   code limiting which 5 GHz channels it accepts. Recommended on.
3. Join the hotspot once from **Cart Dash's Wi-Fi pane** (so Cart Dash creates the entry) and add
   it to Preferred as #2, Metered.
4. Known iPhone limit: with no device connected, the iPhone stops advertising the hotspot after a
   while. Non-Apple devices (the K706) often can't rejoin until the **Personal Hotspot screen is
   opened** on the iPhone. "Instant Hotspot" (auto-wake) works **only for Apple devices** signed
   into the same Apple ID. In practice: when you leave home, open Settings → Personal Hotspot for a
   few seconds. This is also why Bluetooth PAN (§2.5) is attractive with an iPhone: the iPhone
   answers PAN while Personal Hotspot is on, over the BT link that is already connected.
5. The iPhone hotspot is seen as **unmetered** by Android unless marked. Cart Dash marks it (§2.3),
   or the owner uses the stock Settings metered option.

**Android phone** (**docs**):

1. Settings → Network → Hotspot & tethering → Wi-Fi hotspot: set name/password; **turn off "Turn
   off hotspot automatically"** (or the timeout) if you want it waiting when you get in the cart.
2. AP band 2.4 GHz recommended (same reason as above).
3. Android hotspots send the metered hint, so the K706 flags it metered automatically. Cart Dash
   marks it anyway.
4. Optional for the PAN rung later: **Bluetooth tethering: on**.

**Both:** don't name the hotspot like a factory default; a unique SSID avoids matching someone
else's "iPhone" network.

---

## 6. Open questions (for the owner / team lead)

1. **What is saved network `"1"`?** It is open/PSK, created by system with an unset clock
   (`01-01 08:00`), joined 8 times, and had internet. It carries a user connect choice
   "prefer `QF-GSM_5G`", set at the same moment `QF-GSM_5G` was created (`08-17 15:05`)
   (**verified**). That pattern points to **factory/test APs**, not the owner's phone
   (**inferred**). If it is the phone after all, it is already a working fallback, and Cart Dash
   would adopt it as `<hotspot>`.
2. **Phone model:** iPhone or Android? This decides the metered default and the "screen open"
   friction, and makes PAN more or less attractive. (The BT-connected phone is
   `persist.sys.qf.bt.connect.addr`; the model isn't read here.)
3. Is the owner OK with a short (~3 s) internet blip when the cart switches from hotspot to home
   in the driveway? (R1 avoids doing it during downloads.)
4. Should the PAN rung be built at all, given it beats Wi-Fi as default and shares the audio radio?
   Suggested: yes, opt-in, after slice 3, with an audio coexistence test.
5. Is changing `hidden_api_blacklist_exemptions` (one narrow entry) acceptable as provisioning, if
   reflection on `meteredOverride` is blocked? The alternative is the owner setting "Treat as
   metered" in stock Settings by hand.
6. `QF-GSM_5G` (hidden, never connected) makes Android send probe requests for it on every scan.
   Harmless, but the owner may want it forgotten. **Not** touched.

---

## 7. Implementation plan (slices)

Each slice ships alone and is reversible. No slice changes the unit's Wi-Fi state during
development unless the team lead approves the exact command (the adb link rides on `<home>`).

1. **Read-only plumbing.** `WifiChannel.kt`: `savedNetworks()` (ssid, netId, creatorIsMe, hidden,
   **no keys**), connected network's `metered`/`validated`/transport from `NetworkCapabilities`,
   scan result timestamps, `networkId` in the state event. Dart: extend `WifiState` and
   `WifiNetwork`. Pane shows "Metered" and "Internet ✓" for the current network. *No behaviour
   change.*
2. **Metered override.** `setMetered(ssid, bool)` for Cart-Dash-created networks via reflection on
   `meteredOverride` + `updateNetwork`. Report "unsupported" cleanly if blocked. Test on a
   throwaway network Cart Dash creates (no connect needed: write and read back via
   `configuredNetworks`). Record the result in `k706.json` `wifi.meteredOverride.verified`.
3. **Preferred list + UI.** `DashSettings.wifi`, the pane section, reorder, metered toggle, the
   "Add to preferred" flow from the join sheet (creates the network via Cart Dash). No automatic
   switching yet; "Connect" buttons only.
4. **`WifiPolicy` (pure Dart) + tests.** R0–R8 with a fake clock and scripted scans/speeds:
   driveway arrival, drive-by, edge-of-range flapping, home AP without internet, wake at home with
   hotspot winning boot selection, manual pin. Wire it behind `wifi.preferred` non-empty
   (default off).
5. **`NetworkUsage` + data saver.** App-wide listenable. Map tiles (no prefetch on metered), pause
   offline-area downloads, gate future sync. Status-bar "phone data" badge.
6. **Field test** (team lead approves first; the adb link drops when the cart leaves): drive out
   and back with logcat captured to the unit's storage (`logcat -f`), then pull it back home.
   Tune thresholds.
7. **Optional: Bluetooth PAN rung.** `btPan()` capability; Cart Dash sends `connect_pan` only when
   no preferred Wi-Fi is validated, and `disconnect_pan` the moment one is. Watches
   `sys.qf.bt.pan.state` / `com.qf.action.bt.pan.change`. Keeps `persist.suding.bt.set.pan` off.
   Audio coexistence test first.

---

## 8. Things to confirm on the unit (need team-lead approval; they change Wi-Fi state)

| Check | Command (do **not** run without approval) | Why it's safe or unsafe |
|---|---|---|
| Cart Dash can `enableNetwork` a system-created network | Policy "Connect" on `<home>` while already on `<home>` (no-op reconnect) | Safe-ish: same network, but a `disconnect()` happens first, so a 2–5 s adb blip |
| Reflection on `meteredOverride` | Create a dummy network `CD-TEST` (never in range), set metered, read back, remove | Doesn't touch the current connection |
| PAN works | `am broadcast -a com.qf.action.connect_pan` with the phone's NAP on | **Unsafe at the desk**: PAN (score 69) becomes the default network over Wi-Fi; adb over Wi-Fi should survive (the route to the LAN stays on `wlan0`), but app traffic moves to the phone |
