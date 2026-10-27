/// Cart Dash's Flutter side of the relay box: the USB transport to its BM2
/// console and the opaque [usbMeshConnector] for `CartCore.create`
/// (docs/specs/relay-box-and-mesh-integration.md §4.2).
///
/// Only plain values leave this package; the transport stays inside
/// cart_core. The BLE (Nordic UART) transport is a follow-up: the box's
/// BLE console has open firmware bugs (bench 2026-10-27).
library;

export 'src/usb_node_transport.dart'
    show
        kRelayBoxProductId,
        kRelayBoxVendorId,
        usbMeshConnector,
        UsbBoxDevice,
        UsbBoxHost,
        UsbBoxPort,
        UsbNodeTransport;
