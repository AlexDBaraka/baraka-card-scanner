import '../models/card_data.dart';
import '../utils/card_patterns.dart';

/// Accumulates OCR results across multiple camera frames and returns the most
/// frequently seen value for each field once a confidence threshold is reached.
///
/// Two-level card number voting:
///   1. **Whole-string** fuzzy voting (Hamming distance ≤ 2) — fast convergence
///      for clean reads.
///   2. **Per-position digit** voting — reconstructs the number from the most
///      voted digit at each position. Crucial for embossed cards (ENBD, FAB)
///      where each frame gives a slightly different read.
class FrameVoter {
  final Map<String, int> _numberVotes = {};
  final Map<String, int> _expiryVotes = {};
  final Map<String, int> _nameVotes = {};
  final Map<String, int> _cvvVotes = {};
  int _totalFrames = 0;

  // Position-level digit voting for embossed cards.
  final Map<int, List<Map<int, int>>> _positionVotes = {};
  final Map<int, int> _lengthVotes = {};

  final int minVotesForNumber;
  final int minVotesForExpiry;
  final int minVotesForName;
  final int minVotesForCvv;

  FrameVoter({
    this.minVotesForNumber = 2,
    this.minVotesForExpiry = 2,
    this.minVotesForName = 2,
    this.minVotesForCvv = 2,
  });

  void addResult(CardData data) {
    _totalFrames++;
    if (data.cardNumber != null) {
      final key = data.cardNumber!.replaceAll(RegExp(r'\s'), '');
      _addFuzzyVote(_numberVotes, key, maxDistance: 2);
      _addPositionVote(key);
    }
    if (data.expiryDate != null) {
      _expiryVotes[data.expiryDate!] =
          (_expiryVotes[data.expiryDate!] ?? 0) + 1;
    }
    if (data.cardholderName != null) {
      final normalizedName =
          data.cardholderName!.trim().replaceAll(RegExp(r'\s+'), ' ').toUpperCase();
      _addFuzzyVote(_nameVotes, normalizedName, maxDistance: 3);
    }
    if (data.cvv != null) {
      _cvvVotes[data.cvv!] = (_cvvVotes[data.cvv!] ?? 0) + 1;
    }
  }

  /// Returns a [CardData] when card number AND expiry are confident.
  CardData? getConfidentResult() {
    var number = _winner(_numberVotes, minVotesForNumber);
    // Validate BIN prefix — voter may accumulate garbled numbers.
    if (number != null && !hasValidBinPrefix(number)) number = null;
    // Validate Luhn — brute-force correction in extractor can produce
    // wrong-but-Luhn-valid numbers; voter accumulation may diverge.
    if (number != null && !luhnCheck(number)) number = null;

    final posNumber = _getPositionVotedNumber(3);
    // Prefer position-voted result when it produces a standard-length number
    // and the whole-string winner is shorter (e.g. 13 digits vs 16).
    if (number == null) {
      number = posNumber;
    } else if (posNumber != null &&
        posNumber.length > number.length &&
        posNumber.length >= 15) {
      number = posNumber;
    }

    final expiry = _winner(_expiryVotes, minVotesForExpiry);
    if (number == null || expiry == null) return null;

    final name = _winner(_nameVotes, minVotesForName);
    final cvv = _winner(_cvvVotes, minVotesForCvv);
    final type = CardData.detectType(number);

    return CardData(
      cardNumber: number,
      expiryDate: expiry,
      cardholderName: name,
      cvv: cvv,
      cardType: type,
    );
  }

  /// Best-effort result even if not confident — used on timeout.
  CardData get currentBest {
    var number = _leader(_numberVotes);
    if (number != null && !hasValidBinPrefix(number)) number = null;
    if (number != null && !luhnCheck(number)) number = null;

    final posNumber = _getPositionVotedNumber(2);
    if (number == null) {
      number = posNumber;
    } else if (posNumber != null &&
        posNumber.length > number.length &&
        posNumber.length >= 15) {
      number = posNumber;
    }
    return CardData(
      cardNumber: number,
      expiryDate: _leader(_expiryVotes),
      cardholderName: _leader(_nameVotes),
      cvv: _leader(_cvvVotes),
    );
  }

