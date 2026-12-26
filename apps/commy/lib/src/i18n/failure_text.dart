import 'dart:io';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/router/app_routes.dart';
import 'package:commy_data/commy_data.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter/foundation.dart';

/// Turns a [CommyFailure] into the three things an error screen owes the user.
///
/// docs/05-ux-flows.md is blunt about it: "Ошибка без пути к диагностике —
/// недоделанная ошибка". So every variant here carries a sentence in plain
/// language, a labelled action, and — unless the action already goes there —
/// a route to the logs.
///
/// The mapping keys off [CommyFailure.code], which is documented as stable, so
/// a translation never breaks because a class was renamed.
@immutable
class FailureText {
  /// Creates the description.
  const FailureText({
    required this.message,
    required this.actionLabel,
    required this.action,
    required this.retryable,
  });

  /// Describes [failure] in the currently selected language.
  factory FailureText.of(CommyFailure failure, Translations t) {
    final errors = t.error;
    return switch (failure) {
      // A panel that answered with 403 or 404 is not "not answering": it
      // answered, and it said no. The old single sentence sent the user to
      // check their connection when the thing to check is the subscription —
      // expired, revoked, or over its device limit, which is what a Remnawave
      // panel returns a 403 for. The status is already in the failure; only
      // the sentence was throwing it away.
      SubscriptionUnreachableFailure(
        cause: HttpTransportError(
          kind: HttpTransportError.kindStatus,
          statusCode: final int status,
        ),
      )
          when status >= 400 && status < 500 =>
        FailureText(
          message: errors.subscriptionRefused.message(status: status),
          actionLabel: errors.subscriptionRefused.action,
          action: FailureAction.retry,
          retryable: failure.retryable,
        ),
      // A 5xx is the server's own trouble — a panel being restarted, nginx in
      // front of a backend that is down, a Cloudflare 52x. It says nothing
      // about the subscription, and "it may be revoked" sent the user to
      // support, or to delete and re-add it, over an outage.
      SubscriptionUnreachableFailure(
        cause: HttpTransportError(
          kind: HttpTransportError.kindStatus,
          statusCode: final int status,
        ),
      )
          when status >= 500 =>
        FailureText(
          message: errors.subscriptionServerError.message(status: status),
          actionLabel: errors.subscriptionServerError.action,
          action: FailureAction.retry,
          retryable: failure.retryable,
        ),
      // A certificate the platform refused is not a server that is silent,
      // and retrying the same handshake gives the same answer. The two causes
      // the user can tell apart are the device clock and the panel itself;
      // the logs carry the platform's own reason.
      SubscriptionUnreachableFailure(
        cause: HttpTransportError(kind: HttpTransportError.kindCertificate),
      ) =>
        FailureText(
          message: errors.subscriptionCertificate.message,
          actionLabel: errors.subscriptionCertificate.action,
          action: FailureAction.openLogs,
          retryable: failure.retryable,
        ),
      // Refused, not failed: the panel sent the fetch from https to plain
      // http, where the token and the servers would travel in the clear.
      // Retrying gets the same redirect; typing the http address is the
      // user's own call to make.
      SubscriptionUnreachableFailure(
        cause: HttpTransportError(
          kind: HttpTransportError.kindInsecureRedirect,
        ),
      ) =>
        FailureText(
          message: errors.subscriptionInsecureRedirect.message,
          actionLabel: errors.subscriptionInsecureRedirect.action,
          action: FailureAction.openLogs,
          retryable: failure.retryable,
        ),
      // A loop past the redirect limit, a 3xx with no usable Location, or a
      // Location in a scheme we do not fetch. The panel answered, so "not
      // answering" with a retry was wrong twice over: the retry follows the
      // same redirects to the same end.
      SubscriptionUnreachableFailure(
        cause: HttpTransportError(kind: HttpTransportError.kindRedirect),
      ) =>
        FailureText(
          message: errors.subscriptionRedirect.message,
          actionLabel: errors.subscriptionRedirect.action,
          action: FailureAction.openLogs,
          retryable: failure.retryable,
        ),
      SubscriptionUnreachableFailure() => FailureText(
          message: errors.subscriptionUnreachable.message,
          actionLabel: errors.subscriptionUnreachable.action,
          action: FailureAction.retry,
          retryable: failure.retryable,
        ),
      SubscriptionMalformedFailure() => FailureText(
          message: errors.subscriptionMalformed.message,
          actionLabel: errors.subscriptionMalformed.action,
          action: FailureAction.openLogs,
          retryable: failure.retryable,
        ),
      UnsupportedProtocolFailure(:final scheme) => FailureText(
          message: errors.unsupportedProtocol.message(scheme: scheme),
          actionLabel: errors.unsupportedProtocol.action,
          action: FailureAction.openLogs,
          retryable: failure.retryable,
        ),
      ConfigInvalidFailure() => FailureText(
          message: errors.configInvalid.message,
          actionLabel: errors.configInvalid.action,
          action: FailureAction.openConfig,
          retryable: failure.retryable,
        ),
      PermissionDeniedFailure() => FailureText(
          message: errors.permissionDenied.message,
          actionLabel: errors.permissionDenied.action,
          action: FailureAction.retry,
          retryable: failure.retryable,
        ),
      HelperUnavailableFailure() => FailureText(
          message: errors.helperUnavailable.message,
          actionLabel: errors.helperUnavailable.action,
          action: FailureAction.retry,
          retryable: failure.retryable,
        ),
      CoreCrashedFailure() => FailureText(
          message: errors.coreCrashed.message,
          actionLabel: errors.coreCrashed.action,
          action: FailureAction.openLogs,
          retryable: failure.retryable,
        ),
      StorageFailure() => FailureText(
          message: errors.storage.message,
          actionLabel: errors.storage.action,
          action: FailureAction.retry,
          retryable: failure.retryable,
        ),
      // Never a trip to the logs: nothing about a backup is logged (R3), and
      // every answer here is something the user does in the sheet itself —
      // type the password again, or pick another file.
      BackupFailure(:final problem) => FailureText(
          message: switch (problem) {
            BackupProblem.tunnelActive => errors.backup.tunnelActive,
            BackupProblem.notABackup => errors.backup.notABackup,
            BackupProblem.newerVersion => errors.backup.newerVersion,
            BackupProblem.wrongPassword => errors.backup.wrongPassword,
            BackupProblem.unreadable => errors.backup.unreadable,
          },
          actionLabel: failure.retryable
              ? errors.backup.retry
              : errors.backup.pickAnother,
          action: FailureAction.retry,
          retryable: true,
        ),
      // A file that could not be read is not a mystery, and it is the one
      // failure the user can fix without leaving the sheet: the pick worked,
      // the read threw. "Something went wrong" plus a trip to the logs was
      // hiding a sentence the app already had -- and hiding the obvious next
      // step, which is to choose another file.
      UnknownFailure(cause: FileSystemException()) => FailureText(
          message: t.import.file.unreadable,
          actionLabel: t.common.retry,
          action: FailureAction.retry,
          // Not [failure.retryable]: that answers "can the same call work
          // again", and the call this offers is a new pick, not the same one.
          retryable: true,
        ),
      UnknownFailure() => FailureText(
          message: errors.unknown.message,
          actionLabel: errors.unknown.action,
          action: FailureAction.openLogs,
          retryable: failure.retryable,
        ),
    };
  }

