# Pose Replay Harness & Fixture Set (`[1.5a]`)

Bu dizin, kameraya ve ML Kit platform kanalına ihtiyaç duymadan üretim analiz hattını (`WorkoutController`, `WorkoutFrameProcessor`, `WorkoutFramePosePipeline`, egzersiz koordinatörleri ve `WorkoutSessionLifecycleController`) deterministik `PoseFrame` akışlarıyla besleyen replay altyapısını içerir.

## Çalıştırma

Tüm replay testlerini ve commit edilmiş fixture'ları yerelde veya CI'da çalıştırmak için:

```bash
flutter test test/replay/
```

## Dizin Düzeni

```text
test/replay/
├── fixtures/
│   └── <exercise>/
│       ├── <id>.landmarks.jsonl
│       └── <id>.expected.json
├── replay_fixture_io.dart
├── replay_harness.dart
├── replay_harness_test.dart
├── replay_models.dart
├── synthetic_pose_fixture_builder.dart
└── README.md
```

- `<exercise>` klasör adı, `ExerciseType.id` (`snake_case`, örn. `squat`, `plank`) ile birebir eşleşmelidir.
- Her `.landmarks.jsonl` dosyasının yanında aynı `<id>` ön ekine sahip bir `.expected.json` dosyası zorunludur.

## `.landmarks.jsonl` Formatı

Her satır tek bir kareyi (frame) temsil eden bağımsız bir JSON nesnesidir:

```json
{"timestampMs":0,"landmarks":[[0.0,0.0,0.0,0.0], ...]}
```

Kurallar:
- Yalnızca `timestampMs` ve `landmarks` anahtarlarına izin verilir; **kamera görüntüsü, pixel verisi, base64 veya video baytları kesinlikle yasaktır.**
- `timestampMs`: milisaniye cinsinden negatif olmayan tam sayı; akış boyunca monotonik artan veya eşit (`>=` önceki kare) olmalıdır. Orijinal zaman damgaları korunur (`ReplayHarness` saat enjeksiyonunu doğrudan bu değerlerden türetir).
- `landmarks`: `PoseLandmarkType.values` (`0..32`) sırasıyla **tam 33 nokta** içeren dizi. Her nokta `[x, y, z, likelihood]` biçiminde 4 sonlu sayıdan oluşur; `likelihood` alanı `[0.0, 1.0]` aralığındadır. Algılanmayan yan noktalar `[0.0, 0.0, 0.0, 0.0]` olarak temsil edilebilir.

## `.expected.json` Formatı

```json
{
  "exercise": "squat",
  "repCount": 2,
  "holdSeconds": null,
  "holdToleranceSeconds": 0.3,
  "scoreRange": {
    "min": 85.0,
    "max": 98.0
  },
  "qualityLabels": [
    "measurementQuality:high",
    "repValidation:valid"
  ],
  "knownFailure": null
}
```

Alanlar ve **"sahte veri yok" ilkesi**:
- Bilinmeyen veya ilgili egzersize uygulanamayan metrikler **`0` değil `null` olmak zorundadır** (ör. hold egzersizlerinde `repCount: null`, `scoreRange: null`; rep egzersizlerinde `holdSeconds: null`).
- `repCount`: Beklenen tamamlanmış tekrar sayısı (`±0` toleransla kontrol edilir).
- `holdSeconds` / `holdToleranceSeconds`: Beklenen hold süresi (saniye) ve toleransı (varsayılan `0.3` sn).
- `scoreRange`: Oturum ortalama tekrar skoru için kapsayıcı `[min, max]` aralığı (`0..100`).
- `qualityLabels`: Çıktıda mutlaka bulunması beklenen kanonik kalite etiketleri (ör. `measurementQuality:high|moderate|limited|insufficient|unknown`, `repValidation:valid|lowConfidence|invalid`, `holdFormBreak`).
- `knownFailure`: Bilinen hatalı davranış notu (`String?`).

## `knownFailure` Etiketi ve Ratchet Kuralı

Gerçek poz verisiyle yakalanmış ancak motor iyileştirmesi Faz 2'ye bırakılmış davranışlar `knownFailure` alanına açık gerekçe yazılarak kaydedilir:
- `knownFailure != null` ve sonuçlar beklentiyle uyumsuzsa fixture **bilinen hedef (`knownFailure`)** olarak raporlanır ve test suite'ini kırmaz; böylece sorun gizlenmeden takip edilir.
- Bir düzeltme sonrasında `knownFailure` etiketli fixture beklenmedik biçimde tamamen **geçmeye başlarsa** (`unexpectedPass`), `ReplayHarness` bunu hata sayar; etiket bilinçli olarak `null` yapılıp kazanım kilitlenmeden test yeşil olmaz (tek yönlü ratchet).

## Veri Gizliliği ve Rıza Notu (Public Repo Politikası)

- Bu başlangıç fazında (`[1.5a]`) yalnızca kodla üretilmiş **sentetik** geometrik fixture'lar (`synthetic_*`) bulunur; gerçek insan kaydı yoktur.
- Sonraki fazlarda (`[1.5c]`) eklenecek gerçek landmark kayıtları biyometrik hareket verisi sayılabileceğinden:
  1. Yalnızca proje sahibinin **kendi açık rızasıyla** aldığı kayıtlar eklenebilir; üçüncü kişilere veya son kullanıcılara ait veri kesinlikle eklenmez.
  2. Ham video, fotoğraf veya cihaz/konum/kimlik metaverisi içeren alanlar kaydedilmez ve repo'ya alınmaz.
  3. Depo herkese açık (public) olduğu için eklenen her gerçek fixture dosyası commit öncesinde satır satır gözden geçirilir.
