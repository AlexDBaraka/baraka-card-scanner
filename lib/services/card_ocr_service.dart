import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import '../models/card_data.dart';
import '../widgets/card_overlay.dart';
import 'card_extractor.dart';
import 'image_preprocessor.dart';

/// Wraps Google ML Kit Text Recognition for cross-platform (iOS / Android)
/// camera frame processing.
///
/// Uses a dual-path strategy:
///   1. **Raw path** — original frame → ML Kit → CardExtractor (best for printed cards).
///   2. **Preprocessed path** — OpenCV enhancement → ML Kit → CardExtractor
///      (rescues embossed/metallic text that raw path misses).
///
/// Results are merged: preprocessed fills in fields the raw path missed.
///
/// Handles the main platform differences:
///   - iOS: frames arrive as `bgra8888`, rotation is typically 0°.
///   - Android: frames arrive as `nv21`, rotation matches sensor orientation.
class CardOcrService {
  final TextRecognizer _recognizer = TextRecognizer();
  final CardExtractor _extractor = const CardExtractor();
  final ImagePreprocessor _preprocessor = ImagePreprocessor();

  /// Screen size for ROI cropping. Set by the scanner screen before scanning.
  Size? screenSize;

  /// Process a single [CameraImage] frame and return extracted card data.
  ///
  /// Runs raw ML Kit first, then preprocessed ML Kit, then aggressive
  /// preprocessed if the first two didn't find a card number.
  Future<CardData?> processFrame(
    CameraImage image,
    CameraDescription camera,
  ) async {
    try {
      // Compute ROI crop region if screen size is available.
      final cropRegion = _computeCropRegion(image);

      // --- Raw path ---
      final rawInput = _buildInputImage(image, camera, cropRegion: cropRegion);
      CardData? rawResult;
      if (rawInput != null) {
        final recognized = await _recognizer.processImage(rawInput);
        if (recognized.text.isNotEmpty) {
          rawResult = _extractor.extract(recognized,
              imageHeight: cropRegion?.height.toInt() ?? image.height);
        }
      }

      // --- Preprocessed path (standard CLAHE) ---
      final preprocessedInput = await _buildPreprocessedInputImage(
          image, camera, cropRegion: cropRegion);
      CardData? preprocessedResult;
      if (preprocessedInput != null) {
        final recognized = await _recognizer.processImage(preprocessedInput);
        if (recognized.text.isNotEmpty) {
          preprocessedResult = _extractor.extract(recognized,
              imageHeight: cropRegion?.height.toInt() ?? image.height);
        }
      }

      // --- Merge raw + standard preprocessed ---
      var merged = _mergeResults(rawResult, preprocessedResult);

      // --- Aggressive preprocessed path (only if no card number yet) ---
      if (merged?.cardNumber == null) {
        final aggressiveInput = await _buildAggressiveInputImage(
            image, camera, cropRegion: cropRegion);
        CardData? aggressiveResult;
        if (aggressiveInput != null) {
          final recognized = await _recognizer.processImage(aggressiveInput);
          if (recognized.text.isNotEmpty) {
            aggressiveResult = _extractor.extract(recognized,
                imageHeight: cropRegion?.height.toInt() ?? image.height);
          }
        }
        if (aggressiveResult != null) {
          debugPrint(
            '[DualPath] AGG: number=${aggressiveResult.cardNumber} '
            'name=${aggressiveResult.cardholderName}',
          );
          merged = _mergeResults(merged, aggressiveResult);
        }
      }

      if (rawResult?.cardNumber != null || preprocessedResult?.cardNumber != null) {
        debugPrint(
          '[DualPath] RAW: number=${rawResult?.cardNumber} name=${rawResult?.cardholderName} | '
          'PRE: number=${preprocessedResult?.cardNumber} name=${preprocessedResult?.cardholderName}',
        );
      }
      return merged;
    } catch (_) {
      return null;
    }
  }

