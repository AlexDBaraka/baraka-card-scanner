import 'dart:developer' as dev;

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import '../models/card_data.dart';
import '../utils/card_patterns.dart';

/// Extracts card fields from ML Kit [RecognizedText].
///
/// Multi-pass card number extraction handles:
///   1. Clean reads (direct Luhn)
///   2. Embossed misreads (OCR correction → Luhn → brute-force 1-digit fix)
///   3. Horizontal block concatenation (embossed text split across blocks)
///   4. Vertical stacked layouts (Mashreq, Liv backs)
class CardExtractor {
  const CardExtractor();

  CardData extract(RecognizedText recognized, {int imageHeight = 0}) {
    // Log raw OCR for debugging embossed card issues.
    dev.log('OCR raw text:\n${recognized.text}', name: 'CardExtractor');

    final cardNumber = _extractCardNumber(recognized);
    final expiryDate = _extractExpiry(recognized, cardNumber);
    final name = _extractName(recognized, cardNumber);
    final cvv = _extractCvv(recognized, cardNumber, expiryDate);

    final type =
        cardNumber != null ? CardData.detectType(cardNumber) : CardType.unknown;

    if (cardNumber != null) {
      dev.log(
        'Extracted: number=$cardNumber expiry=$expiryDate name=$name cvv=$cvv',
        name: 'CardExtractor',
      );
    }

    return CardData(
      cardNumber: cardNumber,
      expiryDate: expiryDate,
      cardholderName: name,
      cvv: cvv,
      cardType: type,
    );
  }

  // ---------------------------------------------------------------------------
  // Card number — 4 passes
  // ---------------------------------------------------------------------------

  String? _extractCardNumber(RecognizedText text) {
    // Pass 1 — Try each line.
    for (final block in text.blocks) {
      for (final line in block.lines) {
        final candidate = _tryParseCardNumber(line.text);
        if (candidate != null) return candidate;
      }
    }

    // Pass 2 — Full text: number may span elements in a single block.
    final fullText = normalizeArabicNumerals(text.text);
    final match = cardNumberPattern.firstMatch(fullText);
    if (match != null) {
      final raw = match.group(1)!.replaceAll(RegExp(r'[^\d]'), '');
      if (raw.length >= 13 && raw.length <= 19 && luhnCheck(raw) &&
          hasValidBinPrefix(raw)) {
        return raw;
      }
    }

    // Pass 2.5 — Horizontal concatenation across blocks.
    final horizontal = _extractHorizontalNumber(text);
    if (horizontal != null) return horizontal;

    // Pass 3 — Vertical stacked layout (Mashreq, Liv backs).
    return _extractVerticalCardNumber(text);
  }

  /// Try to parse a card number from a single OCR line.
  ///
  /// Key change vs. earlier version: OCR correction runs BEFORE the length
  /// check, because embossed misreads like `5S76 b183 A7lb 8bS2` have only
  /// ~11 raw digits but 16 digits after correction.
  String? _tryParseCardNumber(String rawLine) {
    final normalized = normalizeArabicNumerals(rawLine);
    final stripped = normalized.replaceAll(RegExp(r'[\s\-\.]'), '');

    // Need at least 13 total characters (digits + possible letter misreads).
    if (stripped.length < 13 || stripped.length > 24) return null;

    // Path A: Direct digit extraction.
    final digitsOnly = stripped.replaceAll(RegExp(r'[^\d]'), '');
    if (digitsOnly.length >= 13 && digitsOnly.length <= 19) {
      if (luhnCheck(digitsOnly) && hasValidBinPrefix(digitsOnly)) {
        return digitsOnly;
      }
    }

    // Path B: OCR correction — turns letters back into digits.
    final corrected = fixOcrErrors(stripped).replaceAll(RegExp(r'[^\d]'), '');
    if (corrected.length >= 13 && corrected.length <= 19) {
      if (luhnCheck(corrected) && hasValidBinPrefix(corrected)) {
        return corrected;
      }

      // Path C: Brute-force 1-digit correction — only if BIN prefix is valid.
      if (hasValidBinPrefix(corrected)) {
        final bruteForced = bruteForceOneLuhn(corrected);
        if (bruteForced != null) return bruteForced;
      }
    }

    return null;
  }

