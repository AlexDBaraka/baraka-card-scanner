# Card Scanner POC

A Flutter proof-of-concept application for scanning debit/credit cards using Google ML Kit Text Recognition.

## Features

- Real-time camera preview with card frame overlay
- Automatic extraction of:
  - Card number (16 digits)
  - Cardholder name
  - Expiry date (MM/YY format)
  - CVV (3-4 digits)
- **Cross-platform**: iOS 13+ and Android 5.0+ (API 21+) compatible
- Clean, modern UI with Material Design 3

## Requirements

- Flutter 3.38.4 or higher
- **For iOS:**
  - iOS 13.0 or higher
  - Xcode 15+
  - CocoaPods
- **For Android:**
  - Android 5.0 (API 21) or higher
  - Android Studio (optional, for building)

## Technologies Used

- **google_mlkit_text_recognition** (v0.13.1): ML-powered OCR text recognition
- **camera** (v0.11.0+2): Camera access and preview
- **permission_handler** (v11.3.1): Runtime permissions handling

## Project Structure

```
lib/
├── main.dart                           # App entry point
├── models/
│   └── card_data.dart                  # Card data model
├── screens/
│   └── card_scanner_screen.dart        # Main scanner screen
├── services/
│   └── card_recognizer.dart            # Text recognition & parsing logic
└── widgets/
    └── camera_preview_widget.dart      # Camera preview with card overlay
```

## Setup Instructions

### 1. Install Dependencies

```bash
flutter pub get
cd ios && pod install && cd ..
```

### 2. Platform Configuration

#### iOS
The project is already configured with:
- iOS deployment target: 13.0
- Camera permissions in Info.plist
- Required pod dependencies

#### Android
The project is already configured with:
- minSdkVersion: 21 (Android 5.0)
- Camera permissions in AndroidManifest.xml
- All required dependencies

### 3. Build for iOS

#### Debug Build (for development)
```bash
flutter build ios --debug
```

#### Release Build (for QA testing)
```bash
flutter build ios --release
```

#### Build IPA for Distribution
```bash
# Build archive
flutter build ipa --release

# The IPA will be located at:
# build/ios/ipa/card_scanner.ipa
```

### 4. Build for Android

#### Debug Build (for development)
```bash
flutter build apk --debug
```

#### Release Build (for QA testing)
```bash
flutter build apk --release

# The APK will be located at:
# build/app/outputs/flutter-apk/app-release.apk
```

#### Build App Bundle (for Google Play Store)
```bash
flutter build appbundle --release

# The AAB will be located at:
# build/app/outputs/bundle/release/app-release.aab
```

## Running the App

### On iOS Simulator
```bash
flutter run
```

### On Physical iOS Device
```bash
# Connect device via USB
flutter devices  # List connected devices
flutter run -d <device-id>
```

### On Android Emulator
```bash
# Start an emulator first, then:
flutter run
```

### On Physical Android Device
```bash
# Enable USB debugging on device, connect via USB
flutter devices  # List connected devices
flutter run -d <device-id>
```

## Testing the App

1. **Launch the app**
2. **Grant camera permissions** when prompted
3. **Position a card** within the white frame overlay
4. **Tap "Start Scanning"** button
5. The app will automatically detect and extract:
   - Card number
   - Cardholder name
   - Expiry date
   - CVV (if visible)
6. **Tap "Confirm"** when all fields are detected
7. **Tap "Scan Again"** to scan another card

## Known Limitations

- CVV detection may not work on all cards (often on the back of the card)
- Card recognition accuracy depends on:
  - Lighting conditions
  - Card design and embossing
  - Camera quality
  - Card positioning
- Some card designs with complex patterns may affect text recognition
- Names with special characters may not be detected correctly

## Security Notes

This is a POC for demonstration purposes only. In a production environment:
- Card data should be encrypted immediately after capture
- Card data should never be stored locally
- Implement PCI DSS compliance measures
- Use secure transmission protocols (HTTPS/TLS)
- Consider using tokenization services
- Add biometric authentication

## Building for QA

### iOS Distribution

#### Option 1: TestFlight (Recommended)

1. Build the IPA:
   ```bash
   flutter build ipa --release
   ```

2. Upload to App Store Connect:
   - Open Xcode
   - Go to Window > Organizer
   - Select the archive
   - Click "Distribute App"
   - Choose "TestFlight & App Store"
   - Follow the wizard

3. Invite QA testers in App Store Connect

#### Option 2: Ad-Hoc Distribution

1. Build with ad-hoc provisioning profile:
   ```bash
   flutter build ipa --release --export-options-plist=ExportOptions.plist
   ```

2. Share the IPA file with QA team
3. Install using tools like:
   - Apple Configurator 2
   - Xcode Devices window
   - Diawi or similar services

#### Option 3: Development Build (Fastest for testing)

1. Add QA device UDIDs to your Apple Developer account
2. Build and install:
   ```bash
   flutter run --release -d <device-id>
   ```

### Android Distribution

#### Option 1: Direct APK Distribution (Recommended for QA)

1. Build release APK:
   ```bash
   flutter build apk --release
   ```

2. Share the APK file with QA team:
   - Located at: `build/app/outputs/flutter-apk/app-release.apk`
   - Can be shared via email, file sharing, or distribution services like:
     - Firebase App Distribution
     - Diawi
     - HockeyApp/AppCenter

3. Install on Android devices:
   - Enable "Install from Unknown Sources" in device settings
   - Transfer APK to device and open to install
   - Or use `adb install build/app/outputs/flutter-apk/app-release.apk`

#### Option 2: Google Play Internal Testing

1. Build App Bundle:
   ```bash
   flutter build appbundle --release
   ```

2. Upload to Google Play Console:
   - Go to Google Play Console
   - Navigate to your app > Testing > Internal testing
   - Upload the AAB from `build/app/outputs/bundle/release/app-release.aab`
   - Add testers by email

3. Testers receive email invitation to test via Play Store

#### Option 3: Firebase App Distribution (Recommended)

1. Set up Firebase App Distribution in your project
2. Build APK:
   ```bash
   flutter build apk --release
   ```

3. Upload using Firebase CLI:
   ```bash
   firebase appdistribution:distribute build/app/outputs/flutter-apk/app-release.apk \
     --app YOUR_APP_ID \
     --groups testers
   ```

## Troubleshooting

### Camera not working
- Ensure camera permissions are granted in iOS Settings
- Check Info.plist has NSCameraUsageDescription
- Restart the app

### Text recognition not working
- Ensure good lighting conditions
- Hold the card steady within the frame
- Try adjusting the card angle
- Clean the camera lens

### Build errors
- Run `flutter clean && flutter pub get`
- Run `cd ios && pod install && cd ..`
- Update CocoaPods: `sudo gem install cocoapods`
- Delete `ios/Podfile.lock` and reinstall pods

## Development Notes

- The app uses portrait mode only for better UX
- Image processing happens on-device (no server required)
- Real-time scanning uses camera stream with throttling to avoid excessive processing
- Card frame overlay helps users position the card correctly
- Recognition logic includes filters to identify card-specific text patterns

## License

This is a proof-of-concept project created for Baraka.

## Contact

For questions or issues, please contact the development team.
