enum CardType { visa, mastercard, amex, maestro, unknown }

class CardData {
  final String? cardNumber;
  final String? expiryDate;
  final String? cardholderName;
  final String? cvv;
  final CardType cardType;

  const CardData({
    this.cardNumber,
    this.expiryDate,
    this.cardholderName,
    this.cvv,
    this.cardType = CardType.unknown,
  });

  bool get hasFrontData => cardNumber != null && expiryDate != null;

  CardData copyWith({
    String? cardNumber,
    String? expiryDate,
    String? cardholderName,
    String? cvv,
    CardType? cardType,
  }) {
    return CardData(
      cardNumber: cardNumber ?? this.cardNumber,
      expiryDate: expiryDate ?? this.expiryDate,
      cardholderName: cardholderName ?? this.cardholderName,
      cvv: cvv ?? this.cvv,
      cardType: cardType ?? this.cardType,
    );
  }

  /// Detect card network from number prefix
  static CardType detectType(String number) {
    final digits = number.replaceAll(RegExp(r'\s'), '');
    if (digits.isEmpty) return CardType.unknown;

    if (digits.startsWith('4')) return CardType.visa;
    if (digits.startsWith('34') || digits.startsWith('37')) return CardType.amex;

    final prefix2 = int.tryParse(digits.substring(0, 2.clamp(0, digits.length)));
    if (prefix2 != null && prefix2 >= 51 && prefix2 <= 55) return CardType.mastercard;

    final prefix4 = int.tryParse(digits.substring(0, 4.clamp(0, digits.length)));
    if (prefix4 != null && prefix4 >= 2221 && prefix4 <= 2720) return CardType.mastercard;

    if (digits.startsWith('6')) return CardType.maestro;

    return CardType.unknown;
  }

  String get displayNumber {
    if (cardNumber == null) return '';
    final d = cardNumber!.replaceAll(RegExp(r'\s'), '');
    if (d.length == 15) {
      return '${d.substring(0, 4)} ${d.substring(4, 10)} ${d.substring(10)}';
    }
    if (d.length == 16) {
      return '${d.substring(0, 4)} ${d.substring(4, 8)} ${d.substring(8, 12)} ${d.substring(12)}';
    }
    return cardNumber!;
  }

  @override
  String toString() =>
      'CardData(number: $cardNumber, expiry: $expiryDate, name: $cardholderName, cvv: $cvv, type: $cardType)';
}
