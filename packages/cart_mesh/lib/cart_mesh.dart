/// Cart Dash's Flutter side of the relay box: the USB transport to its BM2
/// console and the opaque [usbMeshConnector] for `CartCore.create`
/// (docs/specs/relay-box-and-mesh-integration.md §4.2).
///
/// Only plain values leave this package; the transport stays inside
/// cart_core. USB is the only link: the box is wired to a head-unit USB
/// port and never reached over BLE (owner, 2026-10-27).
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
