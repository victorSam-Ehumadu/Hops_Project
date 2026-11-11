// Does selecting a Hopper skin actually recolour the bunny?
//
// Reported as "bought and selected it, nothing changed". Reading the code
// found no fault — the catalogue, the Shop section, the preference setter
// and the game's ValueListenableBuilder all looked correct — so this
// exercises the chain for real instead of by inspection.
//
// It reproduces _buildBunny's exact expression rather than calling it,
// since that method is private to the page's State. If this file ever
// drifts from the real one the test stops meaning anything, so the
// expression is kept deliberately verbatim.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:client/services/cosmetic_prefs.dart';
import 'package:client/theme/hopper_skins.dart';

/// Verbatim from hops_hopper_page.dart's _buildBunny.
Widget bunnyUnderTest(ColorScheme colors) {
  return ValueListenableBuilder<String>(
    valueListenable: CosmeticPrefs.instance.hopperSkin,
    builder: (context, skinId, _) {
      final skinColor = HopperSkinOptions.byId(skinId).color ?? colors.onSurface;
      return ColorFiltered(
        colorFilter: ColorFilter.mode(skinColor, BlendMode.srcIn),
        child: const SizedBox(width: 40, height: 40),
      );
    },
  );
}

void main() {
  const fallback = Color(0xFF123456);
  final scheme = const ColorScheme.light().copyWith(onSurface: fallback);

  ColorFilter filterOf(WidgetTester tester) =>
      tester.widget<ColorFiltered>(find.byType(ColorFiltered)).colorFilter;

  setUp(() {
    CosmeticPrefs.instance.hopperSkin.value = kHopperSkinDefault;
  });

  group('the catalogue itself', () {
    test('every non-default skin defines a colour', () {
      // A skin with a null colour falls through to colors.onSurface in
      // the game, which is the DEFAULT appearance — so it would look
      // exactly like having bought nothing.
      for (final skin in HopperSkinOptions.all) {
        if (skin.id == kHopperSkinDefault) continue;
        expect(skin.color, isNotNull,
            reason: '${skin.label} has no colour, so selecting it would '
                'leave the bunny looking unchanged.');
      }
    });

    test('ids are unique', () {
      // byId takes the FIRST match, so a duplicate id would make one skin
      // permanently unreachable.
      final ids = HopperSkinOptions.all.map((s) => s.id).toList();
      expect(ids.toSet().length, ids.length);
    });

    test('byId falls back to default for an unknown id', () {
      // This is the failure mode that would look exactly like the report:
      // a stored id that matches nothing resolves to Default, whose
      // colour is null, so the bunny keeps the fallback colour forever.
      expect(HopperSkinOptions.byId('hopper:nonexistent').id,
          kHopperSkinDefault);
    });
  });

  group('selecting a skin reaches the bunny', () {
    testWidgets('default uses the theme fallback', (tester) async {
      await tester.pumpWidget(MaterialApp(home: bunnyUnderTest(scheme)));
      expect(filterOf(tester),
          const ColorFilter.mode(fallback, BlendMode.srcIn));
    });

    testWidgets('every purchasable skin changes the filter', (tester) async {
      await tester.pumpWidget(MaterialApp(home: bunnyUnderTest(scheme)));
      final defaultFilter = filterOf(tester);

      for (final skin in HopperSkinOptions.all) {
        if (skin.id == kHopperSkinDefault) continue;
        CosmeticPrefs.instance.hopperSkin.value = skin.id;
        await tester.pump();
        expect(filterOf(tester), isNot(defaultFilter),
            reason: '${skin.label} did not change the bunny.');
        expect(filterOf(tester),
            ColorFilter.mode(skin.color!, BlendMode.srcIn));
      }
    });

    testWidgets('switching back to default restores the fallback',
        (tester) async {
      CosmeticPrefs.instance.hopperSkin.value = 'hopper:gold';
      await tester.pumpWidget(MaterialApp(home: bunnyUnderTest(scheme)));
      CosmeticPrefs.instance.hopperSkin.value = kHopperSkinDefault;
      await tester.pump();
      expect(filterOf(tester),
          const ColorFilter.mode(fallback, BlendMode.srcIn));
    });
  });
}
