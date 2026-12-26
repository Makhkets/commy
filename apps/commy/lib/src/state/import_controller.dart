import 'dart:convert';
import 'dart:io';

import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy/src/di/use_case_providers.dart';
import 'package:commy/src/state/failure_log.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Importing: paste, subscription, QR, file.
///
/// One controller for all four because they end in the same two places — the
/// node repository and the same result panel — and because the failure of any
/// of them has to keep the sheet open with the input intact
/// (docs/05-ux-flows.md, scenario 1).
final importControllerProvider =
    NotifierProvider<ImportController, ImportState>(ImportController.new);

/// One read for the first-run offer or the import sheet. The raw clipboard
/// leaves provider state when the last visible consumer goes away.
final FutureProvider<ClipboardPreview> clipboardPreviewProvider =
    FutureProvider.autoDispose<ClipboardPreview>((ref) async {
  final result = await ref.read(clipboardProvider).read();
  if (!ref.mounted) {
    return ClipboardPreview.empty;
  }
  final text = result.valueOrNull?.trim() ?? '';
  if (text.isEmpty) {
    return ClipboardPreview.empty;
  }
  final parser = ref.read(linkParserProvider);
  // The preview needs an exact count. Parsing once avoids decoding a large
  // base64 clipboard on the UI isolate just to decide whether to parse it.
  final resultFromParser = await parser.parse(text);
  final parsed = resultFromParser.valueOrNull ?? ParseOutcome.empty;
  if (!parsed.hasNodes) {
    return ClipboardPreview.empty;
  }
  return ClipboardPreview(
    text: text,
    nodeCount: parsed.nodes.length,
    protocol: parsed.nodes.first.protocol,
  );
});

/// A parseable link sitting in the clipboard.
@immutable
class ClipboardPreview {
  /// Creates the preview.
  const ClipboardPreview({
    required this.text,
    required this.nodeCount,
    this.protocol,
  });

  /// Nothing useful was in the clipboard.
  static const ClipboardPreview empty = ClipboardPreview(
    text: '',
    nodeCount: 0,
  );

  /// The raw clipboard text.
  ///
  /// It holds credentials. It is shown truncated and never logged.
  final String text;

  /// How many servers the parser found in it.
  final int nodeCount;

  /// The protocol of the first one, for the `1 ссылка vless` line.
  final Protocol? protocol;

  /// Whether there is anything worth offering.
  bool get hasContent => nodeCount > 0;

  /// A one-line, host-only rendering safe to put on screen.
  String get redacted => Redact.link(text);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ClipboardPreview &&
          other.text == text &&
          other.nodeCount == nodeCount &&
          other.protocol == protocol;

  @override
  int get hashCode => Object.hash(text, nodeCount, protocol);

  @override
  String toString() => 'ClipboardPreview($nodeCount nodes)';
}

/// Where an import got to.
@immutable
class ImportState {
  /// Creates the state.
  const ImportState({
    this.isBusy = false,
    this.outcome,
    this.failure,
    this.updatedExisting = false,
    this.panelNotices = const <String>[],
    this.failedSubscriptions = 0,
    this.routingProfile,
  });

  /// Nothing has been tried.
  static const ImportState idle = ImportState();

  /// A parse or a download is running.
  final bool isBusy;

  /// What the last successful import produced.
  final ParseOutcome? outcome;

  /// What the last import failed with.
  final CommyFailure? failure;

  /// What the panel sent in place of servers, in its own words.
  ///
  /// A panel that will not serve this client answers with one entry addressed
  /// at nowhere and the reason where a name goes. The sheet has to say it:
  /// "no servers found, check your link" is the wrong advice when the link
  /// was fine and the panel simply refused.
  final List<String> panelNotices;

  /// Whether the last import landed on a subscription the user already had.
  ///
  /// The sheet says so. Without it, adding a panel a second time looked
  /// exactly like adding it a first time, and the card the user was looking
  /// for was the one already on the list.
  final bool updatedExisting;

