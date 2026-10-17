# cart_ui

Cart Dash design system. Widgets take plain values; nothing here reads the
vehicle bus or imports a driver.

- `CartPalette.night` (charcoal #0E0F11 / #16181B) and `CartPalette.day`
  (high-contrast light for sun); one cool accent, green = charge/regen,
  amber = derate/alarms, red = faults only. `CartPalette.stage` is the
  always-dark backdrop for cart renders.
- `CartType`: Inter / Inter Display with tabular figures (bundled, SIL OFL
  1.1, `fonts/OFL-Inter.txt`).
- Widgets: `CartPanel`, `ValueText` (stale = greyed, null = em dash),
  `StatTile`, `StatusChip`, `LimitChip`, `SourceBadge`, `DockButton`,
  `PowerBar` (centred on zero), `GearSelector`, `PhaseTrack`,
  `HoldToConfirmButton`, `Sparkline` (fl_chart), `PackSlab`,
  `CartArtFrame`, `RecolorableImage` (mask x colour, multiply),
  `HeadlightGlow`, `UnderGlow`, `CartSilhouette` (vector fallback).

`flutter test` includes a component sheet golden in day and night.
