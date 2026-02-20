import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import '../models/card_data.dart';
import '../services/card_ocr_service.dart';
import '../services/frame_voter.dart';
import '../widgets/card_overlay.dart';
import 'result_screen.dart';

/// Full-screen camera scanner with card overlay guide.
///
/// Flow:
///   1. Camera initializes → live preview shown.
///   2. User taps "Scan" → continuous frame processing starts.
///   3. Each frame → ML Kit OCR → extraction → votes accumulated.
///   4. When confident result → auto-navigate to [ResultScreen].
class ScannerScreen extends StatefulWidget {
  const ScannerScreen({super.key});

  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen>
    with WidgetsBindingObserver {
  CameraController? _camera;
  List<CameraDescription> _cameras = [];
  final CardOcrService _ocr = CardOcrService();
  final FrameVoter _voter = FrameVoter();

  bool _isInitialized = false;
  bool _isScanning = false;
  bool _isProcessing = false;
  bool _torchOn = false;
  bool _navigated = false;
  int _frameSkip = 0;
  String _status = 'Initializing camera…';
  Timer? _timeoutTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initCamera();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timeoutTimer?.cancel();
    _stopStream();
    _camera?.dispose();
    _ocr.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_camera == null || !_camera!.value.isInitialized) return;
    if (state == AppLifecycleState.inactive) {
      _stopStream();
      _camera?.dispose();
      _camera = null;
    } else if (state == AppLifecycleState.resumed) {
      _initCamera();
    }
  }

  // ---------------------------------------------------------------------------
  // Camera setup
  // ---------------------------------------------------------------------------

  Future<void> _initCamera() async {
    try {
      _cameras = await availableCameras();
      if (_cameras.isEmpty) {
        _setStatus('No cameras available');
        return;
      }

      final cam = _cameras.first; // back camera

      _camera = CameraController(
        cam,
        ResolutionPreset.max,
        enableAudio: false,
        // iOS expects bgra8888, Android expects nv21.
        imageFormatGroup:
            Platform.isIOS ? ImageFormatGroup.bgra8888 : ImageFormatGroup.nv21,
      );

      await _camera!.initialize();

      if (mounted) {
        setState(() {
          _isInitialized = true;
          _status = 'Position your card inside the frame';
        });
      }
    } catch (e) {
      _setStatus('Camera error: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Scanning
  // ---------------------------------------------------------------------------

  Future<void> _startScanning() async {
    if (_camera == null || !_camera!.value.isInitialized) return;

    _voter.reset();
    _navigated = false;

    setState(() {
      _isScanning = true;
      _status = 'Scanning… hold steady';
    });

    // Timeout after 20 s — show partial results if we have anything.
    _timeoutTimer?.cancel();
    _timeoutTimer = Timer(const Duration(seconds: 20), () {
      if (_isScanning && mounted) {
        _stopScanning();
        final best = _voter.currentBest;
        if (best.cardNumber != null || best.expiryDate != null) {
          _navigated = true;
          _navigateToResult(best);
        } else {
          _setStatus('No card detected — try better lighting or use torch');
        }
      }
    });

    try {
      await _camera!.startImageStream(_onFrame);
    } catch (e) {
      _setStatus('Stream error: $e');
      setState(() => _isScanning = false);
    }
  }

  void _onFrame(CameraImage image) {
    if (!_isScanning || _isProcessing || _navigated) return;

    // Process every 2nd frame — more frames = better convergence on embossed cards.
    _frameSkip++;
    if (_frameSkip % 2 != 0) return;

    _isProcessing = true;

    _ocr.processFrame(image, _cameras.first).then((CardData? data) {
      if (!mounted || !_isScanning || _navigated) {
        _isProcessing = false;
        return;
      }

      if (data != null &&
          (data.cardNumber != null || data.expiryDate != null)) {
        _voter.addResult(data);

        // Check for confident result.
        final result = _voter.getConfidentResult();
        if (result != null) {
          _navigated = true;
          _stopScanning();
          _navigateToResult(result);
        } else {
          // Update UI with current progress.
          setState(() {});
        }
      }

      _isProcessing = false;
    });
  }

  Future<void> _stopScanning() async {
    _timeoutTimer?.cancel();
    await _stopStream();
    if (mounted) {
      setState(() {
        _isScanning = false;
        _status = 'Position your card inside the frame';
      });
    }
  }

  Future<void> _stopStream() async {
    try {
      if (_camera != null && _camera!.value.isStreamingImages) {
        await _camera!.stopImageStream();
      }
    } catch (_) {}
  }

  void _navigateToResult(CardData data) {
    Navigator.push<CardData>(
      context,
      MaterialPageRoute(builder: (_) => ResultScreen(cardData: data)),
    ).then((_) {
      // Returning from result screen — reset for another scan.
      if (mounted) {
        _voter.reset();
        _navigated = false;
        setState(() {
          _status = 'Position your card inside the frame';
        });
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Torch
  // ---------------------------------------------------------------------------

  Future<void> _toggleTorch() async {
    if (_camera == null) return;
    try {
      _torchOn = !_torchOn;
      await _camera!.setFlashMode(_torchOn ? FlashMode.torch : FlashMode.off);
      setState(() {});
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  void _setStatus(String msg) {
    if (mounted) setState(() => _status = msg);
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: _isInitialized ? _buildScanner() : _buildLoading(),
    );
  }

  Widget _buildLoading() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(color: Colors.white),
          const SizedBox(height: 16),
          Text(_status,
              style: const TextStyle(color: Colors.white70, fontSize: 14)),
        ],
      ),
    );
  }

  Widget _buildScanner() {
    return Stack(
      fit: StackFit.expand,
      children: [
        // Camera preview (full screen).
        Center(child: CameraPreview(_camera!)),

        // Dark overlay + card frame.
        CardOverlay(
          isScanning: _isScanning,
          numberProgress: _voter.numberProgress,
          expiryProgress: _voter.expiryProgress,
          nameProgress: _voter.nameProgress,
        ),

        // Top bar: back button + torch.
        Positioned(
          top: MediaQuery.of(context).padding.top + 8,
          left: 8,
          right: 8,
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                onPressed: () => Navigator.maybePop(context),
              ),
              const Spacer(),
              IconButton(
                icon: Icon(
                  _torchOn ? Icons.flash_on : Icons.flash_off,
                  color: _torchOn ? Colors.amber : Colors.white,
                ),
                onPressed: _toggleTorch,
              ),
            ],
          ),
        ),

        // Status text above card frame.
        Positioned(
          top: MediaQuery.of(context).size.height * 0.18,
          left: 24,
          right: 24,
          child: Text(
            _status,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),

        // Progress chips below the card frame.
        Positioned(
          bottom: MediaQuery.of(context).size.height * 0.22,
          left: 24,
          right: 24,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _progressChip('Number', _voter.numberProgress),
              const SizedBox(width: 12),
              _progressChip('Date', _voter.expiryProgress),
              const SizedBox(width: 12),
              _progressChip('Name', _voter.nameProgress),
            ],
          ),
        ),

        // Bottom area: scan button + frame count.
        Positioned(
          bottom: MediaQuery.of(context).padding.bottom + 32,
          left: 24,
          right: 24,
          child: Column(
            children: [
              if (_isScanning && _voter.totalFrames > 0)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Text(
                    '${_voter.totalFrames} frames processed',
                    style: const TextStyle(color: Colors.white38, fontSize: 12),
                  ),
                ),
              SizedBox(
                width: double.infinity,
                height: 56,
                child: _isScanning
                    ? FilledButton.icon(
                        onPressed: _stopScanning,
                        icon: const Icon(Icons.stop),
                        label: const Text('Stop'),
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.red.shade700,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                        ),
                      )
                    : FilledButton.icon(
                        onPressed: _startScanning,
                        icon: const Icon(Icons.center_focus_strong),
                        label: const Text('Scan Card'),
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: Colors.black,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _progressChip(String label, double progress) {
    final done = progress >= 1.0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: done
            ? Colors.green.withValues(alpha: 0.25)
            : Colors.white.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: done ? Colors.green : Colors.white24,
          width: 1.5,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (done)
            const Padding(
              padding: EdgeInsets.only(right: 4),
              child: Icon(Icons.check_circle, color: Colors.green, size: 16),
            ),
          Text(
            label,
            style: TextStyle(
              color: done ? Colors.green : Colors.white70,
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
