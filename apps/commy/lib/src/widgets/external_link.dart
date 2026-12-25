import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/widgets/toast_messenger.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens a user-tapped link in another application. Neither an exception
/// nor a declined launch should disclose the address to a toast or a log.
Future<void> openExternalLink(BuildContext context, Uri url) async {
  try {
    if (await canLaunchUrl(url) &&
        await launchUrl(url, mode: LaunchMode.externalApplication)) {
      return;
    }
  } on Exception {
    // The launcher may include the URL in the platform error.
  }
  if (context.mounted) {
    ToastMessenger.show(
      context,
      message: Translations.of(context).common.linkFailed,
      tone: CommyTone.error,
      icon: CommyIcons.warning,
    );
  }
}
