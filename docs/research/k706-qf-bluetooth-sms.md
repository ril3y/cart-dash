# K706 vendor Bluetooth app: can a third-party app read or send phone texts?

Date: 2026-12-18. Static analysis only. Nothing was run on the head unit.

## Short answer

**Not feasible through `com.qf.bluetooth`.** The SMS/MAP code in this app is dead template code.
Every `sendSMS` and `startAcquireSMS` body is empty, nothing creates an SMS message, and no
binder exposes SMS. The app sends no message-related command to the Bluetooth module.

**Unknown:** whether the external Goodocom module or its root daemon `gocsdk_zj` can do MAP at all.
That code is not in this APK.

## Input and method

- APK: `/system/priv-app/QF_Bluetooth/QF_Bluetooth.apk` on the head unit, copied off with
  `adb pull` (read-only)
  (`com.qf.bluetooth`, `v2.2.1__2022.10.12`, versionCode 6, `sharedUserId=android.uid.system`,
  compileSdk 28, targetSdk 29).
- The APK holds only `classes.dex`, `resources.arsc` and resources. It has **no native libraries**.
- Decompiled with jadx 1.5.6 on the Mac (`jadx -d decompiled QF_Bluetooth.apk`; not kept in
  the repo). Paths below are relative to `decompiled/sources/`. jadx failed on 2 androidx classes only. No
  `com.qf` class failed.

## 1. The binder surface

There are three binders. **None of them has an SMS or MAP method.**

### 1a. `BluetoothBinder`: what `bindService` returns

`TechBTService.onBind()` (`com/qf/btsdk/service/TechBTService.java:163`) returns
`BluetoothBinderServer.getInstance()`. `BtMainService.onBind()` (`com/qf/bluetooth/service/BtMainService.java:192`)
returns the same object. `TestStartBtService.onBind()` returns null.

Descriptor: `com.qf.bluetoothsdk.aidl.BluetoothBinder`
(`com/qf/bluetoothsdk/aidl/BluetoothBinder.java`). Implementation:
`com/qf/btsdk/third_communica/BluetoothBinderServer.java`.

| Code | Method | Notes |
|---|---|---|
| 1 | `boolean callReject()` | Does nothing unless the vendor phone UI is showing (`isPhoneUiShow`) |
| 2 | `boolean callAccept()` | Same gate |
| 3 | `void hangUp()` | Same gate |
| 4 | `void dialing(String name, String number)` | Dials `number` |
| 5 | `void dialCancel()` | Hangs up |
| 6 | `boolean getBluetoothState()` | True when HFP is connected |
| 7 | `String getBluetoothName()` | Local BT name |
| 8 | `void requestLastAllState()` | Re-sends state and the full contact list to callbacks |
| 9 | `void registerBluetoothCallBack(BluetoothCallBack cb)` | |
| 10 | `void unRegisterBluetoothCallBack(BluetoothCallBack cb)` | |
| 11 | `IBinder getBinderServerByName(String name)` | **Always returns null** |

Callback descriptor: `com.qf.bluetoothsdk.aidl.BluetoothCallBack`
(`com/qf/bluetoothsdk/aidl/BluetoothCallBack.java`).

| Code | Method |
|---|---|
| 1 | `void onBluetoothStateChange(boolean connected)` |
| 2 | `void onHandUp()` |
| 3 | `void onCallConnecting()` |
| 4 | `void onCallCancel()` |
| 5 | `void onCallFail(String a, String b)` |
| 6 | `void onLoadContact(List<ContactItem> list)` (typed list) |
| 7 | `void onIncomingCall(String name, String number)`: **never fires**. `canNotifyInComeCall` starts false and its only setter `setCanNotifyInComeCall()` sets it to false again |
| 8 | `void onOutCallIng(String name, String number)` |
| 9 | `void onLoadHistoryCalls(List<ContactItem> list)` (typed list) |

