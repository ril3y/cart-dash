# location_source

Where Cart Dash's GPS position comes from. Pure Dart: `cart_core`'s
`GpsBusSource` mirrors a source onto the vehicle bus as `gps.*`.

- `LocationSource`: a stream of `LocationFix` (lat, lon, heading, speed,
  accuracy, altitude, time); `null` means the fix was lost.
- `SimLocationSource`: drives a closed demo loop (`kSimLoopM`, about
  1.1 km of winding path around a made-up centre, nobody's home) at a speed
  from a callback; `cart_core` passes `drive.speed_mph`. Reverse counts as
  forward along the loop. `hasFix = false` drops the fix for demos.
- `distanceM`, `bearingDeg`, `offsetM`: small geodesy helpers.

The head-unit source (`AndroidLocationSource`, geolocator over Android's
LocationManager GPS_PROVIDER) lives in the app, since it needs Flutter
plugins.

Privacy: sources hand fixes to `cart_core` only; nothing here logs or
sends a position.
