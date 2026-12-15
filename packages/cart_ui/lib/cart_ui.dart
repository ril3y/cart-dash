/// Cart Dash design system.
///
/// - [CartPalette] (light first, with a matching dark palette) and
///   [CartType] (Montserrat, tabular figures), provided by [CartTheme].
/// - The car stage: [GroundGrid], [StageArch], [GearCircle], cart art.
/// - [ThemePack]s: Classic (the grid floor) and Island (sky, sea and sand
///   lit by the sun's elevation, [IslandScene]); [SunArc] and [MoonGlyph].
/// - Widgets take plain values; nothing here reads the vehicle bus or
///   imports a driver.
library;

export 'src/basics.dart';
export 'src/cached_paint.dart';
export 'src/cart_art.dart';
export 'src/gauges.dart';
export 'src/hold_to_confirm.dart';
export 'src/island_scene.dart';
export 'src/pack_slab.dart';
export 'src/sky_art.dart';
export 'src/smooth.dart';
export 'src/sparkline.dart';
export 'src/stage.dart';
export 'src/stage_bar.dart';
export 'src/synthwave_scene.dart';
export 'src/theme_file.dart';
export 'src/theme_pack.dart';
export 'src/time_series_chart.dart';
export 'src/tokens.dart';
