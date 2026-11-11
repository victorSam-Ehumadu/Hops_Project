// Searching the Terms and Conditions.
//
// The terms are the one screen in the app somebody opens with a specific
// question — "does this share my location", "what happens to my data" —
// and 20+ numbered sections is more than anyone scrolls. The search had to
// narrow to sections that match AND show where inside them the words are,
// since a section can be a dozen lines long.
//
// These drive the real screen rather than a copy of its logic.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:client/views/terms_screen.dart';

void main() {
  Future<void> openTerms(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: TermsScreen()));
    await tester.pumpAndSettle();
  }

  Future<void> search(WidgetTester tester, String query) async {
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), query);
    await tester.pumpAndSettle();
  }

  testWidgets('opens with no search field and the intro showing',
      (tester) async {
    await openTerms(tester);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Terms and Conditions'), findsOneWidget);
  });

  testWidgets('the search icon opens a field', (tester) async {
    await openTerms(tester);
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    // The title steps aside for the field rather than both competing for
    // the app bar on a narrow phone.
    expect(find.text('Terms and Conditions'), findsNothing);
  });

  testWidgets('a word that appears reports matching sections',
      (tester) async {
    await openTerms(tester);
    await search(tester, 'bluetooth');
    expect(find.textContaining('sections mention that'), findsOneWidget);
    expect(find.text('No sections mention that.'), findsNothing);
  });

  testWidgets('a word that appears nowhere says so plainly', (tester) async {
    await openTerms(tester);
    await search(tester, 'zzzzznotinhere');
    expect(find.text('No sections mention that.'), findsOneWidget);
  });

  testWidgets('search is case-insensitive', (tester) async {
    await openTerms(tester);
    await search(tester, 'BLUETOOTH');
    expect(find.text('No sections mention that.'), findsNothing);
  });

  testWidgets('two words NARROW the results, never widen them',
      (tester) async {
    // The failure this guards: splitting on whitespace and matching ANY
    // term means typing a second word returns MORE sections, which is the
    // opposite of what adding detail is meant to do.
    await openTerms(tester);

    await search(tester, 'data');
    final oneWord = tester
        .widget<Text>(find.textContaining('sections mention that'))
        .data!;

    await tester.enterText(find.byType(TextField), 'data zzzzznotinhere');
    await tester.pumpAndSettle();

    expect(find.text('No sections mention that.'), findsOneWidget,
        reason: 'Adding an unmatchable word must leave nothing, not keep '
            'the matches for the first word. Got "$oneWord" for one word.');
  });

  testWidgets('closing the search restores the full document',
      (tester) async {
    await openTerms(tester);
    await search(tester, 'zzzzznotinhere');
    expect(find.text('No sections mention that.'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsNothing);
    expect(find.text('No sections mention that.'), findsNothing);
    expect(find.text('Terms and Conditions'), findsOneWidget);
  });

  testWidgets('matches are highlighted inside the text', (tester) async {
    await openTerms(tester);
    await search(tester, 'bluetooth');

    // Narrowing to sections is not enough on its own — a section can be a
    // dozen lines, and without highlighting you are still hunting.
    //
    // Walked recursively: Text.rich nests the span it is given inside the
    // RichText's own root span, so the highlighted runs sit two levels
    // down, not one.
    final highlighted = <TextSpan>[];
    void walk(InlineSpan span) {
      if (span is! TextSpan) return;
      if (span.style?.backgroundColor != null && span.text != null) {
        highlighted.add(span);
      }
      for (final child in span.children ?? const <InlineSpan>[]) {
        walk(child);
      }
    }

    for (final rt in tester.widgetList<RichText>(find.byType(RichText))) {
      walk(rt.text);
    }

    expect(highlighted, isNotEmpty,
        reason: 'No span was given a highlight background.');
    for (final span in highlighted) {
      expect(span.text!.toLowerCase(), 'bluetooth');
    }
  });
}
