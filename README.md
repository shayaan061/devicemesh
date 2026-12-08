# DeviceMesh Meeting Notes

DeviceMesh turns short in-person meeting contributions into one timeline using nearby phones. The host opens a session with one button, confirms pairing codes, and keeps the meeting clock. A phone that joins late can contribute to the meeting already running.

## Run

DeviceMesh uses Flutter with native Nearby Connections bridges for Android and iOS. Build Android with the Android SDK and NDK installed. Build iOS with Xcode and CocoaPods.

```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --debug --split-per-abi --target-platform android-arm64
```

The host model uses a CPU build of the pinned llama.cpp revision on Android. The iOS plugin fetches the matching prebuilt libraries during CocoaPods setup. If its upstream archive is unavailable, build the pinned libraries locally first using the Flutter Llama plugin’s Apple build instructions.

## Demo

1. Tap **Host** and **Start meeting**. Other phones tap **Join** and confirm the matching code. The host accepts devices up to the session limit without a size picker.
2. Enter a speaker name and record a short contribution, import a WAV clip, or type the transcript. The English Whisper voice package downloads once on first use. Review the text and tap **Send transcript**.
3. A late speaker joins the active session. The host assigns the timestamp when the contribution is reserved and puts the entries in timeline order.
4. Use **Set up host model** to download and verify the 101 MB SmolLM2 GGUF locally. Then select **Generate action notes**. Notes quote the entries they were derived from and show the speaker and timestamp. Plain-text selection also works when a model is unavailable.

Each phone stores its own short recording temporarily and processes it locally. Only reviewed text is sent over the peer connection. The meeting has no backend, database, or subscription. Time ordering refers to contribution times reserved by the host.

## Verification

The meeting recording uses three Android emulators and synthetic audio clips. Both peers transcribed locally, reviewed and sent text, and the host displayed their entries on its shared timeline. Automated tests also cover late joins, out-of-order delivery, the five-phone capacity, and opening a slot again after a disconnect.

Tools include Flutter, Google Nearby Connections, Whisper, llama.cpp and SmolLM2.
