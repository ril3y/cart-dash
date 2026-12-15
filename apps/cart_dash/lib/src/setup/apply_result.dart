import 'package:cart_log/cart_log.dart';

enum SetupApplyStatus { applied, blocked, stale, failed, restartRequired }

/// A receipt means the request reached durable storage, including when
/// runtime activation failed and the saved setup needs a fresh start.
class SetupApplyResult {
  const SetupApplyResult(this.status, {this.receipt, this.reason});

  final SetupApplyStatus status;
  final SetupReceipt? receipt;
  final String? reason;
}
