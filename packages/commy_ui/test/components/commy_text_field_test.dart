import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/commy_test_host.dart';

/// The lines under a field are read, so they are drawn whole.
///
/// Material cuts a helper or an error line to one line with an ellipsis
/// unless told otherwise, and the ones the app writes there are sentences:
/// the DNS sheet's warning that the system resolver would leak every name
/// ended mid-word on a phone.
void main() {
  // Measured in the real face: in the test font every glyph is a square one
  // em wide, and a sentence of 14 px squares wraps to more lines than any
  // field would ever show it in.
  setUpAll(loadCommyFonts);

  const error = 'Системный резолвер отвечает мимо туннеля: каждое имя, '
      'которое идёт через прокси, утекло бы. Укажите адрес резолвера';
  const helper = 'Схемы: udp, tcp, tls, https, quic, h3, dhcp. Голый адрес — '
      'это обычный UDP. «local» отдаёт запрос системе.';

  RenderParagraph paragraph(WidgetTester tester, String text) =>
      tester.renderObject<RenderParagraph>(find.text(text));

  testWidgets('a long error line wraps rather than being cut', (tester) async {
    await pumpCommy(
      tester,
      size: const Size(360, 240),
      child: const CommyTextField(hintText: 'tls://1.1.1.1', errorText: error),
    );

    expect(paragraph(tester, error).didExceedMaxLines, isFalse);
  });

  testWidgets('a long helper line wraps rather than being cut', (tester) async {
    await pumpCommy(
      tester,
      size: const Size(360, 240),
      child:
          const CommyTextField(hintText: 'tls://1.1.1.1', helperText: helper),
    );

    expect(paragraph(tester, helper).didExceedMaxLines, isFalse);
  });

  testWidgets('a labelled password and its suffix are separate controls', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    var taps = 0;
    await pumpCommy(
      tester,
      size: const Size(360, 240),
      child: CommyTextField(
        labelText: 'Password',
        obscureText: true,
        suffix: CommyIconButton(
          icon: CommyIcons.close,
          semanticLabel: 'Clear',
          onPressed: () => taps++,
        ),
      ),
    );
    expect(
      tester.getSemantics(find.byType(EditableText)),
      isSemantics(
        label: 'Password',
        isTextField: true,
        isObscured: true,
        isButton: false,
      ),
    );
    final clear = find.bySemanticsLabel('Clear');
    expect(clear, findsOneWidget);
    expect(tester.getSemantics(clear), isSemantics(isButton: true));
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await tester.tap(clear);
    expect(taps, 1);
    handle.dispose();
  });

  testWidgets('the label above a field is the name it is announced by', (
    tester,
  ) async {
    // The backup password sheet: a label, no hint, masked, focused on open.
    final handle = tester.ensureSemantics();
    await pumpCommy(
      tester,
      size: const Size(360, 240),
      child: const CommyTextField(labelText: 'Пароль', obscureText: true),
    );

    expect(
      tester.getSemantics(find.byType(EditableText)),
      isSemantics(label: 'Пароль', isTextField: true, isObscured: true),
    );
    handle.dispose();
  });
}
