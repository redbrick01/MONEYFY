import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/components/formatters/thousands_input_formatter.dart';

void main() {
  const formatter = ThousandsInputFormatter();

  TextEditingValue at(String text, int offset) => TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: offset),
  );

  test(
    'groups the integer part without changing the sign or decimal digits',
    () {
      expect(ThousandsInputFormatter.format('-1234567.050'), '-1,234,567.050');
      expect(ThousandsInputFormatter.format('1234.'), '1,234.');
      expect(ThousandsInputFormatter.format('.025'), '.025');
    },
  );

  test('keeps the caret next to the digit just inserted', () {
    expect(
      formatter.formatEditUpdate(at('1,234.50', 2), at('1,9234.50', 3)),
      at('19,234.50', 2),
    );
  });

  test('deleting a grouping comma deletes the adjacent digit', () {
    expect(
      formatter.formatEditUpdate(at('1,234', 2), at('1234', 1)),
      at('234', 0),
    );
    expect(
      formatter.formatEditUpdate(at('1,234', 1), at('1234', 1)),
      at('134', 1),
    );
  });

  test('leaves composing text alone', () {
    const composing = TextEditingValue(
      text: '1234',
      selection: TextSelection.collapsed(offset: 4),
      composing: TextRange(start: 1, end: 4),
    );
    expect(formatter.formatEditUpdate(at('1', 1), composing), composing);
  });

  test('replacing a value without commas preserves all digits', () {
    expect(
      formatter.formatEditUpdate(at('1,234', 5), at('1234', 4)),
      at('1,234', 5),
    );
  });
}
