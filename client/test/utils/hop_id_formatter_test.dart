// Typing a pairing code.
//
// The code is read off another phone and typed in full, so the thing that
// matters is that typing exactly what is printed produces exactly that
// code. The previous formatter force-prepended "HPS" on every keystroke,
// which swallowed the "HPS" the user typed and turned the printed code
// into "HPS-HPS-..." — the field only worked if you knew to omit the
// prefix, and nothing said so.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:client/utils/hop_id_formatter.dart';

void main() {
  final formatter = HopIdInputFormatter();

  /// Types [input] one character at a time, as a keyboard does.
  String type(String input) {
    var value = TextEditingValue.empty;
    for (final ch in input.split('')) {
      final next = TextEditingValue(
        text: value.text + ch,
        selection: TextSelection.collapsed(offset: value.text.length + 1),
      );
      value = formatter.formatEditUpdate(value, next);
    }
    return value.text;
  }

  group('typing the code exactly as printed', () {
    test('HPS4K29QW becomes HPS-4K2-9QW', () {
      expect(type('HPS4K29QW'), 'HPS-4K2-9QW');
    });

    test('typing the dashes too gives the same result', () {
      expect(type('HPS-4K2-9QW'), 'HPS-4K2-9QW');
    });

    test('lower case is accepted', () {
      expect(type('hps-4k2-9qw'), 'HPS-4K2-9QW');
    });

    test('the regression: "HPS" alone stays "HPS"', () {
      // The old formatter produced "HPS-HPS" here, because the typed
      // prefix was treated as payload.
      expect(type('HPS'), 'HPS');
    });
  });

  group('grouping as you go', () {
    const steps = {
      'H': 'H',
      'HP': 'HP',
      'HPS': 'HPS',
      'HPS4': 'HPS-4',
      'HPS4K': 'HPS-4K',
      'HPS4K2': 'HPS-4K2',
      'HPS4K29': 'HPS-4K2-9',
      'HPS4K29Q': 'HPS-4K2-9Q',
    };
    steps.forEach((typed, shown) {
      test('"$typed" shows "$shown"', () => expect(type(typed), shown));
    });

    test('nothing is injected into an empty field', () {
      // The old version turned the first keystroke into "HPS-x", so the
      // field could never be empty-looking or show what was actually
      // typed.
      final value = formatter.formatEditUpdate(
          TextEditingValue.empty, TextEditingValue.empty);
      expect(value.text, isEmpty);
    });

    test('extra characters are dropped, not accepted then rejected', () {
      expect(type('HPS4K29QWZZZ'), 'HPS-4K2-9QW');
    });
  });

  group('isCompleteHopId', () {
    test('accepts a well-formed code', () {
      expect(isCompleteHopId('HPS-4K2-9QW'), isTrue);
      expect(isCompleteHopId('hps-4k2-9qw'), isTrue);
    });

    test('rejects a wrong prefix of the right length', () {
      // Exactly why the call site no longer checks length == 11: the
      // formatter stopped forcing the prefix, so eleven characters is no
      // longer proof of anything.
      expect(isCompleteHopId('ABC-DEF-GHI'), isFalse);
      expect('ABC-DEF-GHI'.length, 11);
    });

    test('rejects an incomplete code', () {
      for (final partial in ['HPS', 'HPS-4K2', 'HPS-4K2-9Q', '']) {
        expect(isCompleteHopId(partial), isFalse, reason: '"$partial"');
      }
    });
  });
}
