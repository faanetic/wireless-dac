# Wireless DAC — Android → iPhone 6 (iOS 12.5.8) via UDP

Streaming audio sistem Android (PCM 16-bit LE, 48 kHz, stereo, tanpa kompresi) lewat Wi-Fi/Hotspot ke iPhone 6 → jack 3.5 mm.

## Struktur
```
WirelessDAC/
├── .github/workflows/build-ios12.yml   # CI: build IPA unsigned (macos-15, Xcode 16.4)
├── android/                            # Proyek Android Studio (Kotlin)
│   ├── settings.gradle.kts, build.gradle.kts, gradle.properties
│   └── app/src/main/
│       ├── AndroidManifest.xml
│       ├── res/layout/activity_main.xml, res/values/strings.xml
│       └── java/com/example/wirelessdac/
│           ├── MainActivity.kt         # UI + izin + MediaProjection
│           ├── AudioStreamService.kt   # Foreground service + AudioPlaybackCapture
│           └── UdpAudioSender.kt
└── ios/
    ├── project.yml                     # spec XcodeGen -> WirelessDAC.xcodeproj
    └── WirelessDAC/
        ├── Info.plist (UIBackgroundModes: audio), LaunchScreen.storyboard
        ├── AppDelegate.swift, ViewController.swift   # UIKit
        ├── UdpReceiver.swift           # POSIX socket/bind/recv
        ├── JitterBuffer.swift          # reorder + priming + loss/underrun/overflow
        ├── AudioPlayer.swift           # AVAudioEngine + AVAudioPlayerNode
        └── NetworkInfo.swift           # IP lokal (en0 / bridge100)
```

## Protokol
UDP port 50005 · paket 1284 B = header 4 B (`seq` UInt32 Big-Endian) + 320 frame × 4 B (PCM16 LE interleaved L,R).
≈150 paket/detik ≈ 1,5 Mbps. Sequence awal acak di sisi Android; iOS me-reset buffer bila stream diam >1 detik atau seq melompat jauh.

## Build Android
1. Buka folder `android/` di Android Studio (Koala+; JDK 17). Biarkan Gradle sync (wrapper 8.9 diunduh otomatis).
2. `Build > Build APK(s)` atau CLI: `cd android && gradle wrapper && ./gradlew assembleDebug`
3. APK: `android/app/build/outputs/apk/debug/app-debug.apk`

Pemakaian: isi IP iPhone + port → **Start** → izinkan RECORD_AUDIO & dialog "mulai merekam/cast" (pilih *seluruh layar*) → putar musik. Stop lewat tombol di app atau notifikasi.
Indikator **Level** di app Android menunjukkan puncak amplitudo; `0` terus-menerus berarti tidak ada audio tertangkap.

### Batasan DRM / AudioPlaybackCapture
- Aplikasi dapat menolak ditangkap (`allowAudioPlaybackCapture="false"` atau `setAllowedCapturePolicy(ALLOW_CAPTURE_BY_NONE)`). Netflix, Disney+, banyak app video/streaming berDRM → **hasilnya hening** (tanpa error).
- Hanya usage `MEDIA`, `GAME`, `UNKNOWN` yang ditangkap. Panggilan telepon/VoIP dan suara sistem tertentu tidak bisa.
- App dengan targetSdk ≤ 28 secara default tidak bisa ditangkap.
- Audio tetap berbunyi di speaker Android; turunkan/mute sendiri bila perlu.
- Latensi total realistis ±80–150 ms (capture Android + jaringan + buffer). Cocok untuk musik, bukan lip-sync video.

## Build IPA via GitHub Actions
1. Push repo ke GitHub (branch `main`).
2. Tab **Actions → Build iOS 12 IPA (unsigned) → Run workflow** (atau otomatis saat push ke `ios/**`).
3. Unduh artifact **WirelessDAC-ipa** → `WirelessDAC.ipa`.

Build lokal di Mac: `brew install xcodegen && cd ios && xcodegen generate && open WirelessDAC.xcodeproj`.

> Catatan: target 12.0 (<12.2) membuat Xcode menyertakan `libswift*.dylib` di dalam app. Itu normal; jika instalasi menolak dylib unsigned, aktifkan langkah `ldid -S` di workflow (sudah menandatangani dylib + binary).

## Instal ke iPhone 6 jailbreak
1. Pastikan **AppSync Unified** terpasang (Cydia/Sileo repo `https://cydia.akemi.ai/`).
2. Salin `.ipa` ke iPhone (scp/SFTP/AirDrop-ke-Filza), buka dengan **Filza** → *Install*. Atau lewat SSH: `appinst /var/mobile/Documents/WirelessDAC.ipa` (paket *IPA Installer Console*), lalu `uicache`.
3. Sambungkan iPhone ke Wi-Fi/Hotspot yang sama dengan Android, buka app, catat IP, colok headphone/kabel AUX ke jack 3.5 mm, tekan **Start Listening**.

## Tuning
- Putus-putus/kretek: naikkan jitter buffer (6 → 10 paket). Latensi terlalu tinggi: turunkan ke 4.
- Hotspot Android biasanya lebih stabil daripada router ramai (kurangi interferensi 2,4 GHz; pakai 5 GHz bila ada).
- Matikan penghemat baterai untuk app Android; iPhone: biarkan app berjalan, background audio menjaga proses tetap hidup saat layar mati.
- Jika tidak ada suara di iPhone: cek mute-switch tidak memengaruhi `.playback`, volume, dan baris **Output** di app (harus *Headphones*).