  /// Horizontal concatenation — merges text from lines at similar Y coordinates
  /// across different blocks. Handles embossed text split into separate blocks.
  String? _extractHorizontalNumber(RecognizedText text) {
    final allLines = <_PositionedLine>[];
    for (final block in text.blocks) {
      for (final line in block.lines) {
        allLines.add(_PositionedLine(
          text: line.text,
          y: (line.boundingBox.top + line.boundingBox.bottom) / 2,
          x: line.boundingBox.left,
        ));
      }
    }

    if (allLines.length < 2) return null;
    allLines.sort((a, b) => a.y.compareTo(b.y));

    // Group lines within 40px Y of each other.
    final groups = <List<_PositionedLine>>[];
    for (final line in allLines) {
      bool added = false;
      for (final group in groups) {
        final avgY =
            group.map((l) => l.y).reduce((a, b) => a + b) / group.length;
        if ((avgY - line.y).abs() < 40) {
          group.add(line);
          added = true;
          break;
        }
      }
      if (!added) groups.add([line]);
    }

    for (final group in groups) {
      if (group.length < 2) continue;
      group.sort((a, b) => a.x.compareTo(b.x));
      final concatenated = group.map((l) => l.text).join(' ');
      final candidate = _tryParseCardNumber(concatenated);
      if (candidate != null) return candidate;
    }

    return null;
  }

  /// Light OCR correction for expiry text — only the most common misreads.
  static String _fixExpiryOcr(String text) {
    return text
        .replaceAll('O', '0')
        .replaceAll('o', '0')
        .replaceAll('I', '1')
        .replaceAll('l', '1')
        .replaceAll('S', '5')
        .replaceAll('Z', '2')
        .replaceAll('B', '8')
        .replaceAll('G', '6');
  }

  /// Vertical/stacked card number (Mashreq, Liv backs).
  String? _extractVerticalCardNumber(RecognizedText text) {
    final fourDigitLines = <_DigitLine>[];

    for (final block in text.blocks) {
      for (final line in block.lines) {
        final normalized = normalizeArabicNumerals(line.text.trim());
        var stripped = normalized.replaceAll(RegExp(r'[^\d]'), '');
        // Apply OCR correction if raw digits aren't exactly 4 (embossed text).
        if (stripped.length != 4) {
          stripped =
              fixOcrErrors(normalized).replaceAll(RegExp(r'[^\d]'), '');
        }
        if (stripped.length == 4 && RegExp(r'^\d{4}$').hasMatch(stripped)) {
          fourDigitLines.add(_DigitLine(
            digits: stripped,
            y: line.boundingBox.top,
            x: line.boundingBox.left,
          ));
        }
      }
    }

    if (fourDigitLines.length < 4) return null;

    for (final sortByY in [true, false]) {
      final sorted = List<_DigitLine>.from(fourDigitLines)
        ..sort((a, b) =>
            sortByY ? a.y.compareTo(b.y) : a.x.compareTo(b.x));

      for (var i = 0; i <= sorted.length - 4; i++) {
        final group = sorted.sublist(i, i + 4);

        final perpValues =
            group.map((l) => sortByY ? l.x : l.y).toList();
        final avg = perpValues.reduce((a, b) => a + b) / 4;
        final aligned = perpValues.every((v) => (v - avg).abs() < 120);
        if (!aligned) continue;

        final combined = group.map((l) => l.digits).join();
        if (luhnCheck(combined) && hasValidBinPrefix(combined)) {
          return combined;
        }

        final corrected = group
            .map(
                (l) => fixOcrErrors(l.digits).replaceAll(RegExp(r'[^\d]'), ''))
            .join();
        if (corrected.length == 16 && luhnCheck(corrected) &&
            hasValidBinPrefix(corrected)) {
          return corrected;
        }

        // Brute-force on the combined vertical number too.
        if (corrected.length >= 13 && corrected.length <= 19 &&
            hasValidBinPrefix(corrected)) {
          final bf = bruteForceOneLuhn(corrected);
          if (bf != null) return bf;
        }
      }
    }

    return null;
  }

  // ---------------------------------------------------------------------------
  // Expiry date
  // ---------------------------------------------------------------------------

  String? _extractExpiry(RecognizedText text, String? cardNumber) {
    double cardNumberY = 0;
    if (cardNumber != null) {
      cardNumberY = _findLineTop(text, cardNumber);
    }

    // Track dates below card number (preferred) separately from fallback.
    String? belowCardMatch;
    double belowCardBestY = double.infinity;
    String? fallbackMatch;

    for (final block in text.blocks) {
      for (final line in block.lines) {
        final normalized = normalizeArabicNumerals(line.text);
        // Try raw and lightly OCR-corrected (for embossed expiry text).
        for (final candidate in [normalized, _fixExpiryOcr(normalized)]) {
          for (final pattern in expiryPatterns) {
            final match = pattern.firstMatch(candidate);
            if (match != null) {
              final month = match.group(1)!;
              var year = match.group(2)!;
              if (year.length == 4) year = year.substring(2);

              final y = int.tryParse(year) ?? 0;
              if (y < 23 || y > 50) continue;

              final formatted = '$month/$year';
              final lineY = line.boundingBox.top;

              if (cardNumberY > 0 && lineY > cardNumberY) {
                // Below card number — preferred position.
                if (lineY < belowCardBestY) {
                  belowCardBestY = lineY;
                  belowCardMatch = formatted;
                }
              } else if (fallbackMatch == null) {
                fallbackMatch = formatted;
              }
            }
          }
        }
      }
    }

    return belowCardMatch ?? fallbackMatch;
  }

