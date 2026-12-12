import 'package:flutter/services.dart';

class ThousandsInputFormatter extends TextInputFormatter {
  const ThousandsInputFormatter();

  static final _number = RegExp(r'^([+-]?)(\d*)(\.\d*)?([eE][+-]?\d+)?$');

  static String format(String value) {
    final match = _number.firstMatch(value.replaceAll(',', ''));
    if (match == null) return value;

    final digits = match[2]!;
    final result = StringBuffer(match[1]!);
    for (var index = 0; index < digits.length; index++) {
      if (index > 0 && (digits.length - index) % 3 == 0) result.write(',');
      result.write(digits[index]);
    }
    return (result
          ..write(match[3] ?? '')
          ..write(match[4] ?? ''))
        .toString();
  }

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (!newValue.composing.isCollapsed) return newValue;

    var text = newValue.text;
    var selection = newValue.selection;
    final separatorOffset = selection.extentOffset;
    final cursorMovement = oldValue.selection.extentOffset - separatorOffset;
    if (oldValue.selection.isCollapsed &&
        selection.isCollapsed &&
        (cursorMovement == 0 || cursorMovement == 1) &&
        oldValue.text.length == text.length + 1 &&
        separatorOffset >= 0 &&
        separatorOffset < oldValue.text.length &&
        oldValue.text[separatorOffset] == ',' &&
        oldValue.text.replaceRange(separatorOffset, separatorOffset + 1, '') ==
            text &&
        format(text) == oldValue.text) {
      // Deleting a generated separator deletes the adjacent digit instead.
      final offset = _offsetWithoutCommas(text, separatorOffset);
      final digits = text.replaceAll(',', '');
      final index = offset - cursorMovement;
      if (index >= 0 && index < digits.length) {
        text = digits.replaceRange(index, index + 1, '');
        selection = TextSelection.collapsed(offset: index);
      }
    }

    final formatted = format(text);
    if (formatted == newValue.text && selection == newValue.selection) {
      return newValue;
    }

    int groupedOffset(int offset) {
      if (offset < 0) return offset;
      var remaining = _offsetWithoutCommas(text, offset);
      var grouped = 0;
      while (remaining > 0 && grouped < formatted.length) {
        if (formatted[grouped] != ',') remaining--;
        grouped++;
      }
      return grouped;
    }

    return TextEditingValue(
      text: formatted,
      selection: selection.copyWith(
        baseOffset: groupedOffset(selection.baseOffset),
        extentOffset: groupedOffset(selection.extentOffset),
      ),
    );
  }

  static int _offsetWithoutCommas(String text, int offset) => text
      .substring(0, offset.clamp(0, text.length))
      .replaceAll(',', '')
      .length;
}