  /// How many subscriptions of a batch could not be added.
  ///
  /// Only a batch sets it ([ImportController.importBatch]): one scanned code
  /// that fails is the import's [failure], but five codes of which two fail
  /// still brought in what the other three hold, and the sheet has to say
  /// both. Why each one failed is in the log.
  final int failedSubscriptions;

  /// A routing profile from a shared `commy://routing/` link, waiting for the
  /// user to add it (D11). Nothing is changed until they do: a link from a
  /// chat must not rewrite someone's routing on a tap.
  final RoutingProfile? routingProfile;

  /// Whether there is anything for the result panel to show.
  bool get hasResult =>
      outcome != null || failure != null || routingProfile != null;

  /// Whether the last import stored at least one server.
  bool get succeeded => (outcome?.nodes.length ?? 0) > 0;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ImportState &&
          other.isBusy == isBusy &&
          other.outcome == outcome &&
          other.failure == failure &&
          other.updatedExisting == updatedExisting &&
          other.failedSubscriptions == failedSubscriptions &&
          other.routingProfile == routingProfile &&
          other.panelNotices.length == panelNotices.length &&
          other.panelNotices.join() == panelNotices.join();

  @override
  int get hashCode => Object.hash(
        isBusy,
        outcome,
        failure,
        updatedExisting,
        failedSubscriptions,
        routingProfile,
        Object.hashAll(panelNotices),
      );

  @override
  String toString() => 'ImportState(busy: $isBusy, $outcome, $failure)';
}

/// Runs the four import paths.
class ImportController extends Notifier<ImportState> {
  /// Tag on the log lines this controller writes.
  static const String logTag = 'import';

  /// Extensions the file picker offers.
  static const List<String> configExtensions = <String>[
    'json',
    'yaml',
    'yml',
    'txt',
    'conf',
  ];

  /// The import still allowed to write its result here.
  ///
  /// A subscription download takes seconds, and the sheet that started it can
  /// be dismissed in the middle of one — by the scrim, the drag handle or the
  /// back gesture, none of which stop the request. The route's end clears the
  /// controller (`ImportSheet.present` calls [reset]), and a result landing
  /// after that clear used to write itself straight back in: a report with
  /// nothing left on screen to draw it, sitting here until the next sheet
  /// opened on it.
  ///
  /// So every import takes a ticket when it starts and [reset] burns whatever
  /// is outstanding. A result on a burnt ticket is dropped, not queued: the
  /// servers it stored are on the home screen either way, and the only thing
  /// lost is a report the user walked away from. Nothing burns a ticket while
  /// the sheet that owns it is still open, which is the other half of the
  /// rule — an import running in a sheet the user is looking at always lands.
  int _ticket = 0;

  @override
  ImportState build() {
    // A rebuild is the same event as a [reset] for anything in flight: the
    // state it was going to land on is not there any more.
    _ticket++;
    return ImportState.idle;
  }

  /// Whether a start has to be refused because one is already running.
  ///
  /// Every way into this controller is a gesture — the paste button, the
  /// subscription sheet's "add", the clipboard card, a scanned code, a picked
  /// file, paste-and-connect on the first-run view — and a second gesture
  /// inside the same frame is not a second intention. It is one tap counted
  /// twice: `CommyButton.isLoading` stops taps only from the frame *after*
  /// [_begin] sets it, so a double tap slipped through the gap and asked the
  /// user's own panel for the same document twice, on a product whose whole
  /// promise is that it talks to that panel only when asked. The ticket in
  /// [_publish] hid it — the first result was discarded and the second drawn,
  /// so the screen looked right while two requests had gone out.
  ///
  /// Refusing the second start rather than the first is deliberate: the first
  /// is the one the user is already watching a spinner for.
  bool get _alreadyRunning => state.isBusy;