  // ---------------------------------------------------------------------------
  // CVV — multi-strategy with label proximity
  // ---------------------------------------------------------------------------

  String? _extractCvv(
      RecognizedText text, String? cardNumber, String? expiry) {
    final cardDigits = cardNumber?.replaceAll(RegExp(r'\s'), '') ?? '';
    final expiryDigits = expiry?.replaceAll('/', '') ?? '';

    // Detect vertical card number groups (4+ standalone 4-digit lines).
    final standaloneQuads = <String>{};
    for (final block in text.blocks) {
      for (final line in block.lines) {
        final raw = line.text.trim().replaceAll(RegExp(r'[^\d]'), '');
        if (raw.length == 4) standaloneQuads.add(raw);
      }
    }
    final hasVerticalLayout = standaloneQuads.length >= 4;

    // Find CVV label position for proximity matching.
    double? labelY;
    for (final block in text.blocks) {
      for (final line in block.lines) {
        final upper = line.text.toUpperCase();
        if (cvvLabels.any((label) => upper.contains(label))) {
          labelY = (line.boundingBox.top + line.boundingBox.bottom) / 2;
          break;
        }
      }
      if (labelY != null) break;
    }

    // Strategy 1: Digits on the same line as a CVV label.
    for (final block in text.blocks) {
      for (final line in block.lines) {
        final upper = line.text.toUpperCase();
        if (!cvvLabels.any((label) => upper.contains(label))) continue;

        final inlineMatch = RegExp(r'(\d{3,4})').firstMatch(line.text);
        if (inlineMatch != null) {
          final cvv = inlineMatch.group(1)!;
          if (_isValidCvv(cvv, cardDigits, expiryDigits)) return cvv;
        }

        // Check next line in same block.
        final idx = block.lines.indexOf(line);
        if (idx + 1 < block.lines.length) {
          final nextMatch =
              RegExp(r'(\d{3,4})').firstMatch(block.lines[idx + 1].text);
          if (nextMatch != null) {
            final cvv = nextMatch.group(1)!;
            if (_isValidCvv(cvv, cardDigits, expiryDigits)) return cvv;
          }
        }
      }
    }

    // Strategy 2: Cross-block with Y-proximity to label.
    if (labelY != null) {
      String? bestCvv;
      double bestDist = double.infinity;

      for (final block in text.blocks) {
        for (final line in block.lines) {
          final raw = line.text.trim();
          final lineY =
              (line.boundingBox.top + line.boundingBox.bottom) / 2;
          final dist = (lineY - labelY).abs();
          if (dist > 300) continue;

          // Try standalone digit lines (raw and OCR-corrected for short text).
          for (final candidate in [
            raw,
            if (raw.length <= 6)
              fixOcrErrors(raw).replaceAll(RegExp(r'[^\d]'), ''),
          ]) {
            final standaloneMatch =
                RegExp(r'^(\d{3,4})$').firstMatch(candidate);
            if (standaloneMatch != null) {
              final cvv = standaloneMatch.group(1)!;
              if (!_isValidCvv(cvv, cardDigits, expiryDigits)) continue;
              // Skip vertical card number groups.
              if (hasVerticalLayout &&
                  cvv.length == 4 &&
                  standaloneQuads.contains(cvv)) {
                continue;
              }
              if (dist < bestDist) {
                bestCvv = cvv;
                bestDist = dist;
              }
            }
          }
          if (bestCvv != null &&
              bestDist <= dist &&
              RegExp(r'^\d{3,4}$').hasMatch(raw)) {
            continue;
          }

          // Also try inline digits in non-standalone lines near the label.
          final inlineMatch = RegExp(r'(\d{3,4})').firstMatch(raw);
          if (inlineMatch != null) {
            final cvv = inlineMatch.group(1)!;
            if (!_isValidCvv(cvv, cardDigits, expiryDigits)) continue;
            if (dist < bestDist) {
              bestCvv = cvv;
              bestDist = dist;
            }
          }
        }
      }

      if (bestCvv != null) return bestCvv;
    }

    // Strategy 3: Standalone 3-digit numbers (safe — not card groups).
    for (final block in text.blocks) {
      for (final line in block.lines) {
        final raw = line.text.trim();
        final match = RegExp(r'^(\d{3})$').firstMatch(raw);
        if (match != null) {
          final cvv = match.group(1)!;
          if (_isValidCvv(cvv, cardDigits, expiryDigits)) return cvv;
        }
      }
    }

    // Strategy 4: 4-digit standalone only if no vertical card layout.
    if (!hasVerticalLayout) {
      for (final block in text.blocks) {
        for (final line in block.lines) {
          final raw = line.text.trim();
          final match = RegExp(r'^(\d{4})$').firstMatch(raw);
          if (match != null) {
            final cvv = match.group(1)!;
            if (_isValidCvv(cvv, cardDigits, expiryDigits)) return cvv;
          }
        }
      }
    }

    return null;
  }

