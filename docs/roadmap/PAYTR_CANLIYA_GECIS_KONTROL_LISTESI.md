# PayTR Canlıya Geçiş Kontrol Listesi

Bu liste, PayTR mağaza (merchant) onayı alındıktan sonra ödeme akışını ve Market özelliğini canlıya açmadan önce tamamlanması gereken maddeleri toplar. Tüm maddeler doğrulanana kadar istemci derlemelerinde `--dart-define=MARKET_ENABLED=false` (varsayılan) korunmalıdır.

## Ön koşul
- PayTR merchant onayının tamamlanmış olması; `PAYTR_MERCHANT_ID`, `PAYTR_MERCHANT_KEY` (Secret Manager) ve `PAYTR_MERCHANT_SALT` (Secret Manager) ile `PAYTR_MERCHANT_OK_URL` / `PAYTR_MERCHANT_FAIL_URL` HTTPS adreslerinin tanımlanması.

## Kontrol maddeleri

1. **Callback HTTP 400 / yeniden gönderim davranışı (`functions/src/payments/paytr/paytr_callback_handler.ts`)**
   - **Sorun:** PayTR, Bildirim URL'den HTTP `200` düz metin `OK` yanıtı almadığı sürece aynı callback bildirimini belirli aralıklarla yeniden gönderir. `0.2` (`fix/faz0-0.2-paytr-defaults`) sonrasında `test_mode` uyuşmazlığında HTTP `400`, eşleşmeyen/tanımsız sipariş redlerinde HTTP `404`/`409` dönülmektedir.
   - **Yapılacak:** Geçici hatalarda (Firestore kesintisi / `500`) PayTR'nin yeniden denemesini koruyup, geçerli HMAC imzalı kalıcı redlerde (`test_mode` uyuşmazlığı, `amount_mismatch`, `currency_mismatch`) siparişi `paid` yapmadan kalıcı `rejected` + denetim/uyarı kaydı yazıp PayTR'ye `OK` dönerek sonsuz yeniden gönderimi kesme stratejisini uygula. Ayrıca canlı modda PayTR'nin `test_mode` alanını boş/`null` mı yoksa `'0'` mı gönderdiğini sandbox/canlı geçişte teyit et.

2. **`X-Forwarded-For` ve `req.ip` değerlerinin sandbox'ta loglanıp doğrulanması (`functions/src/payments/paytr/payment_request_context.ts`)**
   - **Sorun:** `0.2` ile `readClientIp` sahtelenebilen sol XFF öneklerini yok sayıp sağdaki son XFF elemanını (veya `req.ip`) okuyacak şekilde sertleştirildi; ancak gerçek Cloud Functions v2 / Cloud Run (`cloudfunctions.net`) veya varsa harici Load Balancer topolojisinde gelen başlık sırası çalışma zamanında doğrulanmadı.
   - **Yapılacak:** Sandbox ortamında tek seferlik kontrollü inceleme için istemciden (ve sahte `X-Forwarded-For` başlığı eklenmiş test isteğinden) `request.headers['x-forwarded-for']`, `request.ip` ve `readClientIp` çıktısını logla; PayTR `get-token` `user_ip` tutarlılık kontrolünün geçtiğini doğruladıktan sonra geçici logu temizle (kalıcı PII/IP logu bırakma).

3. **`functions/.env.<project>` içinde `PAYTR_TEST_MODE` ve `PAYTR_DEBUG_ON` tanımı (`functions/src/index.ts`)**
   - **Sorun:** `0.2` ile `PAYTR_TEST_MODE` ve `PAYTR_DEBUG_ON` için tehlikeli `{default: 1}` varsayılanları kaldırıldı; değer verilmezse deploy hata verir.
   - **Yapılacak:** Sandbox projesinde `PAYTR_TEST_MODE=1` ve `PAYTR_DEBUG_ON=1`, prod projesinde `PAYTR_TEST_MODE=0` ve `PAYTR_DEBUG_ON=0` olacak şekilde `functions/.env.<project>` (git-ignore'lu) yapılandırmalarını açıkça tanımla.

4. **Kalem `0.4` — Ödeme WebView host allowlist (`lib/features/market/application/payments/market_payment_navigation_policy.dart`)**
   - **Sorun:** Ödeme WebView politikası şu anda herhangi bir `https` host'una izin veriyor.
   - **Yapılacak:** Ana frame navigasyonunu yalnızca PayTR host'ları (`www.paytr.com` / `paytr.com`), yapılandırılmış merchant `ok`/`fail` URL'leri ve doğrulanmış banka 3D-Secure ACS host listesiyle sınırla; `https://evil.example` gibi bilinmeyen host'ları engellediğini birim testiyle doğrula.

5. **Kalem `1.9` — Firebase App Check, oran sınırı ve functions E2E (`functions/src/index.ts`, `payment_session_handler.ts`, `firebase_bootstrap.dart`)**
   - **Sorun:** Anonim kimlik doğrulama + yeni `Idempotency-Key` ile sınırsız sipariş ve PayTR `get-token` isteği başlatılabiliyor; router E2E testi eksik.
   - **Yapılacak:** İstemcide `firebase_app_check` (Play Integrity / DeviceCheck), ödeme endpoint'lerinde App Check doğrulaması (önce monitor, sonra enforce), `uid` başına zaman pencereli oturum/sipariş kotası (ör. 10 dakikada 5) ve emulator/supertest router E2E testlerini ekle.

6. **Kalem `2.9` — Ödeme oturumu lease / TTL (`functions/src/payments/paytr/payment_session_repository.ts`)**
   - **Sorun:** Oturum rezervasyonu `in_progress` durumunda yarıda kalırsa lease/TTL olmadığı için aynı `Idempotency-Key` veya oturum kilitli kalabilir.
   - **Yapılacak:** Rezervasyon belgesine lease/TTL süresi ekle; süresi dolmuş `in_progress` rezervasyonların güvenli şekilde devralınmasını veya temizlenmesini emulator testiyle doğrula.

7. **PayTR sandbox uçtan uca 3DS denemesi ve `MARKET_ENABLED` açılışı**
   - **Yapılacak:** Yukarıdaki 1–6 maddeleri tamamlandıktan sonra `--dart-define=MARKET_ENABLED=true` ve `--dart-define=PAYTR_API_BASE_URL=...` ile gerçek Android ve iOS cihazlarda en az 2–3 farklı banka 3DS test senaryosunu uçtan uca çalıştır (session oluşturma → WebView 3DS → callback kesinleşmesi → status sorgusu → başarılı/başarısız/iptal akışları). Tüm kontroller geçmeden prod derlemelerde `MARKET_ENABLED` `false` kalmalıdır.