  /// One sentence, in the user's language, with no jargon and no stack trace.
  final String message;

  /// What the button next to [message] says.
  final String actionLabel;

  /// What the button next to [message] does.
  final FailureAction action;

  /// Whether repeating the same call can plausibly work.
  final bool retryable;

  /// Whether a second, quieter "open the logs" link is still needed.
  ///
  /// False only when the primary action already lands in diagnostics — two
  /// buttons to the same screen is noise.
  bool get needsLogRoute => action != FailureAction.openLogs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FailureText &&
          other.message == message &&
          other.actionLabel == actionLabel &&
          other.action == action &&
          other.retryable == retryable;

  @override
  int get hashCode => Object.hash(message, actionLabel, action, retryable);

  @override
  String toString() => 'FailureText($message, ${action.name})';
}

/// What the button on an error banner does.
enum FailureAction {
  /// Call the same thing again.
  retry,

  /// Go to the log tab.
  openLogs,

  /// Go to the generated-config tab.
  openConfig;

  /// The route this action navigates to, or `null` when it retries in place.
  String? get route => switch (this) {
        FailureAction.retry => null,
        FailureAction.openLogs => AppRoutes.diagnosticsLogs,
        FailureAction.openConfig => AppRoutes.diagnosticsConfig,
      };
}