  /// Parses [input] and stores whatever it holds.
  ///
  /// Returns the id of the first imported server so the caller can select it
  /// and connect without a second round trip through the database.
  Future<String?> importText(String input) async {
    if (_alreadyRunning || input.trim().isEmpty) {
      return null;
    }
    // A shared routing profile is not a server: it is offered on the sheet
    // and only applied when the user says so.
    if (RoutingProfileLink.matches(input)) {
      final ticket = _begin();
      final profile = RoutingProfileLink.decode(
        input,
        id: ref.read(idGeneratorProvider).newId(),
      );
      _publish(
        ticket,
        profile == null
            ? const ImportState(
                failure: SubscriptionMalformedFailure('routing profile link'),
              )
            : ImportState(routingProfile: profile),
      );
      return null;
    }
    // Another client's import link — "Add to Happ", "Import to sing-box" on
    // a panel's page — carries a subscription inside. The scheme is
    // registered, so the tap lands here; the link parser knows none of these.
    // Its name is the page's, not the user's: a hint the panel's own title
    // outranks (Remnawave's stock page names every Clash button "Remnawave").
    final foreign = ForeignImportLink.unwrap(input);
    if (foreign != null) {
      return addSubscription(url: foreign.url, nameHint: foreign.name);
    }
    final subscription = subscriptionAddress(input);
    if (subscription != null) {
      return addSubscription(url: subscription);
    }
    // Or a single server inside one: `v2raytun://import/vless%3A%2F%2F…`,
    // which a panel's bot sends for a lone key. Parsed as if it were pasted.
    final inner = ForeignImportLink.innerLink(input);
    return _importText(_begin(), inner ?? input);
  }

  /// The address of a subscription, when [input] is one and nothing else.
  ///
  /// Every text-shaped way in arrives at [importText] — a link shared from a
  /// panel's bot, the clipboard offer, a pasted line, a scanned QR code — and
  /// a panel hands its subscription out as exactly such a line:
  /// `https://panel.example/sub/<token>`. The link parser refuses it, rightly,
  /// since it is not a proxy, and the import used to end on "the subscription
  /// response could not be read" without asking the panel anything. Found on
  /// the emulator by sharing the stand's subscription to the app.
  ///
  /// [HttpLinkParser.looksLikeProxy] draws the line the parser already draws:
  /// a proxy names its port and has no path; a subscription has a path, or
  /// leans on the default port.
  static Uri? subscriptionAddress(String input) {
    final text = input.trim();
    if (text.isEmpty || text.contains(_whitespace)) {
      return null;
    }
    final url = Uri.tryParse(text);
    if (url == null ||
        url.host.isEmpty ||
        (url.scheme != 'http' && url.scheme != 'https')) {
      return null;
    }
    return HttpLinkParser.looksLikeProxy(text) ? null : url;
  }

  static final RegExp _whitespace = RegExp(r'\s');

  /// Downloads [url] and stores it as a subscription.
  ///
  /// [intervalHours] is applied **after** the use case has stored the
  /// subscription, on purpose: the panel's own `profile-update-interval`
  /// header wins when it sends one, and the user's choice only fills the gap
  /// when it does not (docs/05-ux-flows.md, scenario 3).
  ///
  /// [name] is the user's own and wins over everything; [nameHint] is what
  /// another client's import link called the subscription, and only fills in
  /// when the panel sends no title (`AddSubscriptionUseCase.call`).
  Future<String?> addSubscription({
    required Uri url,
    String? name,
    String? nameHint,
    bool autoUpdate = true,
    int? intervalHours,
  }) async {
    if (_alreadyRunning) {
      return null;
    }
    final ticket = _begin();
    final result = await ref.read(addSubscriptionUseCaseProvider)(
      url: url,
      name: name,
      nameHint: nameHint,
      autoUpdate: autoUpdate,
      intervalHours: intervalHours,
    );
    if (!ref.mounted) {
      // The container went away while the download was in the air. There is
      // no logger to read, no repository to write to and no state to set, and
      // reaching for any of them from here throws into a future nobody awaits.
      return null;
    }
    final failure = result.failureOrNull;
    if (failure != null) {
      ref.read(appLoggerProvider).warn(
            'subscription import failed: ${FailureLog.describe(failure)}',
            tag: logTag,
          );
      _publish(ticket, ImportState(failure: failure));
      return null;
    }
    final synced = result.valueOrNull;
    // The interval is applied by the use case now, in the same write as the
    // rest of the subscription. It used to be a second upsert from here, and
    // only when the stored value was null — so on a second add of the same
    // panel the auto-refresh switch took and the interval beside it silently
    // did not.
    final outcome = synced?.outcome ?? ParseOutcome.empty;
    _publish(
      ticket,
      ImportState(
        outcome: outcome,
        updatedExisting: synced?.updatedExisting ?? false,
        panelNotices: synced?.panelNotices ?? const <String>[],
      ),
    );
    return outcome.nodes.isEmpty ? null : outcome.nodes.first.id;
  }

