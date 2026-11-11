import 'dart:math';
import 'package:flutter/services.dart';

/// Formats a pairing code as the user types: HPS-XXX-YYY.
///
/// GROUPS WHAT IS TYPED. IT DOES NOT INJECT A PREFIX.
///
/// The previous version force-prepended "HPS" on every keystroke, which
/// made the field unusable for the one thing people actually do — read the
/// code off the other phone and type it in full:
///
///   'H'    not startsWith('HPS')  ->  'HPS' + 'H'   ->  "HPS-H"
///   'HP'   cleaned "HPSHP"        ->  payload "HP"  ->  "HPS-HP"
///   'HPS'  cleaned "HPSHPS"       ->  payload "HPS" ->  "HPS-HPS"
///
/// The typed "HPS" was swallowed as payload, so the code had to be entered
/// without the prefix that is printed right there on the other screen.
/// Nothing in the UI said so.
///
/// Now the first three characters are simply the first three characters,
/// and dashes appear after the third and sixth. Typing HPSABC123 gives
/// HPS-ABC-123; typing hps-abc-123 gives the same, since separators are
/// stripped before grouping and the result is uppercased.
///
/// Whether the prefix is correct is a VALIDATION question, not a
/// formatting one — see [isCompleteHopId]. A formatter that silently
/// rewrites input cannot tell the user they typed the wrong thing.
class HopIdInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    final cleaned =
        newValue.text.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

    // Nine characters of content: 3 prefix + 3 + 3. Anything beyond that
    // is dropped rather than accepted and then rejected on submit.
    final capped = cleaned.substring(0, min(9, cleaned.length));

    final buffer = StringBuffer();
    for (var i = 0; i < capped.length; i++) {
      if (i == 3 || i == 6) buffer.write('-');
      buffer.write(capped[i]);
    }
    final formatted = buffer.toString();

    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
  }
}

/// A fully typed, well-formed pairing code.
///
/// Replaces a bare `text.length == 11` check at the call site, which was
/// true of any eleven characters — including "ABC-DEF-GHI", which the old
/// formatter could never produce but the new one can, because it no longer
/// forces the prefix. The prefix is now the user's to get right, so it has
/// to be checked.
bool isCompleteHopId(String text) =>
    RegExp(r'^HPS-[A-Z0-9]{3}-[A-Z0-9]{3}$').hasMatch(text.trim().toUpperCase());
