import 'dart:async';

import 'package:cart_setup/cart_setup.dart';
import 'package:cart_usb/cart_usb.dart';
import 'package:flutter/material.dart';

import '../controller/controller_cables.dart';

/// Returns the draft choice. Only the backend opens ports, after Apply.
Future<CableChoice?> showControllerCablePicker(
        BuildContext context, CableChoice selected,
        {Widget Function(Widget child)? wrap}) =>
    showDialog<CableChoice>(
        context: context,
        builder: (context) {
          final dialog = Dialog(
            child: SizedBox(
              width: 540,
              height: 450,
              child: ControllerCablePicker(
                  selected: selected,
                  loadDevices: CartUsb.instance.devices,
                  attachments: CartUsb.instance.attachments,
                  onSelected: (c) => Navigator.pop(context, c)),
            ),
          );
          return wrap?.call(dialog) ?? dialog;
        });

class ControllerCablePicker extends StatefulWidget {
  const ControllerCablePicker(
      {super.key,
      required this.selected,
      required this.loadDevices,
      required this.attachments,
      required this.onSelected});
  final CableChoice selected;
  final Future<List<UsbDeviceInfo>> Function() loadDevices;
  final Stream<(int, bool)> attachments;
  final ValueChanged<CableChoice> onSelected;
  @override
  State<ControllerCablePicker> createState() => _ControllerCablePickerState();
}

class _ControllerCablePickerState extends State<ControllerCablePicker> {
  List<UsbDeviceInfo> _devices = const [];
  Object? _error;
  bool _loading = true;
  int _request = 0;
  late StreamSubscription<(int, bool)> _events;

  @override
  void initState() {
    super.initState();
    _listen();
    unawaited(_refresh());
  }

  void _listen() {
    _events = widget.attachments.listen((_) => _refresh(), onError: (Object e) {
      if (!mounted) return;
      ++_request;
      setState(() {
        _devices = [];
        _loading = false;
        _error = e;
      });
    });
  }

  @override
  void didUpdateWidget(ControllerCablePicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachments != widget.attachments) {
      unawaited(_events.cancel());
      _listen();
      unawaited(_refresh());
    } else if (oldWidget.loadDevices != widget.loadDevices) {
      unawaited(_refresh());
    }
  }

  Future<void> _refresh() async {
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
      _devices = [];
    });
    try {
      final devices = await widget.loadDevices();
      if (!mounted || request != _request) return;
      setState(() {
        _devices = devices;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    unawaited(_events.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selection = widget.selected;
    final selectedDevice = selectControllerCable(_devices, selection);
    return Column(children: [
      ListTile(
        title: const Text('Controller cable'),
        subtitle: const Text(
            'Android may ask for USB access when the dash connects.'),
        trailing: IconButton(
            tooltip: 'Refresh USB devices',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh)),
      ),
      Expanded(
        child: ListView(children: [
          ListTile(
            title: const Text('Automatic'),
            subtitle: const Text('Use the FTDI FT232 controller cable.'),
            selected: selection is AutoCable,
            trailing: selection is AutoCable ? const Icon(Icons.check) : null,
            onTap: () => widget.onSelected(const AutoCable()),
          ),
          if (selection is UsbCable &&
              !_loading &&
              _error == null &&
              selectedDevice.device == null)
            ListTile(
                title: Text(
                    'Saved cable: ${selection.product ?? UsbCable(vid: selection.vid, pid: selection.pid)}'),
                subtitle: Text([
                  if (selection.serial != null) 'Serial ${selection.serial}',
                  selectedDevice.message
                ].join(' · '))),
          if (_loading)
            const LinearProgressIndicator()
          else if (_error != null)
            ListTile(
                title: const Text('Could not list USB devices'),
                subtitle: Text(_error.toString()))
          else if (_devices.isEmpty)
            const ListTile(title: Text('No USB devices connected'))
          else
            for (final row in classifyUsbDevices(_devices))
              ListTile(
                key: ValueKey(row.device.id),
                title: Text(row.pin.product ??
                    'Name shown after USB access is allowed'),
                subtitle: Text([
                  '${UsbCable(vid: row.pin.vid, pid: row.pin.pid)} · ${row.chip.label}',
                  if (row.pin.serial != null) 'Serial ${row.pin.serial}',
                  if (row.automatic) 'Auto',
                  if (row.match.device == null) row.match.message,
                ].join(' · ')),
                enabled: row.match.device != null,
                selected: selection is UsbCable &&
                    selectedDevice.device == row.device,
                trailing:
                    selection is UsbCable && selectedDevice.device == row.device
                        ? const Icon(Icons.check)
                        : null,
                onTap: row.match.device == null
                    ? null
                    : () => widget.onSelected(row.pin),
              ),
        ]),
      ),
    ]);
  }
}
