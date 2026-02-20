/// Luhn algorithm validation for card numbers.
bool luhnCheck(String number) {
  final digits = number.replaceAll(RegExp(r'\s'), '');
  if (digits.length < 13 || digits.length > 19) return false;
  if (!RegExp(r'^\d+$').hasMatch(digits)) return false;

  var sum = 0;
  var alternate = false;
  for (var i = digits.length - 1; i >= 0; i--) {
    var n = int.parse(digits[i]);
    if (alternate) {
      n *= 2;
      if (n > 9) n -= 9;
    }
    sum += n;
    alternate = !alternate;
  }
  return sum % 10 == 0;
}

/// Try changing one digit at a time to find a Luhn-valid number.
/// Handles the case where OCR got 1 character wrong on an embossed card.
/// At most 144 attempts (16 positions × 9 alternatives) — takes < 0.1 ms.
String? bruteForceOneLuhn(String digits) {
  if (digits.length < 13 || digits.length > 19) return null;
  if (!RegExp(r'^\d+$').hasMatch(digits)) return null;

  for (var pos = 0; pos < digits.length; pos++) {
    final original = int.parse(digits[pos]);
    for (var d = 0; d < 10; d++) {
      if (d == original) continue;
      final attempt =
          '${digits.substring(0, pos)}$d${digits.substring(pos + 1)}';
      if (luhnCheck(attempt)) return attempt;
    }
  }
  return null;
}

/// Convert Arabic-Indic numerals (٠١٢٣٤٥٦٧٨٩) to Western (0123456789).
String normalizeArabicNumerals(String text) {
  const arabicIndic = '٠١٢٣٤٥٦٧٨٩';
  var result = text;
  for (var i = 0; i < 10; i++) {
    result = result.replaceAll(arabicIndic[i], '$i');
  }
  return result;
}

/// Fix common OCR misreads on embossed card text.
///
/// Critical for FAB and Emirates NBD cards where silver-on-dark embossed
/// fonts confuse ML Kit. Extended with mappings observed on real UAE cards.
String fixOcrErrors(String text) {
  return text
      .replaceAll('O', '0')
      .replaceAll('o', '0')
      .replaceAll('I', '1')
      .replaceAll('l', '1')
      .replaceAll('b', '6') // Very common on embossed "6"
      .replaceAll('B', '8')
      .replaceAll('S', '5')
      .replaceAll('s', '5')
      .replaceAll('G', '6')
      .replaceAll('g', '9')
      .replaceAll('Z', '2')
      .replaceAll('z', '2')
      .replaceAll('q', '9')
      .replaceAll('D', '0')
      .replaceAll('Q', '0')
      // --- Added for FAB/ENBD embossed fonts ---
      .replaceAll('A', '4') // Embossed 4 ↔ A
      .replaceAll('T', '7') // Embossed 7 ↔ T
      .replaceAll('U', '0') // Embossed 0 ↔ U
      .replaceAll('C', '0') // Embossed 0 ↔ C (round shape)
      .replaceAll('J', '1') // Embossed 1 ↔ J
      .replaceAll('P', '9') // Embossed 9 ↔ P
      .replaceAll('R', '8') // Embossed 8 ↔ R (rare)
      .replaceAll('/', '7') // Wavy background artifact → slash
      .replaceAll('|', '1') // Vertical artifact → pipe
      .replaceAll('!', '1'); // Artifact → exclamation
}

/// Check if a digit string starts with a valid card network BIN prefix.
/// Rejects sequences starting with 0, 1, 7, 8, 9 which are not valid card
/// prefixes for the Middle East market.
bool hasValidBinPrefix(String digits) {
  if (digits.isEmpty) return false;
  switch (digits[0]) {
    case '3': // Amex (34, 37), JCB, Diners
    case '4': // Visa
    case '5': // Mastercard (51-55)
    case '6': // Maestro, Discover, UnionPay
      return true;
    case '2': // Mastercard (2221-2720)
      if (digits.length >= 4) {
        final prefix = int.tryParse(digits.substring(0, 4));
        return prefix != null && prefix >= 2221 && prefix <= 2720;
      }
      return false;
    default:
      return false;
  }
}

/// Card number regex — matches 13-19 digit sequences with optional separators.
final cardNumberPattern = RegExp(r'\b(\d[\d \-\.]{11,22}\d)\b');

/// Expiry date patterns — covers GOOD THRU, VALID THRU, EXP DATE, EXPIRES, etc.
final expiryPatterns = [
  // MM/YY
  RegExp(r'\b(0[1-9]|1[0-2])\s?[/\-]\s?(2[0-9]|[3-9]\d)\b'),
  // MM/YYYY
  RegExp(r'\b(0[1-9]|1[0-2])\s?[/\-]\s?(20[2-9]\d)\b'),
];

/// CVV pattern — 3 or 4 digits standalone.
final cvvPattern = RegExp(r'(?<!\d)\d{3,4}(?!\d)');

/// Labels that typically appear next to the CVV on card backs.
const cvvLabels = <String>{
  'SECURITY', 'CODE', 'CVV', 'CVC', 'CVV2', 'CVC2', 'CSC',
};

/// Words that appear on cards but are NOT cardholder names.
const noiseWords = <String>{
  // Card types & networks
  'DEBIT', 'CREDIT', 'VISA', 'MASTERCARD', 'MASTER', 'CARD',
  'AMEX', 'AMERICAN', 'EXPRESS', 'MAESTRO', 'UNIONPAY', 'PLATINUM',
  'GOLD', 'TITANIUM', 'INFINITE', 'CLASSIC', 'SIGNATURE', 'WORLD',
  'ELITE', 'PREPAID', 'BUSINESS', 'CORPORATE', 'NEODEBIT', 'NEO',

  // Expiry & CVV labels
  'GOOD', 'THRU', 'VALID', 'EXPIRES', 'THROUGH', 'FROM', 'UNTIL',
  'SINCE', 'MEMBER', 'DATE', 'EXP', 'END',
  'SECURITY', 'CODE', 'CVV', 'CVC',

  // UAE & Middle-East banks
  'FAB', 'HSBC', 'ADCB', 'DIB', 'ENBD', 'RAKBANK', 'NBD', 'CBD',
  'MASHREQ', 'MASHREQBANK', 'AJMAN', 'RAK', 'NBAD', 'FGB', 'UNB', 'SCB',
  'BARAKA', 'AL', 'EL', 'ILA', 'LIV', 'EMIRATES',

  // Generic bank terms
  'BANK', 'BANKING', 'FIRST', 'ABU', 'DHABI', 'ISLAMIC', 'ISLAMI',
  'NATIONAL', 'COMMERCIAL', 'STANDARD', 'CHARTERED', 'INTERNATIONAL',
  'FINANCE', 'INVESTMENT', 'PRIORITY', 'POWERED',

  // Technology labels on cards
  'CONTACTLESS', 'NFC', 'CHIP', 'EMV', 'PAYWAVE', 'PAYPASS',

  // Payment network logos & regional systems
  'GCCNET', 'BENEFIT', 'MADA', 'KNET', 'NAPS', 'SADAD',

  // Legal text fragments that appear in all caps
  'ISSUED', 'LICENSE', 'CORPORATION', 'PTE', 'LTD', 'BSC',
  'THALES', 'SGP', 'ICA', 'IDEMIA',

  // Misc labels seen on UAE/GCC cards
  'CUSTOMER', 'SERVICE', 'CALL', 'RECYCLED', 'PLASTIC',
  'PROTECTING', 'MADE', 'NEED', 'HELP', 'CHAT',
};