  /// Merge raw and preprocessed results.
  ///
  /// Strategy:
  ///   - For card number: prefer the longer number (16 > 13) since partial
  ///     reads from embossed cards are the main failure mode.
  ///   - For other fields: prefer raw when available (better spatial metadata),
  ///     use preprocessed to fill gaps.
  CardData? _mergeResults(CardData? raw, CardData? preprocessed) {
    if (raw == null && preprocessed == null) return null;
    if (raw == null) return preprocessed;
    if (preprocessed == null) return raw;

    // Pick the better card number — prefer longer (more complete) reads.
    final rawLen = raw.cardNumber?.length ?? 0;
    final preLen = preprocessed.cardNumber?.length ?? 0;
    final String? bestNumber;
    if (rawLen > 0 && preLen > 0) {
      bestNumber = rawLen >= preLen ? raw.cardNumber : preprocessed.cardNumber;
    } else {
      bestNumber = raw.cardNumber ?? preprocessed.cardNumber;
    }

    return CardData(
      cardNumber: bestNumber,
      expiryDate: raw.expiryDate ?? preprocessed.expiryDate,
      cardholderName: raw.cardholderName ?? preprocessed.cardholderName,
      cvv: raw.cvv ?? preprocessed.cvv,
      cardType: bestNumber != null
          ? CardData.detectType(bestNumber)
          : CardType.unknown,
    );
  }

  // ---------------------------------------------------------------------------
  // ROI Cropping
  // ---------------------------------------------------------------------------

  /// Compute the crop region in camera-frame coordinates that corresponds to
  /// the card overlay on screen.
  ///
  /// Returns null if [screenSize] hasn't been set. The returned Rect is in
  /// camera-frame pixel coordinates (pre-rotation on Android).
  Rect? _computeCropRegion(CameraImage image) {
    if (screenSize == null) return null;

    final overlay = CardOverlay.cardRect(screenSize!);
    final sw = screenSize!.width;
    final sh = screenSize!.height;

    // Fractional position of the card overlay on screen.
    final fLeft = overlay.left / sw;
    final fTop = overlay.top / sh;
    final fRight = overlay.right / sw;
    final fBottom = overlay.bottom / sh;

    // Add 10% padding.
    final padX = (fRight - fLeft) * 0.10;
    final padY = (fBottom - fTop) * 0.10;

    final pLeft = (fLeft - padX).clamp(0.0, 1.0);
    final pTop = (fTop - padY).clamp(0.0, 1.0);
    final pRight = (fRight + padX).clamp(0.0, 1.0);
    final pBottom = (fBottom + padY).clamp(0.0, 1.0);

    if (Platform.isAndroid) {
      // Android back camera: sensor is landscape, 90° rotation.
      // Screen portrait Y maps to frame X, screen portrait X maps to frame Y (inverted).
      final frameW = image.width.toDouble(); // landscape width
      final frameH = image.height.toDouble(); // landscape height
      final cropLeft = (pTop * frameW).roundToDouble();
      final cropTop = ((1.0 - pRight) * frameH).roundToDouble();
      final cropRight = (pBottom * frameW).roundToDouble();
      final cropBottom = ((1.0 - pLeft) * frameH).roundToDouble();

      return Rect.fromLTRB(
        cropLeft.clamp(0, frameW),
        cropTop.clamp(0, frameH),
        cropRight.clamp(0, frameW),
        cropBottom.clamp(0, frameH),
      );
    }

    // iOS: no rotation needed — direct mapping.
    final frameW = image.width.toDouble();
    final frameH = image.height.toDouble();
    return Rect.fromLTRB(
      (pLeft * frameW).roundToDouble().clamp(0, frameW),
      (pTop * frameH).roundToDouble().clamp(0, frameH),
      (pRight * frameW).roundToDouble().clamp(0, frameW),
      (pBottom * frameH).roundToDouble().clamp(0, frameH),
    );
  }

  /// Crop NV21 bytes to the given region. Returns cropped bytes + dimensions.
  _CroppedFrame? _cropNv21(Uint8List nv21Bytes, int width, int height, Rect region) {
    final cx = region.left.toInt().clamp(0, width);
    // NV21 requires even-aligned crop coordinates.
    final cy = region.top.toInt().clamp(0, height) & ~1;
    final cw = math.min(region.width.toInt(), width - cx) & ~1;
    final ch = math.min(region.height.toInt(), height - cy) & ~1;
    if (cw < 100 || ch < 60) return null; // too small to be useful

    final ySize = width * height;
    final croppedYSize = cw * ch;
    final croppedUvSize = cw * (ch ~/ 2);
    final output = Uint8List(croppedYSize + croppedUvSize);

    // Copy Y rows.
    for (var row = 0; row < ch; row++) {
      final srcOff = (cy + row) * width + cx;
      final dstOff = row * cw;
      output.setRange(dstOff, dstOff + cw, nv21Bytes, srcOff);
    }

    // Copy UV rows (interleaved VU, 1 row per 2 Y rows, same width as Y).
    final uvStart = ySize;
    for (var row = 0; row < ch ~/ 2; row++) {
      final srcOff = uvStart + (cy ~/ 2 + row) * width + (cx & ~1);
      final dstOff = croppedYSize + row * cw;
      final copyLen = math.min(cw, nv21Bytes.length - srcOff);
      if (copyLen <= 0) break;
      output.setRange(dstOff, dstOff + math.min(cw, copyLen), nv21Bytes, srcOff);
    }

    return _CroppedFrame(output, cw, ch, cw);
  }

