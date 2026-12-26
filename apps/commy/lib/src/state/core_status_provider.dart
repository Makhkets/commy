import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Live status straight from the core.
final coreStatusProvider = StreamProvider<TunnelStatus>((ref) {
  return ref.watch(coreClientProvider).status;
});
