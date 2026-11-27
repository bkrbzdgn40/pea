# Uzun Oturum Performans Profili (`2.7`)

Bu klasör, kamera frame churn ve 15 dakikalık uzun egzersiz oturumu ölçümleri için redakte edilmiş sonuç özetlerini ve çalışma rehberini içerir.

## 1. Gizlilik ve 0.1 Güvenlik Kuralları

- **Ham `adb logcat` veya `dumpsys` dökümlerini asla commit etmeyin** (`performance_logs/` ve `*.logcat*` git-ignore kapsamındadır).
- Ölçüm aracı [`tool/long_session_profile.dart`](../../tool/long_session_profile.dart) yalnızca `--pid=<app_pid>` filtresiyle bellek içinde sayım yapar; ham satırları diske yazmaz.
- Üretilen JSON / Markdown özetlerinde **cihaz seri numarası, kullanıcı/hesap bilgisi (e-posta, uid, OS kullanıcı adı), dosya yolları, IP/konum ve token/API anahtarları** bulunmaz; varsa otomatik olarak `[REDACTED]` ile temizlenir.
- Ölçülemeyen ya da gözlenmeyen alanlar `0` ile doldurulmaz, `null` / `—` bırakılır ("Sahte veri yok" ilkesi).

---

## 2. Ön Koşullar (Cihaz Üzerinde Ölçüm İçin)

1. `adb` bağlı bir Android cihaz doğrulayın (`adb devices`).
2. `CameraFrameBackpressure[...]` günlükleri yalnız **profile** (önerilen) ve **debug** derlemelerinde yayımlanır (`kReleaseMode == false`). Uzun oturum ölçümünü **profile** derlemesiyle yapın.
   - **Windows geliştirme ortamı notu (JDK 21):** Makinede Android Studio JDK 25 seçip Gradle 8.14 hatası veriyorsa global Flutter ayarını değiştirmeden geçici kabuk ortamıyla `profile` APK üretebilirsiniz:
     ```powershell
     Push-Location android
     try {
       $env:JAVA_HOME = "C:\Program Files\Eclipse Adoptium\jdk-21.0.11.10-hotspot"
       $env:PATH = "$env:JAVA_HOME\bin;$env:PATH"
       .\gradlew.bat assembleProfile
     } finally {
       Pop-Location
     }
     ```
   - Veya bağlı cihazda doğrudan: `flutter run --profile`
3. Cihazda uygulamayı açın, **Canlı Analiz** ekranına girip egzersizi başlatın (15 dakikalık ölçüm boyunca ekran uyanık ve aktif oturumda olmalıdır; örneğin Squat veya Hold/Standing senaryosu).

---

## 3. 15 Dakikalık Ölçüm Nasıl Çalıştırılır?

### PowerShell (Windows)

```powershell
dart run tool/long_session_profile.dart `
  --duration-seconds 900 `
  --sample-interval-seconds 60 `
  --device-class mid `
  --exercise squat `
  --label live-analysis `
  --output docs/perf/results/latest-summary.json `
  --markdown-output docs/perf/results/latest-summary.md
```

Birden fazla `adb` hedefi varsa `--serial <cihaz_id>` ekleyebilirsiniz; seri numarası yalnızca `adb -s` çağrısında kullanılır ve çıktılara yazılmaz.

### Bash (macOS / Linux)

```bash
dart run tool/long_session_profile.dart \
  --duration-seconds 900 \
  --sample-interval-seconds 60 \
  --device-class mid \
  --exercise squat \
  --label live-analysis \
  --output docs/perf/results/latest-summary.json \
  --markdown-output docs/perf/results/latest-summary.md
