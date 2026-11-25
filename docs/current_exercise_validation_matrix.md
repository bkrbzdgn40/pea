# Current Exercise Validation Matrix

Bu belge, PEA içindeki **güncel hareket çalışma gerçeğinin ve ürün olgunluk (`ExerciseMaturity`) sınırının tek giriş noktasıdır**. Runtime catalog desteğini, R5/R6 SHA-pinned cihaz kayıtlarını, proje sahibinin metadata'sız fonksiyonel kontrollerini ve resmi çoklu cihaz kabulünü birbirine karıştırmadan gösterir.

Son güncelleme: **25 Kasım 2026**

## 1. Kanıt ve Olgunluk Seviyeleri

| Seviye | Anlamı | Sınırı |
| --- | --- | --- |
| Runtime support | Hareket güncel `ExerciseCatalog` içinde supported olarak kayıtlıdır ve production analiz yoluna bağlanır. | Tek başına gerçek cihaz başarı kanıtı değildir. |
| R5 / R6 Engineering Revalidated | `docs/beta/` içinde SHA-pinned profile build closure kaydı bulunur. | Bazı Wave A/B hareketlerinde final diagnostics JSON veya manifest `PASS` satırı eksiktir. |
| Current owner functional check | Proje sahibi 25 Temmuz 2026'da güncel build üzerinde hareketi çalıştırdığını bildirmiştir. | Cihaz, OS ve build SHA metadata'sı yoksa R6 `Blocked / Deferred` kanıtını geçersiz kılmaz. |
| Multi-device formal acceptance | Build SHA, cihaz sınıfı, kamera yönü ve pozitif/negatif senaryolarla tekrarlanabilir çoklu cihaz kabulüdür. | Henüz bütün catalog için tamamlanmış değildir. |

### `ExerciseMaturity` Sınıflandırma Kuralı (Depo Kanıtına Dayalı Katı Sınır)

- `validated` (**6**): `docs/beta/` içinde hem SHA-pinned profile diagnostics JSON export'u hem de manifest/raporda tam `PASS` closure kaydı bulunan hareketler (`squat`, `plank`, `hollow_hold`, `push_up`, `biceps_curl`, `lateral_raise`).
- `experimental` (**3**): R6 Wave C gerçek cihaz denemelerinde `rep_count = 0` ile `BLOCKED / DEFERRED` kaydedilen hareketler (`sit_up`, `triceps_dip`, `jumping_jack`). Metadata'sız owner smoke beyanı bu açık teknik engeli kapatmaz.
- `beta` (**25**): R6 `Engineering Revalidated` olup final diagnostics JSON'u veya manifest `PASS` kaydı eksik olan **7** hareket (`lunge`, `lying_leg_raise`, `romanian_deadlift`, `shoulder_press`, `front_raise`, `wall_sit`, `side_plank`), Wave C `Validation Pending` olan **2** hareket (`calf_raise`, `glute_bridge`) ve R5/R6 cihaz doğrulama kaydı bulunmayan **16** hareket.

## 2. Güncel Kaynak Anlık Görüntüsü

- İlk birleşik catalog anlık görüntüsü (tarihsel referans): `pose_estimation_app.tar(167).gz` (1 Ağustos 2026); mevcut durum bu repo üzerindeki doğrulanabilir `docs/beta/` kanıtlarına göre güncellenmiştir.
- Canonical hareket sayısı: **34**
- Runtime catalog durumu: **34/34 supported**
- Range-rep hareket: **30**
- Hold hareket: **4**
- `validated` (SHA-pinned JSON + PASS kanıtlı): **6/34**
- `beta` (kısmi R6 closure, `Validation Pending` veya cihaz kaydı yok): **25/34**
- `experimental` (R6 Wave C `Blocked / Deferred`, `rep_count = 0`): **3/34**
- Metadata'sız owner smoke check notu (25 Temmuz 2026): Eski listede yer alan hareketlerden 3 tanesi (`sit_up`, `triceps_dip`, `jumping_jack`) R6 Wave C SHA-pinned profile testlerinde `rep_count = 0` ile bloklu kalmıştır; bu nedenle "tamamı doğrulandı" iddiası geçerli değildir.
- Bütün 34 hareket için multi-device formal acceptance henüz tamamlanmamıştır.

Güncel doğru ürün ifadesi:

> Runtime `ExerciseCatalog` içinde **34 desteklenen** hareket vardır (`30 rangeRep`, `4 hold`). Depodaki tam SHA-pinned diagnostics JSON ve manifest `PASS` kanıtına göre yalnızca **6/34 hareket cihazda doğrulanmış (`validated`)** durumdadır; **25 hareket `Beta`**, R6'da `rep_count = 0` ile bloklu kalan **3 hareket `Deneysel` (`experimental`)** etiketlidir. Çoklu cihaz formal kabulü henüz tamamlanmamıştır.

Bu belgeden çıkarılmaması gereken ifade:

> 34 hareket bütün desteklenen cihazlarda, kamera koşullarında ve kullanıcı tiplerinde formal olarak doğrulanmıştır.

## 3. Güncel Hareket Matrisi

