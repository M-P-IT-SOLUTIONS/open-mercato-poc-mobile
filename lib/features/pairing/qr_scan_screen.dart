import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'pairing_link.dart';

/// Camera view that returns the first scanned Open Mercato pairing link
/// (`Navigator.pop` with the raw text). Other QR codes are ignored.
class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key});

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  final _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
    formats: const [BarcodeFormat.qrCode],
  );
  bool _done = false;
  bool _sawOtherCode = false;

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (PairingLink.tryParse(raw) != null) {
        _done = true;
        Navigator.of(context).pop(raw);
        return;
      }
    }
    if (!_sawOtherCode) setState(() => _sawOtherCode = true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Zeskanuj kod QR')),
      body: Stack(
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            errorBuilder: (context, error) => _CameraError(error: error),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              width: double.infinity,
              color: Colors.black54,
              padding: const EdgeInsets.all(16),
              child: Text(
                _sawOtherCode
                    ? 'To nie jest kod logowania Open Mercato. Zeskanuj kod z panelu „Logowanie w aplikacji mobilnej”.'
                    : 'Skieruj aparat na kod QR wyświetlony w panelu Open Mercato.',
                style: const TextStyle(color: Colors.white),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CameraError extends StatelessWidget {
  const _CameraError({required this.error});

  final MobileScannerException error;

  @override
  Widget build(BuildContext context) {
    final denied = error.errorCode == MobileScannerErrorCode.permissionDenied;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          denied
              ? 'Brak dostępu do aparatu. Zezwól aplikacji na użycie aparatu albo wróć i wpisz 6 cyfr spod kodu.'
              : 'Nie udało się uruchomić aparatu. Wróć i wpisz 6 cyfr spod kodu.',
          textAlign: TextAlign.center,
        ),
      ),
    );
  }
}
