import 'dart:typed_data';

import 'package:commy_domain/commy_domain.dart';

/// Offers the finished [bytes] to the system's save dialog. Returns true for
/// a saved file, false when the user cancels or a failure on a platform error.
typedef DocumentWriter = Future<Result<bool, CommyFailure>> Function({
  required String fileName,
  required Uint8List bytes,
  required String dialogTitle,
});