- `R5 / R6 durumu` sütunu doğrudan `docs/beta/r5-control-group-results.md`, `docs/beta/r6-wave-*-run-manifest.csv` ve ilgili R6 sonuç belgelerinden gelir.
- `Owner check` sütunu 25 Temmuz 2026 tarihli metadata'sız smoke beyanını yalnızca tarihsel not olarak korur; R6 blocker kanıtı olan hareketlerde `R6 blocker ile çelişkili (geçersiz sayıldı)` olarak işaretlenmiştir.
- `Maturity` sütunu `ExerciseCatalog` içindeki `ExerciseDefinition.maturity` değeriyle 1-1 eşleşmek zorundadır (bkz. `test/features/workout_analysis/application/current_exercise_validation_matrix_test.dart`).

| Canonical ID | Egzersiz | Engine / family | Runtime | R5 / R6 durumu | Owner check | Maturity | Formal multi-device kabul |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `squat` | Squat | `rangeRep` | Aktif | `R5 Engineering Revalidated` (SHA `f56d921`, JSON + PASS) | Başarılı bildirildi (25 Tem 2026) | `validated` | Tamamlanmadı |
| `plank` | Plank | `hold / plank` | Aktif | `R5 Engineering Revalidated` (SHA `f56d921`, JSON + PASS) | Başarılı bildirildi (25 Tem 2026) | `validated` | Tamamlanmadı |
| `hollow_hold` | Hollow Hold | `hold / hollowHold` | Aktif | `R6 Wave A PASS` (SHA `036a81f`, JSON + PASS) | Başarılı bildirildi (25 Tem 2026) | `validated` | Tamamlanmadı |
| `lunge` | Stationary Lunge | `rangeRep + alternating sidecar` | Aktif | `R6 Engineering Revalidated` (Wave B manifest `result` boş; STATIC/LIFE/PERSIST eksik) | Başarılı bildirildi (25 Tem 2026) | `beta` | Tamamlanmadı |
| `push_up` | Push-up | `rangeRep` | Aktif | `R5 Engineering Revalidated` (SHA `f56d921`, JSON + PASS) | Başarılı bildirildi (25 Tem 2026) | `validated` | Tamamlanmadı |
| `sit_up` | Sit-up | `rangeRep` | Aktif | `R6 Blocked / Deferred` (SHA `5390415`, `rep_count = 0`) | R6 blocker ile çelişkili (geçersiz sayıldı) | `experimental` | Tamamlanmadı |
| `crunch` | Crunch | `rangeRep` | Aktif | Kayıt yok | Kayıt yok | `beta` | Tamamlanmadı |
| `reverse_crunch` | Reverse Crunch | `rangeRep` | Aktif | Kayıt yok | Kayıt yok | `beta` | Tamamlanmadı |
| `biceps_curl` | Biceps Curl | `rangeRep` | Aktif | `R6 Wave A PASS` (SHA `db33f62`, JSON + PASS) | Başarılı bildirildi (25 Tem 2026) | `validated` | Tamamlanmadı |
| `lying_leg_raise` | Lying Leg Raise | `rangeRep` | Aktif | `R6 Engineering Revalidated` (post-fix JSON yok; Wave B manifest `result` boş) | Başarılı bildirildi (25 Tem 2026) | `beta` | Tamamlanmadı |
| `bent_knee_leg_raise` | Bent-Knee Leg Raise | `rangeRep` | Aktif | Kayıt yok (yalnız P1 setup notu) | Kayıt yok | `beta` | Tamamlanmadı |
| `standing_hamstring_curl` | Standing Hamstring Curl | `rangeRep` | Aktif | Kayıt yok | Kayıt yok | `beta` | Tamamlanmadı |
| `standing_hip_abduction` | Standing Hip Abduction | `rangeRep` | Aktif | Kayıt yok | Kayıt yok | `beta` | Tamamlanmadı |
| `triceps_dip` | Bench Dip | `rangeRep` | Aktif | `R6 Blocked / Deferred` (SHA `c39bee0`, `rep_count = 0`) | R6 blocker ile çelişkili (geçersiz sayıldı) | `experimental` | Tamamlanmadı |
| `romanian_deadlift` | Romanian Deadlift | `rangeRep` | Aktif | `R6 Engineering Revalidated` (final JSON yok; Wave B manifest `result` boş) | Başarılı bildirildi (25 Tem 2026) | `beta` | Tamamlanmadı |
| `good_morning` | Good Morning | `rangeRep` | Aktif | Kayıt yok | Kayıt yok | `beta` | Tamamlanmadı |
| `lateral_raise` | Lateral Raise | `rangeRep` | Aktif | `R6 Wave A PASS` (SHA `d1120a3`, JSON + PASS) | Başarılı bildirildi (25 Tem 2026) | `validated` | Tamamlanmadı |
| `shoulder_press` | Shoulder Press | `rangeRep` | Aktif | `R6 Engineering Revalidated` (final JSON yok; Wave B manifest `result` boş) | Başarılı bildirildi (25 Tem 2026) | `beta` | Tamamlanmadı |
| `overhead_triceps_extension` | Overhead Triceps Extension | `rangeRep` | Aktif | Kayıt yok | Kayıt yok | `beta` | Tamamlanmadı |
| `upright_row` | Upright Row | `rangeRep` | Aktif | Kayıt yok | Kayıt yok | `beta` | Tamamlanmadı |
| `calf_raise` | Calf Raise | `rangeRep` | Aktif | `Validation Pending` (Wave C çalıştırılmadı; dar bant açık) | Başarılı bildirildi (25 Tem 2026) | `beta` | Tamamlanmadı |
| `front_raise` | Front Raise | `rangeRep` | Aktif | `R6 Engineering Revalidated` (final JSON yok; video/kullanıcı onayı) | Başarılı bildirildi (25 Tem 2026) | `beta` | Tamamlanmadı |
| `glute_bridge` | Glute Bridge | `rangeRep` | Aktif | `Validation Pending` (Wave C çalıştırılmadı) | Başarılı bildirildi (25 Tem 2026) | `beta` | Tamamlanmadı |
| `wall_sit` | Wall Sit | `hold / wallSit` | Aktif | `R6 Engineering Revalidated` (final JSON yok; kullanıcı onayı) | Başarılı bildirildi (25 Tem 2026) | `beta` | Tamamlanmadı |
| `side_plank` | Side Plank | `hold / sidePlank` | Aktif | `R6 Engineering Revalidated` (SHA `8de075f` kısa hold var; Wave B CSV/tam seri eksik) | Başarılı bildirildi (25 Tem 2026) | `beta` | Tamamlanmadı |
| `jumping_jack` | Jumping Jack | `rangeRep` | Aktif | `R6 Blocked / Deferred` (SHA `da18509`, `rep_count = 0`) | R6 blocker ile çelişkili (geçersiz sayıldı) | `experimental` | Tamamlanmadı |
| `standing_hip_extension` | Standing Hip Extension | `rangeRep` | Aktif | Kayıt yok (yalnız P0 tek-cihaz kalibrasyon notu; dar bant açık) | Kayıt yok | `beta` | Tamamlanmadı |
| `standing_knee_raise` | Standing Knee Raise | `rangeRep` | Aktif | Kayıt yok | Kayıt yok | `beta` | Tamamlanmadı |
| `standing_straight_leg_raise` | Standing Straight-Leg Raise | `rangeRep` | Aktif | Kayıt yok | Kayıt yok | `beta` | Tamamlanmadı |
| `v_up` | V-Up | `rangeRep` | Aktif | Kayıt yok | Kayıt yok | `beta` | Tamamlanmadı |
| `frog_pump` | Frog Pump | `rangeRep` | Aktif | Kayıt yok (yalnız P1 setup notu) | Kayıt yok | `beta` | Tamamlanmadı |
| `lying_triceps_extension` | Lying Triceps Extension | `rangeRep` | Aktif | Kayıt yok | Kayıt yok | `beta` | Tamamlanmadı |
| `floor_chest_press` | Floor Chest Press | `rangeRep` | Aktif | Kayıt yok | Kayıt yok | `beta` | Tamamlanmadı |
| `y_raise` | Y Raise | `rangeRep` | Aktif | Kayıt yok | Kayıt yok | `beta` | Tamamlanmadı |