  double get numberProgress => _progress(_numberVotes, minVotesForNumber);
  double get expiryProgress => _progress(_expiryVotes, minVotesForExpiry);
  double get nameProgress => _progress(_nameVotes, minVotesForName);

  int get totalFrames => _totalFrames;

  void reset() {
    _numberVotes.clear();
    _expiryVotes.clear();
    _nameVotes.clear();
    _cvvVotes.clear();
    _positionVotes.clear();
    _lengthVotes.clear();
    _totalFrames = 0;
  }

  // ---------------------------------------------------------------------------

  /// Add a vote with fuzzy matching: if an existing key is within
  /// [maxDistance] Hamming distance, merge the vote into that key.
  void _addFuzzyVote(
    Map<String, int> votes,
    String value, {
    int maxDistance = 2,
  }) {
    // Find the closest existing key.
    String? closestKey;
    int closestDist = maxDistance + 1;

    for (final key in votes.keys) {
      final dist = _hammingDistance(key, value);
      if (dist < closestDist) {
        closestDist = dist;
        closestKey = key;
      }
    }

    if (closestKey != null && closestDist <= maxDistance) {
      votes[closestKey] = votes[closestKey]! + 1;
    } else {
      votes[value] = (votes[value] ?? 0) + 1;
    }
  }

  /// Record per-position digit votes for the given card number.
  ///
  /// Also attempts cross-length alignment: if the incoming read has a different
  /// length from the dominant bucket, aligns it via prefix/suffix anchoring and
  /// casts votes into the dominant-length bucket.
  void _addPositionVote(String digits) {
    final len = digits.length;
    _lengthVotes[len] = (_lengthVotes[len] ?? 0) + 1;
    _positionVotes.putIfAbsent(
        len, () => List.generate(len, (_) => <int, int>{}));
    final positions = _positionVotes[len]!;
    for (var i = 0; i < len; i++) {
      final d = int.tryParse(digits[i]);
      if (d != null) {
        positions[i][d] = (positions[i][d] ?? 0) + 1;
      }
    }

    // Cross-length alignment: align into the dominant-length bucket.
    final dominantLen = _getDominantLength();
    if (dominantLen != null && len != dominantLen && len >= 13 && dominantLen >= 13) {
      _alignIntoBucket(digits, dominantLen);
    }
  }

  /// Get the dominant (preferred) card number length.
  /// Prefers 16 digits, then 15, then highest vote count.
  int? _getDominantLength() {
    if (_lengthVotes.isEmpty) return null;
    // If we have any 16-digit reads, that's the target.
    if ((_lengthVotes[16] ?? 0) > 0) return 16;
    if ((_lengthVotes[15] ?? 0) > 0) return 15;
    // Fallback to most-voted length.
    final sorted = _lengthVotes.entries
        .where((e) => e.key >= 13 && e.key <= 19)
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return sorted.isNotEmpty ? sorted.first.key : null;
  }

