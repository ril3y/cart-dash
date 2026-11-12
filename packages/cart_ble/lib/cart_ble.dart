/// Cart Dash's Bluetooth side of the Lester charger: [ChargerBle] (adapter
/// state, scan, the chosen charger) and the opaque `ChargerConnector` it
/// hands to cart_core for charger `live`. Only plain values leave this
/// package; the transport stays inside cart_core.
library;

export 'src/charger_ble.dart';