Callbacks are not `oneway`: the stub writes a reply (`BluetoothCallBack.java:145`, `:162`).

### 1b. `btBinderPool`: registered in `servicemanager`, not by `bindService`

`TechBTConfiguration.initAllManagers()` (`com/qf/btsdk/config/TechBTConfiguration.java:131`) calls
`GlobalTool.addBTService("btBinderPool", new TechBTThirdCommunicationManager())`. That is
`android.os.ServiceManager.addService` by reflection (`com/qf/btsdk/utils/GlobalTool.java`).

- Descriptor `com.qf.btsdk.IBTBinderPool` (`com/qf/btsdk/IBTBinderPool.java`).
- One method: `IBinder getBTBinderServer(String name)`. It answers on code **1** (generated stub)
  and code **512** (`TRANSACT_CODE_BT_POOL`, `com/qf/btsdk/third_communica/TechBTThirdCommunicationManager.java`).
- Only one name is known: `"btSettingBinder"`. Any other name returns null.
  The constants `"btBinderPool"` and `"btCommonBinder"` exist, but `"btCommonBinder"` is never served.

Sub-binder `com.qf.btsdk.IBTSettingBinderServer`, implemented in
`com/qf/btsdk/third_communica/TechBTSettingServer.java` with hand-written codes:

| Code | Call | In | Out |
|---|---|---|---|
| 1024 | `setBtEnable` | boolean | boolean |
| 2048 | `getBtConnectedName` | none | String |
| 4096 | `isBtConnected` | none | boolean |
| 8192 | `getBtLocalMacAddress` | none | String |
| 16384 | `getBTEnabledState` | none | boolean |

Whether an untrusted app can `getService("btBinderPool")` depends on the unit's SELinux
`service_contexts`. Stock AOSP labels unknown services `default_android_service`, which apps
cannot find. Unknown on this unit. It does not matter for SMS.

### 1c. `BTCommonBinder`: present but not reachable

`com.qf.bluetoothsdk.aidl.BTCommonBinder` (codes: 1 `registerCallBack(BTCommonCallBack)`,
2 `unRegisterCallBack(BTCommonCallBack)`, 3 `String onCallMethodByName(String name, List<String> jsonArgs)`)
is implemented by `com/qf/btsdk/third_communica/remoteapi/CommonBTBinderServer.java`. It is a
reflection-by-name RPC to `LoclaPublicExtraBtMethod` and `LocalPublicInternalBtMethod`
(pairing, connect, discovery, name, PBAP sync on/off). **No code hands this binder out.**
`getBinderServerByName` returns null and the pool does not know `"btCommonBinder"`. It has no SMS methods either.

### 1d. There is no SMS sub-interface

There is no `TechBTSMSManager`, no SMS binder, and no SMS callback AIDL. The SMS names live only in:

- `com/qf/btsdk/module/iface/IBTModule.java`: `void sendSMS(String, String)`, `void startAcquireSMS()`.
- `com/qf/btsdk/manager/command/TechBTPBAPCommandManager.java:31-36`: forwards both to the current
  module. **Nothing calls these two methods.**
- `com/qf/btsdk/iface/BTPBAPTool.java`: in-process listener `onSMSAcquireFinished(List<SMSItem>)` and
  `onSendSMSStateChanged(int)`. The only implementation, `com/qf/bluetooth/fragment/PhonebookFragment.java:71-76`,
  has empty bodies.
- `com/qf/btsdk/pojo/BTSMSMessage.java` (`MAP_NEW_SMS_RECEIVED = 1`), `com/qf/btsdk/pojo/SMSItem.java`,
  `BTPBAPMessage.PBAP_ACQUIRE_SMS_FINISHED = 8`.

## 2. How SMS works inside the app: it does not