  /// Align a shorter/longer read into the target-length bucket using
  /// prefix/suffix anchoring.
  ///
  /// Strategy: match as many leading digits as possible, then match trailing
  /// digits, and cast votes at the aligned positions.
  void _alignIntoBucket(String digits, int targetLen) {
    final targetVotes = _positionVotes[targetLen];
    if (targetVotes == null || targetVotes.isEmpty) return;

    // Build the current best from the target bucket for reference.
    final reference = StringBuffer();
    for (var i = 0; i < targetLen; i++) {
      final dv = targetVotes[i];
      if (dv.isEmpty) {
        reference.write('?');
      } else {
        reference.write(dv.entries.reduce((a, b) => a.value > b.value ? a : b).key);
      }
    }
    final ref = reference.toString();

    // Find matching prefix length.
    int prefixMatch = 0;
    final maxPrefix = digits.length < targetLen ? digits.length : targetLen;
    for (var i = 0; i < maxPrefix; i++) {
      if (digits[i] == ref[i]) {
        prefixMatch++;
      } else {
        break;
      }
    }

    // Find matching suffix length (don't overlap with prefix).
    int suffixMatch = 0;
    final maxSuffix = digits.length < targetLen
        ? digits.length - prefixMatch
        : targetLen - prefixMatch;
    for (var i = 0; i < maxSuffix; i++) {
      if (digits[digits.length - 1 - i] == ref[targetLen - 1 - i]) {
        suffixMatch++;
      } else {
        break;
      }
    }

    // Need at least 3 matching digits on one end to consider alignment valid.
    if (prefixMatch + suffixMatch < 3) return;

    // Cast votes: prefix-matched digits go to positions 0..prefixMatch-1,
    // suffix-matched digits go to positions targetLen-suffixMatch..targetLen-1.
    _positionVotes.putIfAbsent(
        targetLen, () => List.generate(targetLen, (_) => <int, int>{}));
    final bucket = _positionVotes[targetLen]!;

    for (var i = 0; i < prefixMatch; i++) {
      final d = int.tryParse(digits[i]);
      if (d != null) {
        bucket[i][d] = (bucket[i][d] ?? 0) + 1;
      }
    }
    for (var i = 0; i < suffixMatch; i++) {
      final srcIdx = digits.length - 1 - i;
      final dstIdx = targetLen - 1 - i;
      final d = int.tryParse(digits[srcIdx]);
      if (d != null) {
        bucket[dstIdx][d] = (bucket[dstIdx][d] ?? 0) + 1;
      }
    }
  }

  /// Reconstruct card number from per-position digit votes.
  /// Returns null if not enough frames or Luhn fails even after brute-force.
  String? _getPositionVotedNumber(int minFrames) {
    if (_lengthVotes.isEmpty) return null;

    final totalPosFrames = _lengthVotes.values.fold(0, (a, b) => a + b);
    if (totalPosFrames < minFrames) return null;

    // Prefer 16 digits (Visa/MC), then 15 (Amex), then by vote count.
    final lengths = _lengthVotes.entries
        .where((e) => e.key >= 13 && e.key <= 19)
        .toList();
    if (lengths.isEmpty) return null;

    lengths.sort((a, b) {
      // Prefer 16-digit results (most common card length).
      if (a.key == 16 && b.key != 16) return -1;
      if (b.key == 16 && a.key != 16) return 1;
      // Then prefer 15 (Amex).
      if (a.key == 15 && b.key != 15) return -1;
      if (b.key == 15 && a.key != 15) return 1;
      // Then by vote count.
      return b.value.compareTo(a.value);
    });

    // Try each candidate length, starting with preferred.
    for (final entry in lengths) {
      final targetLength = entry.key;
      final posVotes = _positionVotes[targetLength];
      if (posVotes == null || posVotes.length != targetLength) continue;

      // Build number from most-voted digit at each position.
      final buffer = StringBuffer();
      bool incomplete = false;
      for (var pos = 0; pos < targetLength; pos++) {
        final dv = posVotes[pos];
        if (dv.isEmpty) {
          incomplete = true;
          break;
        }
        final best = dv.entries.reduce((a, b) => a.value > b.value ? a : b);
        buffer.write(best.key);
      }
      if (incomplete) continue;

      final number = buffer.toString();

      // Validate BIN prefix.
      if (!hasValidBinPrefix(number)) continue;

      if (luhnCheck(number)) return number;

      // Brute-force single digit fix.
      final bf = bruteForceOneLuhn(number);
      if (bf != null) return bf;
    }

    return null;
  }

  /// Hamming distance — counts differing characters at the same position.
  /// Returns 100 for strings of different length (effectively infinite).
  int _hammingDistance(String a, String b) {
    if (a.length != b.length) return 100;
    var dist = 0;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) dist++;
    }
    return dist;
  }

  String? _winner(Map<String, int> votes, int minVotes) {
    if (votes.isEmpty) return null;
    final sorted = votes.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return sorted.first.value >= minVotes ? sorted.first.key : null;
  }

  String? _leader(Map<String, int> votes) {
    if (votes.isEmpty) return null;
    return (votes.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value)))
        .first
        .key;
  }

  double _progress(Map<String, int> votes, int target) {
    if (votes.isEmpty) return 0.0;
    final best = votes.values.reduce((a, b) => a > b ? a : b);
    return (best / target).clamp(0.0, 1.0);
  }
}