  /// Imports several scanned codes as one import.
  ///
  /// Operators hand QR codes out by the sheet — a leaflet of keys, a sticker
  /// per subscription — and scanning them one sheet at a time meant opening
  /// the scanner once per code (docs/19-commy-cloud.md, §3.1). Each payload is
  /// sorted the way [importText] sorts one: another client's link or a bare
  /// address is a subscription, fetched in turn; everything else is a link,
  /// and all the links are parsed together as one paste.
  ///
  /// One report for the lot. Subscriptions that could not be added are
  /// counted ([ImportState.failedSubscriptions]) and logged rather than
  /// turning the whole batch into a failure; only a batch that brought in
  /// nothing at all reports the first failure as the import's.
  Future<String?> importBatch(List<String> payloads) async {
    if (_alreadyRunning) {
      return null;
    }
    final items = <String>{
      for (final payload in payloads)
        if (payload.trim().isNotEmpty) payload.trim(),
    };
    if (items.isEmpty) {
      return null;
    }
    final ticket = _begin();
    final links = <String>[];
    final subscriptions = <({Uri url, String? hint})>[];
    for (final item in items) {
      final foreign = ForeignImportLink.unwrap(item);
      if (foreign != null) {
        subscriptions.add((url: foreign.url, hint: foreign.name));
        continue;
      }
      final address = subscriptionAddress(item);
      if (address != null) {
        subscriptions.add((url: address, hint: null));
        continue;
      }
      links.add(ForeignImportLink.innerLink(item) ?? item);
    }

    final parts = <ParseOutcome>[];
    CommyFailure? firstFailure;
    var failed = 0;
    var updatedExisting = false;
    final notices = <String>[];
    for (final subscription in subscriptions) {
      final result = await ref.read(addSubscriptionUseCaseProvider)(
        url: subscription.url,
        nameHint: subscription.hint,
        autoUpdate: true,
      );
      if (!ref.mounted) {
        return null;
      }
      final failure = result.failureOrNull;
      if (failure != null) {
        ref.read(appLoggerProvider).warn(
              'batch subscription import failed: '
              '${FailureLog.describe(failure)}',
              tag: logTag,
            );
        firstFailure ??= failure;
        failed++;
        continue;
      }
      final synced = result.valueOrNull;
      if (synced != null) {
        parts.add(synced.outcome);
      }
      updatedExisting = updatedExisting || (synced?.updatedExisting ?? false);
      notices.addAll(synced?.panelNotices ?? const <String>[]);
    }
    if (links.isNotEmpty) {
      final result = await ref.read(importLinksUseCaseProvider)(
        links.join('\n'),
      );
      if (!ref.mounted) {
        return null;
      }
      final failure = result.failureOrNull;
      if (failure != null) {
        ref.read(appLoggerProvider).warn(
              'batch import failed: ${FailureLog.describe(failure)}',
              tag: logTag,
            );
        firstFailure ??= failure;
      } else {
        parts.add(result.valueOrNull ?? ParseOutcome.empty);
      }
    }

    final outcome = ParseOutcome.combine(parts);
    if (firstFailure != null &&
        !outcome.hasNodes &&
        !outcome.hasFailures &&
        notices.isEmpty) {
      _publish(ticket, ImportState(failure: firstFailure));
      return null;
    }
    _publish(
      ticket,
      ImportState(
        outcome: outcome,
        updatedExisting: updatedExisting,
        panelNotices: notices,
        failedSubscriptions: failed,
      ),
    );
    return outcome.nodes.isEmpty ? null : outcome.nodes.first.id;
  }