  /// Crop BGRA bytes to the given region. Returns cropped bytes + dimensions.
  _CroppedFrame? _cropBgra(
      Uint8List bgraBytes, int width, int height, int bytesPerRow, Rect region) {
    final cx = region.left.toInt().clamp(0, width);
    final cy = region.top.toInt().clamp(0, height);
    final cw = math.min(region.width.toInt(), width - cx);
    final ch = math.min(region.height.toInt(), height - cy);
    if (cw < 100 || ch < 60) return null;

    final croppedBpr = cw * 4;
    final output = Uint8List(croppedBpr * ch);
    for (var row = 0; row < ch; row++) {
      final srcOff = (cy + row) * bytesPerRow + cx * 4;
      final dstOff = row * croppedBpr;
      output.setRange(dstOff, dstOff + croppedBpr, bgraBytes, srcOff);
    }
    return _CroppedFrame(output, cw, ch, croppedBpr);
  }

  // ---------------------------------------------------------------------------
  // Input image builders
  // ---------------------------------------------------------------------------

  /// Build an ML Kit [InputImage] from a preprocessed (OpenCV-enhanced) frame.
  Future<InputImage?> _buildPreprocessedInputImage(
    CameraImage image,
    CameraDescription camera, {
    Rect? cropRegion,
  }) async {
    final rotation = _resolveRotation(camera);

    if (Platform.isAndroid) {
      final allBytes = WriteBuffer();
      for (final plane in image.planes) {
        allBytes.putUint8List(plane.bytes);
      }
      var nv21Bytes = allBytes.done().buffer.asUint8List();
      var w = image.width;
      var h = image.height;
      var bpr = image.planes.first.bytesPerRow;

      if (cropRegion != null) {
        final cropped = _cropNv21(nv21Bytes, w, h, cropRegion);
        if (cropped != null) {
          nv21Bytes = cropped.bytes;
          w = cropped.width;
          h = cropped.height;
          bpr = cropped.bytesPerRow;
        }
      }

      final enhanced = await _preprocessor.processNv21(nv21Bytes, w, h);
      if (enhanced == null) return null;

      return InputImage.fromBytes(
        bytes: enhanced,
        metadata: InputImageMetadata(
          size: Size(w.toDouble(), h.toDouble()),
          rotation: rotation,
          format: InputImageFormat.nv21,
          bytesPerRow: bpr,
        ),
      );
    }

    if (Platform.isIOS) {
      var bgraBytes = image.planes.first.bytes;
      var w = image.width;
      var h = image.height;
      var bpr = image.planes.first.bytesPerRow;

      if (cropRegion != null) {
        final cropped = _cropBgra(bgraBytes, w, h, bpr, cropRegion);
        if (cropped != null) {
          bgraBytes = cropped.bytes;
          w = cropped.width;
          h = cropped.height;
          bpr = cropped.bytesPerRow;
        }
      }

      final enhanced = await _preprocessor.processBgra(bgraBytes, w, h, bpr);
      if (enhanced == null) return null;

      return InputImage.fromBytes(
        bytes: enhanced,
        metadata: InputImageMetadata(
          size: Size(w.toDouble(), h.toDouble()),
          rotation: rotation,
          format: InputImageFormat.bgra8888,
          bytesPerRow: bpr,
        ),
      );
    }

    return null;
  }