- **Every module stubs SMS out.** `sendSMS` and `startAcquireSMS` are empty in all five modules:
  `SuDingBTModule8761.java:168,184` (the one this unit uses), `ChengQianBTModule8761.java:138,154`,
  `AndroidDefaultBTModuleV2.java:518,546`, `AndroidDefaultBTModuleV3.java:517,545`,
  `AndroidDefaultBTModule7731.java:382,414`.
- **Nothing creates a `BTSMSMessage`.** `TechBTPBAPManager.update()`
  (`com/qf/btsdk/manager/TechBTPBAPManager.java:73`) handles PBAP types 3, 5, 7, 9 and 10. It ignores type 8 (`PBAP_ACQUIRE_SMS_FINISHED`).
- **The module link.** The unit runs `persist.sys.btmodel.choose=sd8761`, so
  `BTCommunicationEngine.initBTModule()` picks `SuDingBTModule8761`. Commands are Goodocom-style
  `AT#xx\r\n` lines written to `/dev/goc_serial` at 115200 baud (`BTModuleBase.sendATCommand`,
  `SerialConstants.BT_DEV_SERIAL_PORT_PATH`). The root daemon `gocsdk_zj` sits behind that device.
- **Every AT command in the app:** `AT#CC CD CE CF CG CI CM CO CQ CV CW CX CY CZ CZ0 CZ1 DA DB DC DC1 DF
  MA MB MD ME MG MH MK MM MN MP MQ MS MV MX MY NC ND P0 P1 PB PH PI PJ PK QA QD QL SD ST`.
  These cover HFP, A2DP/AVRCP, PBAP (`PB/PH/PI/PJ/PK`), pairing and PAN. **None is a message command.**
  The incoming-line parser in `SuDingBTModule8761` handles `AD IC ID IK IR MF PS MG MI MT MM VS0 MN MU
  MW MX JH SA PA PB PD PE SF SH T DB VR NC NA IO`. **No message event.**
- **Auto vs manual MAP connect:** neither. The app never starts MAP.
- **Enable flag:** none. `KeyUtils` and `MiscConstants` have PBAP and auto-sync keys, but no MAP or SMS
  key or property. There is no SMS string in the UI resources.
- **`android.bluetooth.BluetoothMapClient`:** not used anywhere in the dex. The Android-stack modules
  (`com/qf/btsdk/module/androidDefault/`) cover HFP client, A2DP sink, AVRCP and PBAP client only.
- The manifest requests `READ_SMS`, `SEND_SMS`, `RECEIVE_SMS` and `WRITE_SMS`. Nothing uses them. This is leftover template.

## 3. Can a third-party app bind?

Yes. Binding is open, but it gives nothing for SMS.

- `TechBTService` and `BtMainService` are `exported="true"` with no `android:permission`.
- No `getCallingUid`, `checkCallingPermission`, `enforceCalling*`, package check or signature check
  appears anywhere under `com/qf`. `getCallingPid()` is used only in log lines.
- The only gate is `isPhoneUiShow` on `callAccept`, `callReject` and `hangUp`.
- Android 10 (API 29) has no package-visibility rules, so no `<queries>` entry is needed.

## 4. Client recipe (calls and contacts only, no SMS)

```kotlin
val intent = Intent("com.qf.bluetooth.TechBTService").setPackage("com.qf.bluetooth")
context.bindService(intent, conn, Context.BIND_AUTO_CREATE)
// onServiceConnected(binder): raw transact, or copy the AIDL below.
```

AIDL to copy into `aidl/com/qf/bluetoothsdk/aidl/` (declare methods in this order so the codes match):

