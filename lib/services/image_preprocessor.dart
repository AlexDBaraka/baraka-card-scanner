import 'dart:typed_data';

import 'package:opencv_dart/opencv_dart.dart' as cv;

/// Preprocesses camera frames with OpenCV to enhance embossed/metallic card text.
///
/// Pipeline: Grayscale → CLAHE → Normalize → Convert back to original format.
///
/// All intermediate [cv.Mat] objects are disposed immediately after use.
class ImagePreprocessor {
  /// Process an Android NV21 frame.
  ///
  /// NV21 layout: W×H Y-plane (grayscale) followed by W×(H/2) interleaved VU.
  /// We enhance the Y-plane and rebuild NV21 with neutral UV (128).
  Future<Uint8List?> processNv21(
    Uint8List bytes,
    int width,
    int height,
  ) async {
    try {
      final ySize = width * height;
      if (bytes.length < ySize) return null;

      // Extract Y-plane — already grayscale.
      final yPlane = bytes.sublist(0, ySize);
      final gray = cv.Mat.create(rows: height, cols: width, type: cv.MatType.CV_8UC1);
      gray.data.setAll(0, yPlane);

      final enhanced = _enhance(gray);
      gray.dispose();

      // Build NV21 output: enhanced Y + neutral UV (128 = no color).
      final uvSize = (width * height) ~/ 2;
      final output = Uint8List(ySize + uvSize);
      output.setAll(0, enhanced.data);
      enhanced.dispose();

      // Fill UV plane with 128 (neutral chroma).
      for (var i = ySize; i < output.length; i++) {
        output[i] = 128;
      }

      return output;
    } catch (_) {
      return null;
    }
  }

  /// Process an iOS BGRA8888 frame.
  Future<Uint8List?> processBgra(
    Uint8List bytes,
    int width,
    int height,
    int bytesPerRow,
  ) async {
    try {
      // If bytesPerRow matches width*4, use directly; otherwise strip padding.
      final Uint8List pixelBytes;
      if (bytesPerRow == width * 4) {
        pixelBytes = bytes;
      } else {
        pixelBytes = _stripRowPadding(bytes, width, height, bytesPerRow);
      }

      final bgra = cv.Mat.create(rows: height, cols: width, type: cv.MatType.CV_8UC4);
      bgra.data.setAll(0, pixelBytes);

      final gray = cv.cvtColor(bgra, cv.COLOR_BGRA2GRAY);
      bgra.dispose();

      final enhanced = _enhance(gray);
      gray.dispose();

      final result = cv.cvtColor(enhanced, cv.COLOR_GRAY2BGRA);
      enhanced.dispose();

      final output = Uint8List.fromList(result.data);
      result.dispose();

      // If original had row padding, re-add it.
      if (bytesPerRow != width * 4) {
        return _addRowPadding(output, width, height, bytesPerRow);
      }
      return output;
    } catch (_) {
      return null;
    }
  }

  /// Process an Android NV21 frame with aggressive CLAHE settings.
  Future<Uint8List?> processNv21Aggressive(
    Uint8List bytes,
    int width,
    int height,
  ) async {
    try {
      final ySize = width * height;
      if (bytes.length < ySize) return null;

      final yPlane = bytes.sublist(0, ySize);
      final gray = cv.Mat.create(rows: height, cols: width, type: cv.MatType.CV_8UC1);
      gray.data.setAll(0, yPlane);

      final enhanced = _enhanceAggressive(gray);
      gray.dispose();

      final uvSize = (width * height) ~/ 2;
      final output = Uint8List(ySize + uvSize);
      output.setAll(0, enhanced.data);
      enhanced.dispose();

      for (var i = ySize; i < output.length; i++) {
        output[i] = 128;
      }

      return output;
    } catch (_) {
      return null;
    }
  }

  /// Process an iOS BGRA8888 frame with aggressive CLAHE settings.
  Future<Uint8List?> processBgraAggressive(
    Uint8List bytes,
    int width,
    int height,
    int bytesPerRow,
  ) async {
    try {
      final Uint8List pixelBytes;
      if (bytesPerRow == width * 4) {
        pixelBytes = bytes;
      } else {
        pixelBytes = _stripRowPadding(bytes, width, height, bytesPerRow);
      }

      final bgra = cv.Mat.create(rows: height, cols: width, type: cv.MatType.CV_8UC4);
      bgra.data.setAll(0, pixelBytes);

      final gray = cv.cvtColor(bgra, cv.COLOR_BGRA2GRAY);
      bgra.dispose();

      final enhanced = _enhanceAggressive(gray);
      gray.dispose();

      final result = cv.cvtColor(enhanced, cv.COLOR_GRAY2BGRA);
      enhanced.dispose();

      final output = Uint8List.fromList(result.data);
      result.dispose();

      if (bytesPerRow != width * 4) {
        return _addRowPadding(output, width, height, bytesPerRow);
      }
      return output;
    } catch (_) {
      return null;
    }
  }

  /// Core enhancement pipeline operating on a grayscale Mat.
  ///
  /// Two-step strategy for embossed/metallic text:
  /// 1. CLAHE amplifies the subtle luminance differences where embossing
  ///    creates light reflections on 3D relief (~10-20 gray levels).
  /// 2. Normalize stretches the histogram to full 0-255 range, maximizing
  ///    the contrast that ML Kit can work with.
  cv.Mat _enhance(cv.Mat gray) {
    // CLAHE: moderate clipLimit with fine grid for character-level contrast.
    final clahe = cv.createCLAHE(clipLimit: 5.0, tileGridSize: (8, 8));
    final clahed = clahe.apply(gray);
    clahe.dispose();

    // Normalize: stretch to full 0-255 range for maximum ML Kit contrast.
    final normalized = cv.Mat.empty();
    cv.normalize(clahed, normalized,
        alpha: 0, beta: 255, normType: cv.NORM_MINMAX);
    clahed.dispose();

    return normalized;
  }

  /// Aggressive enhancement for deeply embossed/metallic cards.
  /// Higher clipLimit + smaller tile grid = stronger local contrast amplification.
  cv.Mat _enhanceAggressive(cv.Mat gray) {
    final clahe = cv.createCLAHE(clipLimit: 10.0, tileGridSize: (4, 4));
    final clahed = clahe.apply(gray);
    clahe.dispose();

    final normalized = cv.Mat.empty();
    cv.normalize(clahed, normalized,
        alpha: 0, beta: 255, normType: cv.NORM_MINMAX);
    clahed.dispose();

    return normalized;
  }

  /// Strip row padding from BGRA bytes (when bytesPerRow > width * 4).
  Uint8List _stripRowPadding(
    Uint8List bytes,
    int width,
    int height,
    int bytesPerRow,
  ) {
    final rowBytes = width * 4;
    final result = Uint8List(width * height * 4);
    for (var y = 0; y < height; y++) {
      final srcOffset = y * bytesPerRow;
      final dstOffset = y * rowBytes;
      result.setRange(dstOffset, dstOffset + rowBytes, bytes, srcOffset);
    }
    return result;
  }

  /// Re-add row padding to BGRA bytes.
  Uint8List _addRowPadding(
    Uint8List bytes,
    int width,
    int height,
    int bytesPerRow,
  ) {
    final rowBytes = width * 4;
    final result = Uint8List(bytesPerRow * height);
    for (var y = 0; y < height; y++) {
      final srcOffset = y * rowBytes;
      final dstOffset = y * bytesPerRow;
      result.setRange(dstOffset, dstOffset + rowBytes, bytes, srcOffset);
    }
    return result;
  }
}
