# CoreChat Mobil

CoreChat Mobil, `https://corechat.fun/` sunucusunun `/api/mobile` uç noktalarını kullanan Flutter tabanlı bir gerçek zamanlı sohbet istemcisidir. Uygulama hem mobil hem de masaüstü için modern bir kullanıcı deneyimi sunar ve özellikle grup sohbetleri, arkadaş listesi yönetimi ve anlık sesli görüşme desteğine odaklanır.

## Genel Bakış

- Flutter tabanlı istemci uygulama
- API sunucusu: `https://corechat.fun/`
- Ana hedeflenen platformlar: Android, Windows
- Tema: koyu arayüz + turuncu vurgu renkleri

## Öne Çıkan Özellikler

- Kullanıcı kimlik doğrulama
  - Güvenlik kodu / Turnstile destekli giriş
  - Kayıt, e-posta onayı, doğrulama kodu yeniden gönderme
  - Şifre unuttum ve token ile şifre sıfırlama
- Oturum yönetimi
  - `shared_preferences` kullanarak access/refresh token saklama
  - Otomatik token yenileme
  - Güvenli çıkış
- Sohbet özellikleri
  - Direkt mesajlaşma
  - Grup sohbetleri
  - Grup davetleri yönetimi
  - Mesaj silme
  - Okunma durumları
- Dosya ve medya desteği
  - Dosya ekleri gönderme
  - Görüntü önizleme
  - Dosya indirip kaydetme
- Profil yönetimi
  - Profil fotoğrafı güncelleme
  - Zil sesi seçme ve yükleme
  - Nickname güncelleme
  - Şifre değiştirme
- Gerçek zamanlı güncellemeler
  - `signalr_core` üzerinden canlı mesaj bildirimleri
  - Mesaj, çağrı ve grup olayları için anlık yenileme
- Sesli arama desteği
  - Doğrudan kullanıcı aramaları
  - Grup sesli oda entegrasyonu
  - Android için foreground ses hizmeti
- Yönetici paneli
  - Admin/SuperAdmin kullanıcı yönetimi
  - Şikayet / bildirim çözme
  - Ban / silme / terfi işlemleri

## Mimari ve Ana Bileşenler

- `lib/main.dart`
  - Uygulama başlangıcı ve ana sayfa akışı
  - Kimlik doğrulama, ana kabuk, sohbet sayfaları, profil ve yönetim ekranları
- `lib/src/core/api_client.dart`
  - HTTP isteği katmanı
  - API uç nokta çağrıları, oturum yönetimi, dosya yükleme ve indirme
- `lib/src/core/app_controller.dart`
  - Uygulama durumu, oturum yönetimi ve gerçek zamanlı olay işleme
- `lib/src/core/realtime_service.dart`
  - SignalR bağlantısı ve gerçek zamanlı olay akışı
- `lib/src/core/voice_call_service.dart`
  - WebRTC tabanlı sesli arama oturumu yönetimi
- `lib/src/core/notification_service.dart`
  - Yerel bildirim kanalları ve bildirim gösterimi
- `lib/src/core/models.dart`
  - Kullanıcı, sohbet, grup, mesaj ve yönetim modeli tanımları

## Desteklenen Platformlar

- Android
- Windows

Web platformu projede korunmuştur, ancak ana kullanım alanı masaüstü ve mobil uygulamalardır.

## Bağımlılıklar

- `flutter`
- `cupertino_icons`
- `http`
- `shared_preferences`
- `file_picker`
- `intl`
- `signalr_core`
- `flutter_webrtc`
- `url_launcher`

Geliştirme bağımlılıkları:

- `flutter_test`
- `flutter_lints`

## Kurulum ve Çalıştırma

1. Flutter SDK kurulumu ve proje dizinine geçiş:

```powershell
cd c:\Users\kerem\Documents\mobil_projeler\corechat_mobil
flutter pub get
```

2. Uygulamayı çalıştırma:

```powershell
flutter run -d windows
flutter run -d android
```

> Not: Android için cihaz ya da emülatör bağlı olmalıdır.

## Android Özel Notları

- `android/app/src/main/AndroidManifest.xml` içinde gerekli izinler tanımlanmıştır:
  - `INTERNET`
  - `ACCESS_NETWORK_STATE`
  - `POST_NOTIFICATIONS`
  - `RECORD_AUDIO`
  - `FOREGROUND_SERVICE`
  - `WAKE_LOCK`
- `android/app/src/main/kotlin/com/example/corechat_mobil/MainActivity.kt`
  - `MethodChannel` üzerinden `corechat/voice_background` ve `corechat/notifications` entegrasyonları
  - Android 33 ve sonrası için bildirim izni isteme
- `android/app/src/main/kotlin/com/example/corechat_mobil/VoiceForegroundService.kt`
  - Mikrofon kullanımı için foreground service desteği

## Kullanım Akışı

- Uygulama açıldığında oturum varsa arka planda oturum yüklenir ve SignalR bağlantısı başlatılır.
- Kullanıcı giriş veya kayıt ekranından kimlik doğrulamasını tamamladıktan sonra sohbet paneline yönlendirilir.
- Sohbet panelinden direkt mesajlar ve gruplar arasında geçiş yapılabilir.
- Kullanıcı arama ekranında kullanıcı ismi, takma ad veya CORE kodu ile arama yapılabilir.
- Grup sohbetleri içinde grup bilgisi ekranından davet, üyelik yönetimi ve sesli oda oluşturma işlemleri yapılabilir.
- Aktif sesli arama durumunda uygulama üst kısmında çağrı çubuğu gösterilir ve kullanıcı buradan aramayı yönetebilir.

## Geliştirme ve Özelleştirme

- `lib/src/core/api_client.dart` içindeki `CoreChatApi.baseUri` alanı, API sunucusunu kolayca değiştirmek için kullanılabilir.
- Tema ve renkler `lib/main.dart` içinde tanımlanmıştır.
- Yeni yetenekler eklerken `AppScope` ve `CoreChatController` üzerinden ortak uygulama durumuna erişim sağlanır.

## Proje Yapısı

- `lib/main.dart` - UI ve uygulama akışı
- `lib/src/core/` - servisler, model ve API istemcisi
- `android/` - Android platform entegrasyonu ve manifest ayarları
- `assets/` - uygulama ikonu ve statik kaynaklar
