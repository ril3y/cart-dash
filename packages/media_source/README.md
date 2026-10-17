# media_source

The Media app's backend, kept out of `cart_core` (it is not vehicle data).

- `MediaSource`: a `ValueListenable<MediaState>` (track, position, playing,
  phones, volume) plus play/pause/next/previous, volume and "add phone".
- `SimMediaSource`: fake tracks whose position ticks once a second while
  playing, a fake paired-phones list, and an "add phone" that only explains
  that pairing is simulated.

Real Android backend (later): phone audio arrives over classic Bluetooth
(A2DP sink + AVRCP) through the head unit's own Bluetooth stack; the dash
reads and controls it through Android MediaSession
(`MediaSessionManager` with a notification listener). Not BLE.
