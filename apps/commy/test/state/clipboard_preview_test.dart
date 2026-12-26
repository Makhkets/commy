import 'package:commy/src/state/import_controller.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/commy_test_app.dart';

void main() {
  test('the two paste offers release a preview after the last one closes',
      () async {
    final harness = CommyTestHarness(
      clipboard: 'trojan://demo@one.example.test:443#First',
    );
    final container = ProviderContainer(overrides: harness.overrides());
    addTearDown(() async {
      container.dispose();
      await harness.dispose();
    });

    final preview = clipboardPreviewProvider;
    final firstRun = container.listen(preview, (_, __) {});
    final sheet = container.listen(preview, (_, __) {});
    expect((await container.read(preview.future)).protocol, Protocol.trojan);
    harness.clipboard.text = 'not a server';
    sheet.close();
    await container.pump();
    expect((await container.read(preview.future)).hasContent, isTrue);
    firstRun.close();
    await container.pump();
    expect(container.exists(preview), isFalse);

    final reopened = container.listen(preview, (_, __) {});
    expect(await container.read(preview.future), ClipboardPreview.empty);
    reopened.close();
  });
}