```aidl
// BluetoothBinder.aidl
package com.qf.bluetoothsdk.aidl;
import com.qf.bluetoothsdk.aidl.BluetoothCallBack;
interface BluetoothBinder {
    boolean callReject();                       // 1
    boolean callAccept();                       // 2
    void hangUp();                              // 3
    void dialing(String name, String number);   // 4
    void dialCancel();                          // 5
    boolean getBluetoothState();                // 6
    String getBluetoothName();                  // 7
    void requestLastAllState();                 // 8
    void registerBluetoothCallBack(BluetoothCallBack cb);   // 9
    void unRegisterBluetoothCallBack(BluetoothCallBack cb); // 10
    IBinder getBinderServerByName(String name); // 11 (returns null)
}

// BluetoothCallBack.aidl
package com.qf.bluetoothsdk.aidl;
import com.qf.bluetoothsdk.pojo.ContactItem;
interface BluetoothCallBack {
    void onBluetoothStateChange(boolean connected);   // 1
    void onHandUp();                                   // 2
    void onCallConnecting();                           // 3
    void onCallCancel();                               // 4
    void onCallFail(String a, String b);               // 5
    void onLoadContact(in List<ContactItem> list);     // 6
    void onIncomingCall(String name, String number);   // 7 (never sent)
    void onOutCallIng(String name, String number);     // 8
    void onLoadHistoryCalls(in List<ContactItem> list);// 9
}
```

Parcel layouts, in `writeToParcel` order:

- `com.qf.bluetoothsdk.pojo.ContactItem`: String name, String number, String fullSpell, int id,
  int type, String sortLetters. The class must keep this package name.
- `com.qf.btsdk.pojo.SMSItem` (never sent over binder): String name, String number, String date,
  String time, String subject, String content, int type, byte isRead, String handle.
- `com.qf.btsdk.pojo.BTSMSMessage` (never sent over binder): String name, String number,
  String content, String date, String time, int type. `smsItem` and `smsList` are not parcelled.

Pool path, if SELinux allows it:
`ServiceManager.getService("btBinderPool")`, then transact code 1 or 512 with
`writeInterfaceToken("com.qf.btsdk.IBTBinderPool")` and `writeString("btSettingBinder")`. Read the
reply's strong binder. Then call codes 1024 to 16384 with token `com.qf.btsdk.IBTSettingBinderServer`.

## 5. iPhone specifics

- The app has no MAP client, no MNS server, no message types, no notification registration and no send path.
  This matches the iPhone showing no "Show Notifications" switch: iOS shows that switch only when the car
  side offers MAP.
- PBAP (contacts and recents) does work, via `AT#PB/PH/PI/PJ/PK`.

## Verdict

| Question | Answer |
|---|---|
| Read or send texts through `com.qf.bluetooth` binders | **Not feasible.** No such method exists. The internals are empty stubs. |
| A patched vendor app sending MAP commands to the module | **Unknown.** It depends on whether `gocsdk_zj` and the module firmware support MAP. Replacing a system priv-app is also heavy. |
| Third-party app binding at all | Feasible, with no checks. Useful only for dial, hang up, BT state and the contact list. |

**One experiment to settle the unknown:** pull the daemon binary read-only (find it from the
`gocsdk_zj` service entry in `/vendor/etc/init` or `/system/etc/init`, then `adb pull` it). Search it for
`MAP`, `MNS`, `x-bt/MAP`, `bMessage` or `BEGIN:BMSG`, and for any message `AT#` codes. No MAP strings
means MAP through the vendor stack is closed for good.

## Other routes, not checked here

- **ANCS over BLE** on the head unit's own Android radio. This is how smartwatches get iPhone
  notifications, iMessage and SMS included. It is read-only: the app can only trigger the
  notification's positive or negative action and cannot type a reply. It needs a BLE bond between the
  iPhone and the Android radio, plus an app that solicits the ANCS service. It is independent of the
  vendor app. This is the most promising path to "new text shows as a toast". It is unproven on this unit.
- **An app-level OBEX MAP client** on the Android radio. This is hard. Dashwheel reports that classic
  `BluetoothSocket.connect()` on QF firmware is diverted to the goc daemon. It would also need a
  second classic pairing of the iPhone.

