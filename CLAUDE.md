# PEA Geliştirme Kuralları

## KVKK ve Hesap Silme Kuralı

**Yeni koleksiyon eklerken silme yolunu güncelle.**

Kullanıcıya ait veri tutan herhangi bir yeni Firestore koleksiyonu/alt koleksiyonu (`users/{uid}/**` veya üst düzey `uid`/`ownerId`/`users/{uid}` referanslı belge) ya da cihaz içi kalıcı depolama (`SharedPreferences`, outbox, dosya önbelleği) eklenirken aşağıdaki adımların tümü aynı PR içinde güncellenmelidir:

1. **Sunucu tarafı silme/anonimleştirme ([functions/src/account/delete_user_data.ts](functions/src/account/delete_user_data.ts)):**
   - `users/{uid}` altındaki yeni alt koleksiyonlar `DELETED_USER_SUBCOLLECTIONS` listesine eklenmeli ve `deleteUserData` içindeki `recursiveDelete` kapsamı doğrulanmalıdır.
   - Yasal saklama/muhasebe/ödeme bütünlüğü gerektiren yeni üst düzey veya sipariş bağlantılı koleksiyonlar `ANONYMIZED_OR_CLEANED_TOP_LEVEL_COLLECTIONS` kapsamına alınmalı; `uid`, `ownerId`, `customer` ve diğer PII/token alanları silinmeli veya anonimleştirilmelidir.
2. **İstemci ve yerel temizlik ([lib/features/workout_analysis/application/user_data_management_controller.dart](lib/features/workout_analysis/application/user_data_management_controller.dart)):**
   - Yeni outbox veya `SharedPreferences` anahtarları `AchievementEventOutbox.clearForOwner` / `clearNonOtherOwnerSharedPreferences` (ve ilgili controller/provider geçersizleştirme adımları) tarafından temizlenmelidir.
3. **Kapsam ve emulator testleri:**
   - [functions/test/delete_user_data_collections.test.ts](functions/test/delete_user_data_collections.test.ts) (`firestore.rules`, `lib/core/firebase/firestore_paths.dart` ve `functions/src/**` karşılaştırması) yeşil kalmalıdır.
   - [functions/test/delete_user_data.emulator.test.ts](functions/test/delete_user_data.emulator.test.ts) içinde yeni koleksiyon tohumlanıp `deleteUserData` sonrası `0` belge kaldığı doğrulanmalıdır.
