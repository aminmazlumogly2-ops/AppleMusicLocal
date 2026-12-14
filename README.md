# Музыка — полностью локальный iOS-плеер

Автономное SwiftUI-приложение (iOS 18.0+), без собственного бэкенда и без
платных entitlements: собирается unsigned `.ipa` в GitHub Actions (macos-15)
и ставится через iloader/SideStore по бесплатной подписи Apple ID.

- Имя на экране «Домой»: **Музыка** (`CFBundleDisplayName`/`CFBundleName`).
- Иконка: `tools/gen_icon.py` — красно-розовый градиент `#FF2D55 → #FA233B → #FF375F`
  с белой двойной восьмой нотой, `AppIcon.appiconset` (light/dark/tinted).

## Что умеет

- Каталог-метаданные iTunes Search/Lookup (пакетно до 200 ID, витрины RU/US/JP/KR/TW/HK)
  + Deezer Public API; концерты — MusicBrainz (1 req/s, кэш).
- Каскадный резолвер звука: офлайн-файлы → Audius (320 кбит/с) и Jamendo →
  зеркала Invidious/Piped (редактируются в Настройках, без пересборки) →
  клиентский InnerTube (youtubei). Строгий проход ±3 c к эталону, мягкий ±15 c,
  анти-блюр/анти-мусор фильтр (`clean`, `censored`, `slowed`, `nightcore`, `cover`…)
  с выбором варианта пользователем.
- Студийный тракт AVAudioEngine: 2 плеера + TimePitch ×2 → миксер →
  10-полосный параметрический EQ («Sing» давит 250–3500 Гц, бас сохранён) →
  Delay/Reverb (пространственное звучание) → компрессор/лимитер. Sound Check
  по RMS при кэшировании файла, Crossfade 0–12 c и AutoMix с оценкой темпа.
- Тексты LRCLIB (синхронные + пословные Enhanced LRC), офлайн-перевод
  Translation, произношение (CFStringTokenizer/CFStringTransform),
  ручная правка текста, карточка-цитата через ShareLink.
- Music Haptics по живой амплитуде буфера, «Вечеринка» (NWListener HTTP-сервер,
  QR для гостей без приложения), Авторежим + Bluetooth-метаданные
  (MPNowPlayingInfoCenter/MPRemoteCommandCenter), AppIntents + `musicapp://`.
- Вся медиатека — локальный JSON в Application Support + аудио в
  `Documents/OfflineMusic`; экспорт/восстановление `.musicbackup` (ZIP).

## Сборка

Два профиля: `SingleAppID` (1 App ID, по умолчанию — надёжно под квотой
10 App ID) и `FullWithWidgets` (WidgetKit + Live Activities;
`Tools/make_full_project.py`). В workflow: выбор раннера
(`macos-15`/`macos-26`/`macos-latest`) и профиля, unsigned archive →
`Music-unsigned.ipa`.

```bash
xcodegen generate
xcodebuild clean archive -project Музыка.xcodeproj -scheme Музыка \
  -configuration Release -sdk iphoneos -archivePath build/Muzyka.xcarchive \
  CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO CODE_SIGN_ENTITLEMENTS=""
```