  bool _isValidCvv(String cvv, String cardDigits, String expiryDigits) {
    if (cvv.length < 3 || cvv.length > 4) return false;
    if (cardDigits.isNotEmpty && cardDigits.contains(cvv)) return false;
    if (expiryDigits.isNotEmpty && expiryDigits == cvv) return false;
    return true;
  }

  // ---------------------------------------------------------------------------
  // Cardholder name
  // ---------------------------------------------------------------------------

  String? _extractName(RecognizedText text, String? cardNumber) {
    double cardNumberY = 0;
    if (cardNumber != null) {
      cardNumberY = _findLineTop(text, cardNumber);
    }

    final candidates = <_NameCandidate>[];

    for (final block in text.blocks) {
      for (final line in block.lines) {
        final raw = line.text.trim();

        if (!RegExp(r'^[A-Z][A-Z \.\-]+$').hasMatch(raw)) continue;
        if (raw.length < 3) continue;

        final words = raw.split(RegExp(r'\s+'));
        final meaningfulWords =
            words.where((w) => !noiseWords.contains(w)).toList();
        // Require 2+ meaningful words (first + last name).
        // Single words are usually logo text (GCCNET, NGETEST, etc.).
        if (meaningfulWords.length < 2) continue;

        if (RegExp(r'\d').hasMatch(raw)) continue;

        final lineY = line.boundingBox.top;
        final belowCardNumber = cardNumberY > 0 && lineY > cardNumberY;

        candidates.add(_NameCandidate(
          text: raw,
          y: lineY,
          belowCardNumber: belowCardNumber,
          meaningfulWordCount: meaningfulWords.length,
        ));
      }
    }

    if (candidates.isEmpty) return null;

    candidates.sort((a, b) {
      if (a.belowCardNumber && !b.belowCardNumber) return -1;
      if (!a.belowCardNumber && b.belowCardNumber) return 1;

      if (a.meaningfulWordCount != b.meaningfulWordCount) {
        return b.meaningfulWordCount.compareTo(a.meaningfulWordCount);
      }

      return b.y.compareTo(a.y);
    });

    return candidates.first.text;
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  double _findLineTop(RecognizedText text, String needle) {
    final needleDigits = needle.replaceAll(RegExp(r'[^\d]'), '');
    for (final block in text.blocks) {
      for (final line in block.lines) {
        final lineDigits = line.text.replaceAll(RegExp(r'[^\d]'), '');
        if (lineDigits.length >= 4 &&
            (lineDigits.contains(needleDigits) ||
                needleDigits.contains(lineDigits))) {
          return line.boundingBox.top;
        }
      }
    }
    double maxY = 0;
    for (final block in text.blocks) {
      for (final line in block.lines) {
        final stripped = line.text.trim().replaceAll(RegExp(r'[^\d]'), '');
        if (stripped.length == 4 &&
            needleDigits.contains(stripped) &&
            line.boundingBox.top > maxY) {
          maxY = line.boundingBox.top;
        }
      }
    }
    return maxY;
  }
}

class _DigitLine {
  final String digits;
  final double y;
  final double x;

  const _DigitLine({required this.digits, required this.y, required this.x});
}

class _NameCandidate {
  final String text;
  final double y;
  final bool belowCardNumber;
  final int meaningfulWordCount;

  const _NameCandidate({
    required this.text,
    required this.y,
    required this.belowCardNumber,
    required this.meaningfulWordCount,
  });
}

class _PositionedLine {
  final String text;
  final double y;
  final double x;

  const _PositionedLine({
    required this.text,
    required this.y,
    required this.x,
  });
}
