# DeviceMesh Flutter build log

Times are in IST.

| Time (IST) | Update |
|---|---|
| 2026-12-07 16:20 | Ported the toolbox, camera workflow, scan routing, and PDF export to shared Dart. Added Android and iPhone bridges with no backend or database. |
| 2026-12-07 16:20 | Built the Flutter Android APK. Flutter analysis and the three wire-format and privacy tests passed. |
| 2026-12-07 16:25 | Two Android emulators verified matching-code pairing, remote capture, a paired Host only scan, peer OCR, and local recovery after worker disconnect. |
| 2026-12-07 16:29 | Verified the Flutter Android export with PDFKit. The second page contains searchable OCR text. Built and verified the ARM64 APK signature. |
| 2026-12-07 16:34 | Xcode built the unsigned iOS simulator app. Installed and opened it on a dedicated iPhone 17 Pro simulator and captured the real Flutter UI. Physical Android–iPhone pairing remains pending. |
| 2026-12-07 17:09 | Added selectable two-phone and three-phone sessions, peer-specific tools, scan-role previews, and a visible, timed OCR handoff. |
| 2026-12-07 17:13 | Verified 3/3 connections on Android emulators, separate peer roles, automatic OCR reassignment with the recovery timer, and refilling the open slot. Android v0.3.1 APK signature and iPhone simulator build verified. |
| 2026-12-08 22:20 | Installed Flutter v0.3.1 on a physical Redmi Note 8 and verified the application opened. |
| 2026-12-08 22:20 | Recorded the three-emulator OCR reassignment and Host only workflows in v0.3.1. Prepared the six-slide submission deck, source ZIP, and copy for the submission form. |
| 2026-12-08 22:26 | Installed and launched the signed iOS v0.3.1 release build on a physical iPhone 13 mini. |
| 2026-12-08 22:28 | Built Android v0.3.1 build 6 with the five-character Nearby code used by iOS. Verified the formatting against three test vectors. |
| 2026-12-08 22:50 | Completed the v0.3.2 three-emulator walkthrough: matching pairing codes, expired prompt dismissal, role sharing, remote photo, private OCR, manual local recovery, automatic worker handoff, rejoining, and searchable PDF export. |
| 2026-12-08 22:54 | Built v0.3.3 with OCR line positions used to lay out selectable text. Six Flutter tests passed. The signed Android and iOS updates installed on a Redmi Note 8 and an iPhone 13 mini. |
| 2026-12-08 22:56 | Verified a two-column document on v0.3.3 using both peer and Host only OCR. Confirmed the exported PDF retains the original image and aligned, searchable text. |
| 2026-12-08 23:41 | Tested the new meeting flow on three Android emulators. Two peers transcribed sample clips locally. A late peer joined the active meeting and both reviewed contributions appeared on the original host timeline. |
| 2026-12-08 23:53 | Built the meeting-only Flutter v0.4.1 APK, verified its signature, and compiled the unsigned iPhone app. Packaged the six-slide PowerPoint, captioned demo, and source archive. Eight Flutter tests passed. The optional host LLM still needs an end-to-end run. |
| 2026-12-08 23:56 | Installed the final APK on an Android emulator and checked the meeting-only opening screen. Loaded the verified local model from device storage and generated an AI action note from a sample transcript on the host. |