## 4. Tarihsel Kayıtların Kullanımı

Tarihsel beta bağlamının giriş noktaları:

- `docs/beta/README.md`
- `docs/beta/exercise-reliability-baseline.md`

Eski blocker, pending veya revalidated sonuçları geçmiş commit ve protokolün kanıtıdır. Yeni kanıt yeni tarih, build SHA, diagnostics JSON ve cihaz metadata'sıyla eklenir.

## 5. Formal Cihaz Kaydı Şablonu

| Alan | Değer |
| --- | --- |
| Tarih |  |
| Tester |  |
| Commit SHA |  |
| Build mode | `profile` / `release` |
| Cihaz modeli |  |
| OS ve sürüm |  |
| Kamera | front / back |
| Cihaz yönü | portrait / landscape |
| Egzersiz |  |
| Pozitif senaryo |  |
| Negatif senaryo |  |
| Beklenen sonuç |  |
| Gerçek sonuç |  |
| Diagnostics artifact |  |
| Sonuç | PASS / FAIL / BLOCKED |

Bu metadata doldurulmadan yapılan kontrol faydasız değildir; yalnızca formal kabul yerine fonksiyonel smoke check seviyesinde kalır.

## 6. Güncelleme Kuralı

Bu belge aşağıdaki durumlardan biri olduğunda aynı PR içinde güncellenmelidir:

- `ExerciseType` listesi değişirse
- Bir hareket supported / unsupported veya `ExerciseMaturity` (`validated` / `beta` / `experimental`) olarak değiştirilirse
- Primary engine veya hold family değişirse
- Yeni SHA-pinned formal cihaz sonucu eklenirse
- Tarihsel bir finding güncel build üzerinde yeniden açılırsa

Catalog ile doküman arasındaki canonical ID veya `maturity` farkı test hatasıdır. Eski beta kayıtları güncel build'e göre yeniden yazılmaz.
