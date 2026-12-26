import 'package:commy_domain/src/core/failure.dart';
import 'package:commy_domain/src/core/result.dart';
import 'package:commy_domain/src/entities/connection_info.dart';
import 'package:commy_domain/src/ports/core_client.dart';

/// Asks the running core to close exactly the flow the user inspected.
class CloseConnectionUseCase {
  /// Creates the use case.
  const CloseConnectionUseCase({required this.core});

  /// The current local tunnel.
  final CoreClient core;

  /// A false value means the captured flow is no longer available.
  Future<Result<bool, CommyFailure>> call(ConnectionInfo snapshot) async {
    if (snapshot.id.trim().isEmpty ||
        snapshot.start.millisecondsSinceEpoch <= 0) {
      return const Ok(false);
    }
    try {
      final submitted = await core.closeConnection(
        id: snapshot.id,
        start: snapshot.start,
      );
      return Ok(submitted);
    } on Object catch (error, stackTrace) {
      return Err(CommyFailure.fromCaught(error, stackTrace));
    }
  }
}