  /// Opens a file and imports its contents.
  ///
  /// The file is read as UTF-8 with malformed bytes replaced rather than
  /// throwing: a config exported by some panel in cp1251 should produce a
  /// parse failure the user can read, not a crash.
  Future<String?> importFile() async {
    if (_alreadyRunning) {
      return null;
    }
    final ticket = _begin();
    try {
      // One file: `pickFile`, not `pickFiles` — since file_picker 12 the
      // latter selects several by default and returns a list.
      final picked = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: configExtensions,
      );
      final path = picked?.path;
      if (path == null) {
        _publish(ticket, ImportState.idle);
        return null;
      }
      final Uint8List bytes;
      try {
        bytes = await File(path).readAsBytes();
      } finally {
        // On Android the picker reads through a copy in our cache directory,
        // and a config file is every credential in it, in the clear (R2).
        // Read once, then gone — not left for the next pick to overwrite.
        await _clearPickerCopies();
      }
      // The ticket the pick started on, not a fresh one: the sheet this has to
      // report to is the one that opened the picker, and going through
      // [importText] would hand the import a ticket no dismissal had burnt.
      return _importText(
        ticket,
        const Utf8Decoder(allowMalformed: true).convert(bytes),
      );
    } on Object catch (error, stackTrace) {
      _publish(ticket, ImportState(failure: UnknownFailure(error, stackTrace)));
      return null;
    }
  }

  static Future<void> _clearPickerCopies() async {
    try {
      await FilePicker.clearTemporaryFiles();
    } on Object {
      // Not every platform keeps copies, and not every one implements the
      // call; nothing to clear is not a failed import.
    }
  }

  /// Drops the last result so the sheet opens clean next time.
  ///
  /// And burns the ticket of anything still running with it: every caller is
  /// a route that has ended or a sheet about to open, and in both cases an
  /// import in flight has lost the screen it was going to report to.
  void reset() {
    _ticket++;
    state = ImportState.idle;
  }

  /// Marks an import as started and returns the ticket that lets it report.
  int _begin() {
    state = const ImportState(isBusy: true);
    return ++_ticket;
  }

  /// Writes [next] unless the import holding [ticket] has lost its audience.
  ///
  /// Two ways to lose one, and both are checked here because this is the only
  /// place a *result* is written: [reset] burnt the ticket, so the sheet that
  /// was going to draw it is gone; or the container went with it, where the
  /// write throws rather than landing.
  void _publish(int ticket, ImportState next) {
    if (ticket != _ticket || !ref.mounted) {
      return;
    }
    state = next;
  }

  Future<String?> _importText(int ticket, String input) async {
    final result = await ref.read(importLinksUseCaseProvider)(input);
    if (!ref.mounted) {
      // Nothing left to read the logger out of, let alone to report to.
      return null;
    }
    return _finish(ticket, result);
  }

  String? _finish(int ticket, Result<ParseOutcome, CommyFailure> result) {
    final failure = result.failureOrNull;
    if (failure != null) {
      // Logged even when the report is dropped: the import did fail, and the
      // log is the one record of it the diagnostics screen can still show.
      ref.read(appLoggerProvider).warn(
            'import failed: ${FailureLog.describe(failure)}',
            tag: logTag,
          );
      _publish(ticket, ImportState(failure: failure));
      return null;
    }
    // What the use case returns is what the repository holds, not what the
    // parser counted: two links naming the same server are one row, and the
    // panel reads `outcome.nodes.length` straight off this state. An import
    // is reported once and there is no history to correct an over-count in.
    final outcome = result.valueOrNull ?? ParseOutcome.empty;
    _publish(ticket, ImportState(outcome: outcome));
    return outcome.nodes.isEmpty ? null : outcome.nodes.first.id;
  }
}
