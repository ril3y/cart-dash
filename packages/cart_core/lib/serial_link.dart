/// The transport seam for an app-provided controller link (EXCAR `live`).
///
/// The FTDI cable is reached through a Flutter USB plugin, so the link
/// itself has to live in the app; it needs the [SerialLink] interface it
/// implements and the read-only frame guard every real link runs before a
/// byte goes out. Those come from here, so the app never depends on or
/// imports the driver package (spec 5.4 rule 4; `import_boundary_test`).
///
/// Only the byte-pipe interface and the guard: nothing here can build a
/// controller, send a command or read a value. Wrap the link in a
/// [SerialConnector] and hand it to `CartCore.create(serialConnector: ...)`.
library;

export 'package:excar_driver/excar_driver.dart'
    show
        SerialLink,
        RxBuffer,
        assertReadOnlyFrame,
        ForbiddenFrameException,
        TuningWriteLink,
        ExcarWriteUnavailable;
// The one narrow write (drive modes): a link built with writes enabled may
// implement TuningWriteLink and must check every frame with
// assertTuningWriteFrame. Nothing here can build a frame.
export 'package:excar_protocol/tuning_write.dart'
    show TuningWriteFrame, assertTuningWriteFrame, TuningWriteRefused;

export 'src/cart_core.dart'
    show SerialConnector, SerialLinkAbsentException, SerialLinkSetupFailed;
