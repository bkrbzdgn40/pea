# Beta Validation Archive

`docs/beta/` altındaki belgeler, belirli eski commit'ler, cihazlar ve validation turları için oluşturulmuş **tarihsel mühendislik kanıtlarıdır**.

Bu klasördeki `PASS`, `Blocked / Deferred`, `Validation Pending`, risk, destek sayısı veya roadmap ifadeleri güncel build'in otomatik ürün durumu değildir.

Güncel yorum sırası:

1. Runtime desteği için güncel `ExerciseCatalog` ve audit testleri
2. Güncel ürün çalışma beyanı için `docs/current_exercise_validation_matrix.md`
3. Eski failure ve closure bağlamı için bu klasördeki SHA-pinned belgeler

Tarihsel kayıtlar silinmemelidir. Eski bir failure güncel build üzerinde çözülmüş görünse bile eski belge kendi commit/tur bağlamında korunur; yeni sonuç ayrı tarih ve SHA ile kaydedilir.

## Özellikle Yanlış Okunmaması Gereken Kayıtlar

Aşağıdaki R6 belgeleri ait oldukları eski turda blocker kaydetmiştir:

- `r6-wave-c-jumping-jack-results.md`
- `r6-wave-c-sit-up-results.md`
- `r6-wave-c-triceps-dip-results.md`

Bu üç kayıt R6 Wave C'de `rep_count = 0` (`Blocked / Deferred`) ürettiği için güncel matriste de bloklu kalır ve ilgili hareketler `experimental` (`Deneysel`) seviyesinde işaretlenir. Proje sahibinin 25 Temmuz 2026 tarihli metadata'sız smoke beyanı bu R6 teknik kanıtını geçersiz kılmaz; güncel 34 hareketlik doğrulama ve olgunluk durumu için `docs/current_exercise_validation_matrix.md` esas alınır.