  /// Build an ML Kit [InputImage] from aggressive-preprocessed frame.
  Future<InputImage?> _buildAggressiveInputImage(
    CameraImage image,
    CameraDescription camera, {
    Rect? cropRegion,
  }) async {
    final rotation = _resolveRotation(camera);

    if (Platform.isAndroid) {
      final allBytes = WriteBuffer();
      for (final plane in image.planes) {
        allBytes.putUint8List(plane.bytes);
      }
      var nv21Bytes = allBytes.done().buffer.asUint8List();
      var w = image.width;
      var h = image.height;
      var bpr = image.planes.first.bytesPerRow;

      if (cropRegion != null) {
        final cropped = _cropNv21(nv21Bytes, w, h, cropRegion);
        if (cropped != null) {
          nv21Bytes = cropped.bytes;
          w = cropped.width;
          h = cropped.height;
          bpr = cropped.bytesPerRow;
        }
      }

      final enhanced = await _preprocessor.processNv21Aggressive(nv21Bytes, w, h);
      if (enhanced == null) return null;

      return InputImage.fromBytes(
        bytes: enhanced,
        metadata: InputImageMetadata(
          size: Size(w.toDouble(), h.toDouble()),
          rotation: rotation,
          format: InputImageFormat.nv21,
          bytesPerRow: bpr,
        ),
      );
    }

    if (Platform.isIOS) {
      var bgraBytes = image.planes.first.bytes;
      var w = image.width;
      var h = image.height;
      var bpr = image.planes.first.bytesPerRow;

      if (cropRegion != null) {
        final cropped = _cropBgra(bgraBytes, w, h, bpr, cropRegion);
        if (cropped != null) {
          bgraBytes = cropped.bytes;
          w = cropped.width;
          h = cropped.height;
          bpr = cropped.bytesPerRow;
        }
      }

      final enhanced =
          await _preprocessor.processBgraAggressive(bgraBytes, w, h, bpr);
      if (enhanced == null) return null;

      return InputImage.fromBytes(
        bytes: enhanced,
        metadata: InputImageMetadata(
          size: Size(w.toDouble(), h.toDouble()),
          rotation: rotation,
          format: InputImageFormat.bgra8888,
          bytesPerRow: bpr,
        ),
      );
    }

    return null;
  }

  /// Build an ML Kit [InputImage] from a raw camera frame.
  InputImage? _buildInputImage(
    CameraImage image,
    CameraDescription camera, {
    Rect? cropRegion,
  }) {
    final rotation = _resolveRotation(camera);

    if (Platform.isAndroid) {
      final allBytes = WriteBuffer();
      for (final plane in image.planes) {
        allBytes.putUint8List(plane.bytes);
      }
      var nv21Bytes = allBytes.done().buffer.asUint8List();
      var w = image.width;
      var h = image.height;
      var bpr = image.planes.first.bytesPerRow;

      if (cropRegion != null) {
        final cropped = _cropNv21(nv21Bytes, w, h, cropRegion);
        if (cropped != null) {
          nv21Bytes = cropped.bytes;
          w = cropped.width;
          h = cropped.height;
          bpr = cropped.bytesPerRow;
        }
      }

      return InputImage.fromBytes(
        bytes: nv21Bytes,
        metadata: InputImageMetadata(
          size: Size(w.toDouble(), h.toDouble()),
          rotation: rotation,
          format: InputImageFormat.nv21,
          bytesPerRow: bpr,
        ),
      );
    }

    if (Platform.isIOS) {
      var bgraBytes = image.planes.first.bytes;
      var w = image.width;
      var h = image.height;
      var bpr = image.planes.first.bytesPerRow;

      if (cropRegion != null) {
        final cropped = _cropBgra(bgraBytes, w, h, bpr, cropRegion);
        if (cropped != null) {
          bgraBytes = cropped.bytes;
          w = cropped.width;
          h = cropped.height;
          bpr = cropped.bytesPerRow;
        }
      }

      return InputImage.fromBytes(
        bytes: bgraBytes,
        metadata: InputImageMetadata(
          size: Size(w.toDouble(), h.toDouble()),
          rotation: rotation,
          format: InputImageFormat.bgra8888,
          bytesPerRow: bpr,
        ),
      );
    }

    return null;
  }

  InputImageRotation _resolveRotation(CameraDescription camera) {
    if (Platform.isIOS) {
      return InputImageRotation.rotation0deg;
    }
    // Android: sensor orientation typically 90° for back camera in portrait.
    switch (camera.sensorOrientation) {
      case 90:
        return InputImageRotation.rotation90deg;
      case 180:
        return InputImageRotation.rotation180deg;
      case 270:
        return InputImageRotation.rotation270deg;
      default:
        return InputImageRotation.rotation0deg;
    }
  }

  void dispose() {
    _recognizer.close();
  }
}

/// Holds cropped frame data with its new dimensions.
class _CroppedFrame {
  final Uint8List bytes;
  final int width;
  final int height;
  final int bytesPerRow;
  _CroppedFrame(this.bytes, this.width, this.height, this.bytesPerRow);
}