## Update 2026-12-18: the driver program (`gocsdk_zj`) does have MAP

The open question above was settled read-only: `/system/bin/gocsdk_zj` (and `gocsdk_lt`) were
copied off the unit with `adb pull` and searched with `strings`. Nothing on the unit was changed.

- The service `gocsdk_zj` runs as root (init service `gocsdk_zj`), drives the Realtek chip and
  serves clients.
- It has a message (MAP client) side that the QF app never uses:
  - commands `MSG_LIST_INBOX`, `MSG_LIST_SENT`, `MSG_LIST_DELETED`, `MSG_GET` and
    `SET_PROFILE_ENABLED`;
  - events `IND_MSG_LIST`, `IND_MSG_TEXT`, `IND_PROFILE_ENABLED`;
  - the state `BT_STATE_DISABLING_MAP` and the bMessage marker `BMSG`.
- Each of these named commands is parsed with a pattern like `^NAME[ ]*=[ ]*([^ ]+)`, so it is a
  text command protocol (`NAME=arg`). That is separate from the `AT#xx` codes the QF app sends on
  `/dev/goc_serial`.
- Clients reach it on two Unix sockets: `/dev/socket/goc_control` and `/dev/socket/goc_data`.
  Both are `srw-rw-rw-`, labelled `u:object_r:socket_device:s0`, and both are listening.
- SELinux on this unit is **Permissive**, so an ordinary app could connect to them.
- `/data/goc/bt_conf.ini` holds only the pair list and the last device. There is no profile
  switch in it.

Verdict: **likely feasible, unproven.** The chip driver can probably list and read messages over
MAP. Whether it can also send is unknown: no send-message command name was found. The iPhone
will only offer message access once the car side opens a MAP connection. A `MSG_LIST_INBOX`
request (or enabling the profile with `SET_PROFILE_ENABLED`) should be what triggers that.

The next experiment touches the device: connect to `/dev/socket/goc_control` and send one
harmless query, then `MSG_LIST_INBOX`. Run it with the phone connected and parked, and watch the
driver's replies and the phone. This needs the owner's go-ahead, because it talks to the live
Bluetooth driver and could drop the phone's link until Bluetooth restarts.

## Update 2026-12-18 (on-device test): MAP is not implemented in this driver build

The owner approved this test. It ran parked, with the iPhone connected.

- `/system/suding_config.ini` maps each command name to its `AT#` code: `INQUIRY_VERSION_DATE = MY`,
  `MSG_LIST_INBOX = YI`, `MSG_LIST_SENT = YS`, `MSG_LIST_DELETED = YD`. The file's header says
  commands without a `:::` description are not supported, and the three MSG lines have none.
  The file defines no message event (`IND_MSG_*`).
- The sockets `/dev/socket/goc_control` and `goc_data` (reached with `adb forward ...
  localfilesystem:`) accepted connections. They never answered, and `AT#` lines sent on them were
  never logged as commands.
- `/dev/goc_serial`, the app's channel, does work. The driver logs each command
  (`D/sd [command:]AT#..`), and the QF app logs each reply (`SuDingBTModule8761 read from ext bt
  module cmd = ..`).
  - `AT#MY` was handled (`ON_INQUIRY_VERSION_DATE`). It answered `MWSD816_2026:05:29:15:21:58`,
    then `OK`.
  - `AT#YI` was received (`[command:]AT#YI`), then nothing: no handler, no reply, in 12 s.
- The driver's handler list (131 `ON_*` names) has no MSG or profile-enable handler. The message
  strings are leftovers.
- The phone stayed connected throughout. The adb forwards were removed afterwards.

**Verdict: not feasible.** Neither the vendor app nor this driver build can read or send phone texts.
The remaining route is ANCS (iPhone notifications) over Bluetooth LE. That would use the head
unit's own Android radio (`K706`), which is a separate controller from the phone-link chip and is
already used for LE scans.
