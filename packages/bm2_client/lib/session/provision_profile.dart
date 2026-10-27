/// What a [NodeSession] sends between the boot prompt and READY.
///
/// Cart Dash addition (not in the BM2 app). BM2's own session hard-codes
/// `json on`, `log debug`, `identity`, `status`, `peers`; that sequence is
/// [ProvisionProfile.bm2App] and stays the default, so the ported parity
/// tests run unchanged. Cart Dash provisions with [ProvisionProfile.cartDash]
/// (docs/specs/relay-box-and-mesh-integration.md §4.1).
library;

/// One provisioning command after `identity`. [json] steps run under the
/// JSON-drift watchdog (prose where JSON was expected: resend `json on`,
/// retry once, then treat as a reboot); prose steps (`ble` has no JSON
/// shape) only have to complete.
class ProvisionStep {
  const ProvisionStep(this.command, {this.json = true});
  final String command;
  final bool json;

  @override
  String toString() => 'ProvisionStep($command${json ? '' : ', prose'})';
}

/// The provisioning sequence: [setup] (plain commands, before `identity`),
/// then `identity` (always: the own id is required), then [seed].
class ProvisionProfile {
  const ProvisionProfile({required this.setup, required this.seed});

  /// The BM2 phone app's own sequence (`node_session.dart` at c63d0f1).
  static const bm2App = ProvisionProfile(
    setup: ['json on', 'log debug'],
    seed: [ProvisionStep('status'), ProvisionStep('peers')],
  );

  /// Cart Dash's relay box: `log info` (fewer log lines spliced into JSON
  /// replies), then the facts the head unit checks before READY: `status`,
  /// the BLE console posture (`ble`, prose) and the declared relay roles.
  static const cartDash = ProvisionProfile(
    setup: ['json on', 'log info'],
    seed: [
      ProvisionStep('status'),
      ProvisionStep('ble', json: false),
      ProvisionStep('control gpio list'),
    ],
  );

  /// Plain commands before `identity`; `json on` must come first. Never
  /// `json save` (it would persist JSON mode for every other console).
  final List<String> setup;

  /// Commands after `identity`; their results are kept on the session
  /// (`NodeSession.provisioned`).
  final List<ProvisionStep> seed;

  /// Every command this profile sends, in order.
  List<String> get commands => [
    ...setup,
    'identity',
    for (final s in seed) s.command,
  ];
}
