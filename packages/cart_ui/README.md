# cart_ui

Cart Dash design system. Widgets take plain values; nothing here reads the
vehicle bus or imports a driver.

- `CartPalette.day` (light first: #ECECEC background, near-black ink, Atlas
  blue #4BB3E6 accent) and `CartPalette.night` (the same layout on
  charcoal). Green = charge/regen, amber = real warnings/alarms, red =
  faults only.
- `CartType`: Montserrat 400-800 with tabular lining figures (bundled, SIL
  OFL 1.1, `fonts/OFL-Montserrat.txt`). `speed` is the 132 px arch number;
  everything that can be on screen while moving is 24 px or more.
- Car stage: `GroundGrid` (painted perspective wireframe ground),
  `StageArch` (rounded-top frame fading downward, with a label gap and an
  optional rising fill), `ContactShadow`, `GearCircle`.
- Controls: `CartTile` (soft rounded tile, tappable things only),
  `HoldToConfirmButton`, `VolumeSlider` (vertical), `PageDots`,
  `BatteryGlyph`.
- Values: `ValueText` (stale = greyed, null = em dash), `SmoothNumber`
  (eases 10 Hz bus values), `PhaseTrack`, `Sparkline` (fl_chart).
- Art: `CartArtFrame`, `RecolorableImage` (mask x colour, multiply),
  `HeadlightGlow`, `UnderGlow`, `PackSlab`, `ChargePortGlow`,
  `CartSilhouette` (vector fallback).

`flutter test` includes a component sheet golden in day and night.