```

*(İsteğe bağlı olarak Flutter DevTools Performance zaman çizelgesi açık tutulup UI / Raster frame `p95` değerleri de aşağıdaki şablona eklenebilir.)*

---

## 4. Referans Baz Değerleri ve `[2.7]` Kabul Kriterleri

- **Baz değer (`C-02`, ~42 sn logcat):** `78 GC` (~`111.4 GC/dk`), `4145` LOS nesnesi (~`626 MB` toplam ayrım), `43 ms` suspend-all duraklaması, `3× Image buffer dropped`.
- **Hedef kabul kriterleri (`docs/roadmap/PEA_KALITE_ROADMAP_2026-11-24.md` §[2.7]):**
  - 15 dakikalık oturumda crash / PID yeniden başlatması yok (`processRestartOrCrashDetected = false`).
  - Termal throttle yok (`thermalThrottleDetected = false`, yani `Current Status < 2 / MODERATE`).
  - `GC / dakika` değerinde baz ölçüme kıyasla en az `%50` düşüş (`<= 55.7 GC/dk`; hedef belirgin daha düşük).
  - `Analiz fps p50 >= 8` (`forwardedFps.p50 >= 8.0`).

---

## 5. Boş Sonuç Şablonu

> Cihaz ölçümü tamamlandığında aşağıya yalnızca **redakte edilmiş özet** işlenir. Ölçüm çalıştırılmadan önce tüm metrikler `—` / `null` kalır.

### Oturum Özeti

| Alan | Değer | Not |
| --- | --- | --- |
| Tarih (UTC) | `—` | `capturedAtUtc` |
| Commit SHA | `—` | `git rev-parse HEAD` |
| Derleme Modu | `profile` | `debug` / `profile` |
| Cihaz Sınıfı / Model | `—` | Örn. `mid` / üretici + model (seri no yok) |
| Android Sürümü / API | `—` | Örn. `14` (API `34`) |
| Egzersiz | `squat` | 15 dakikalık oturum |
| Planlanan / Gerçekleşen Süre (sn) | `900` / `—` | `actualDurationSeconds` |
| Crash / PID Restart | `—` | Hedef: `no` |

### Kamera Akışı & Frame Backpressure (`CameraFrameBackpressure`)

| Metrik | Değer | Kabul Eşiği |
| --- | --- | --- |
| Pencere Sayısı (`windowCount`) | `—` | `> 0` |
| Toplam Callback / Forwarded | `—` / `—` | Bilgi |
| Droplar (`busy` / `interval` / `inactive` / `error`) | `—` / `—` / `—` / `—` | `handlerError == 0` |
| Kamera Kaynak FPS (`min` / `p50` / `p95` / `max`) | `—` / `—` / `—` / `—` | Hedef kaynak: `15 fps` (fallback `100 ms`) |
| Analiz (`forwardedFps`) (`min` / `p50` / `p95` / `max`) | `—` / `—` / `—` / `—` | **`p50 >= 8.0`** |

### ART GC & Bellek (`dumpsys meminfo`)

| Metrik | Değer | Kabul Eşiği / Baz |
| --- | --- | --- |
| Toplam ART GC Sayısı | `—` | Bilgi |
| GC / Dakika | `—` | **Baz ~111.4 GC/dk -> >= %50 düşüş** |
| LOS Nesne Sayısı (`losObjectsFreedTotal`) | `—` | Baz: ~42 sn'de `4145` |
| En Uzun GC Pause / p95 Toplam GC (ms) | `—` / `—` | Baz max pause: `43 ms` |
| `TOTAL PSS` (Başlangıç / Tepe / Bitiş / Delta KB) | `—` / `—` / `—` / `—` | Monoton sızıntı yok |
| `Java Heap` (Başlangıç / Tepe / Bitiş KB) | `—` / `—` / `—` | Bilgi |
| `Native Heap` (Başlangıç / Tepe / Bitiş KB) | `—` / `—` / `—` | Bilgi |
| `Graphics` (Başlangıç / Tepe / Bitiş KB) | `—` / `—` / `—` | Bilgi |

### Termal Durum (`dumpsys thermalservice`) & DevTools

| Metrik | Değer | Kabul Eşiği |
| --- | --- | --- |
| Başlangıç / Tepe Termal Durum | `—` / `—` | Hedef: `NONE (0)` veya `LIGHT (1)` |
| Termal Throttle (`Current Status >= 2`) | `—` | **Hedef: `no`** |
| Cilt Sıcaklığı `mType=3` (Başlangıç / Tepe / Bitiş °C) | `—` / `—` / `—` | Bilgi |
| DevTools UI Frame `p95` (ms) | `—` | İsteğe bağlı (DevTools) |
| DevTools Raster Frame `p95` (ms) | `—` | İsteğe bağlı (DevTools) |
