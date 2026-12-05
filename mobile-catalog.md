# Kế hoạch viết lại mobile catalog

Tài liệu lập kế hoạch, không phải trang catalog. Các trang catalog thật vẫn viết bằng tiếng Anh, theo quy định trong `AGENTS.md`.

## 1. Hiện trạng

`mobile/catalog/` hiện có 8 trang, tổng cộng khoảng 1.860 dòng:

| Trang | Dòng | Nội dung |
| --- | --- | --- |
| `ui/` | 722 | Android: shell, navigation, theme, update notice, quyền Local Network, các nhóm màn hình, shared composables, fullscreen player (artwork background, adaptive layout), test |
| `player/` | 194 | Android: kiến trúc playback, contract `PlaybackQueue` dùng chung, FFmpeg/AAudio, lifecycle, khôi phục session |
| `ios-player/` | 374 | iOS: engine, contract, Mood Radio, tích hợp hệ thống, UI player, lyrics |
| `ios-library/` | 310 | iOS: Recently Added, Home, Search, các trang entity, Tracks, Albums, menu, Playlists |
| `ios-lyrics-plugins/` | 79 | iOS: lyrics plugin |
| `ios-lastfm/` | 69 | iOS: Last.fm |
| `ios-update/` | 58 | iOS: update notice |
| `ios-insight/` | 54 | iOS: Insight |

Ngoài catalog, `mobile/README.md` (495 dòng) đang chứa khá nhiều contract tính năng: kết nối và reconnect của pairing, Local Network, layout fullscreen player, lyrics, lyrics plugin, Last.fm, listening tracking, playlist reconciliation, update notice, build và versioning.

### Vấn đề

1. **Đặt tên không thống nhất.** Trang Android không có prefix (`player`, `ui`), còn trang iOS có prefix `ios-*`. Ai mới vào sẽ không biết `player/` là của Android. Catalog cũng chưa có `README.md` làm mục lục.
2. **Chia theo platform nên logic dùng chung bị lệch.** Contract của `PlaybackQueue` (sharedLogic) nằm trong trang *Android* player, còn iOS ghi "see the Android catalog". `ListeningTracker`, normalization, Mood Radio, lyrics parser, sync protocol và `CheckForAppUpdate` đều là logic chung, nhưng đang nằm rải rác hoặc bị lặp lại trong từng trang platform.
3. **Thiếu nhiều tính năng.**
   - Android chưa có trang nào cho library browse, pairing, library sync, playlist reconciliation, lyrics, lyrics plugin, Last.fm, Insight, listening, update và settings. Phần lớn nội dung này đang nằm trong `README.md` hoặc lẫn trong `ui/`.
   - iOS chưa có trang cho pairing/sync/session (`Sync/*`, `SyncModel`), shell/navigation/theme (`App/`, `Navigation/`, `Theme/`) và Settings.
4. **`ui/README.md` quá lớn** (722 dòng). Trang này gộp shell, design system, màn hình library và fullscreen player. Riêng phần adaptive layout của fullscreen player còn bị lặp lại trong `README.md`.
5. **Có nội dung đã cũ, mâu thuẫn với code:**
   - `AGENTS.md`, `README.md` và `ui/README.md` vẫn ghi "iOS frozen", trong khi iOS đang được phát triển tích cực (có CI, release, catalog riêng).
   - Vẫn còn nhắc đến "desktop Wails app", "Remote/WebSocket", "Go/Vue". Desktop hiện là Swift/SwiftUI.
   - Phần "Mobile UI catalog maintenance" chỉ nhắc đến `catalog/ui`.
6. **Ranh giới với root catalog chưa rõ.** `catalog/mobile-sync/README.md` (phía macOS) có section "From Sync to an active Android library". Hiện không có quy tắc nào nói phía nào sở hữu wire protocol và phía nào sở hữu hành vi client.

## 2. Nguyên tắc tổ chức mới

- **Chia theo feature, không chia theo platform.** Mỗi feature có một trang. Trong trang có ba lớp: *Shared contract* (sharedLogic), *Android*, *iOS*. Cách này giống root catalog, tránh lặp lại và làm lộ ra ngay chỗ hai platform khác nhau.
- **Tách trang khi một trang vượt khoảng 400 dòng** hoặc khi có hai owner độc lập (ví dụ engine playback và UI player).
- **Một sự thật chỉ nằm ở một chỗ.** Wire protocol và hành vi của desktop do root `catalog/mobile-sync` sở hữu. Mobile catalog chỉ mô tả hành vi client, rồi link sang root catalog.
- **`README.md` và `AGENTS.md` của mobile chỉ giữ setup, lệnh build, quy tắc kiến trúc và link vào catalog.** Mọi contract tính năng chuyển hết vào catalog.
- Tên thư mục dùng kebab-case, không có prefix platform.

## 3. Cấu trúc đề xuất

```text
mobile/catalog/
├── README.md                 # mục lục, bảng parity, template, quy tắc bảo trì
├── architecture/             # module, layer, composition root, interop KMP ↔ Swift
├── build-and-release/        # variant/identity, native deps, versioning, CI, phân phối
├── app-shell/                # tab, stack navigation, header/chrome, theme, design system
├── settings/                 # cây Settings, Appearance, About, preference storage
├── pairing/                  # QR/link, identity, MQTT session, discovery, reconnect, Local Network
├── library-sync/             # plan → pull asset → mirror → kích hoạt snapshot, foreground service
├── playlists/                # playlist reconciliation, local projection, Favorites, artwork, editor
├── library/                  # Home, danh sách Library, chi tiết, Search, sort, Track Info, menu
├── playback/                 # queue (shared), engine, gapless/crossfade, EQ, normalization, restore, hệ thống
├── player-ui/                # mini player, fullscreen layout, living artwork, gesture, panel queue
├── mood-radio/
├── listening/                # tracker, lưu trữ, retention, đồng bộ hai chiều
├── insight/
├── lyrics/                   # nguồn, chọn nguồn, parser, timeline, render
├── lyrics-plugins/
├── lastfm/
└── app-update/
```

Tổng cộng 18 trang, kể cả `README.md`. Nếu muốn ít trang hơn, có thể:
- gộp `mood-radio` vào `playback`;
- gộp `settings` vào `app-shell`;
- gộp `build-and-release` vào `architecture`.

Không nên gộp `player-ui` với `playback` hay `library-sync` với `playlists`, vì mỗi cặp này có owner và vòng đời khác nhau.

## 4. Template chung cho mỗi trang

```markdown
# <Feature>

<1–3 câu: feature làm gì, ai sở hữu, phạm vi. Link file chính.>

## Platform status
| | Shared | Android | iOS |   ← có / một phần / không có, kèm ghi chú khác biệt

## Ownership and data flow
<Sơ đồ ASCII: UI → model/ViewModel → service → port → adapter>
<Bảng component → trách nhiệm, chia theo Shared / Android / iOS, link file>

## Shared contract            ← các rule trong sharedLogic, kèm ví dụ cụ thể
## Behavior                   ← hành vi người dùng thấy (giống nhau giữa hai platform)
## Android                    ← chỉ phần khác hoặc phần riêng của platform
## iOS
## Persistence and lifecycle  ← Room/SQLite/DataStore/UserDefaults/Keychain, migration, cleanup
## Desktop interop            ← link vào root catalog, không chép lại wire format
## Invariants                 ← danh sách ngắn những điều không được phá
## Verification               ← lệnh Gradle/xcodebuild, suite test, check thủ công/thiết bị
```

Quy ước:
- Mỗi rule nên có một ví dụ cụ thể.
- Link file đặt ngay sau đoạn văn liên quan.
- Không mô tả lại code, chỉ ghi contract và lý do.

## 5. Nội dung từng trang

### `README.md` (mục lục)
- Mục đích của catalog và khi nào phải cập nhật. Chuyển phần "Mobile UI catalog maintenance" của AGENTS.md vào đây và mở rộng cho mọi trang.
- Bảng mục lục: trang → mô tả một dòng → file chính của Shared, Android và iOS.
- **Bảng parity giữa các platform:** tính năng nào có trên Android hoặc iOS, và khác nhau ở đâu. Ví dụ: Square/Wide layout chỉ có trên Android; iOS không có output switcher; Android dùng FFmpeg, iOS dùng SFBAudioEngine.
- Ranh giới với root catalog (`catalog/mobile-sync`, `catalog/lyrics-plugins`, `catalog/metadata`, `catalog/player`).
- Template ở mục 4.

### `architecture/`
- Đồ thị module: `androidApp` / `iosApp` → `sharedLogic` (commonMain, androidMain, iosMain). Quy tắc phụ thuộc hướng vào trong; không chia sẻ UI.
- Package của sharedLogic: `player`, `sync`, `pairing`, `lyrics`, `mood`, `lastfm`, `update`. Ghi rõ package nào là port, package nào là use case.
- Composition root:
  - Android: `AirmedyApplication`, `MainActivity`, `MainViewModel`.
  - iOS: `iOSApp.swift`, `AppShellView`.
- Interop KMP ↔ Swift: `IosInterop.kt`, `IosLyricsPlugins.kt`, `KotlinInterop.swift`. Gồm quy tắc map kiểu và cách gọi suspend/Flow từ Swift.
- Tài nguyên dùng chung với repo: chỉ có `plugins/`, `scripts/` ở root và `mobile/NativeLua`. Không tham chiếu package hay resource của macOS (theo memory "mobile separate from macOS").
- Concurrency: structured concurrency, không dùng `Dispatchers.Main` trong common, actor/@MainActor ở iOS.
- Test theo layer: commonTest, androidHostTest, Android unit/UI test, iosAppTests.
- **Nguồn:** phần "Architecture" của AGENTS.md và "Module boundaries" của README.

### `build-and-release/`
- Variant và identity:
  - Android: `dev`/`prod` và application ID tương ứng, app legacy, không migrate pairing.
  - iOS: Debug `…Airmedy.dev` / Release, scheme `airmedy://` bị trùng khi cài cả hai.
- Native deps: FFmpeg 9.0.2 (`build-ffmpeg-android.sh`, chỉ LGPL, nghĩa vụ attribution), Lua 5.4.7 (`fetch-lua.sh mobile`), SFBAudioEngine 0.14.0, NDK/CMake/SDK.
- Secrets local: Last.fm trong `local.properties` hoặc biến môi trường; `LastFmSecrets.plist`.
- Versioning: `task bump-mobile-version`, `bump-ios-version.sh`, tag `android-v` / `ios-v` / `mobile-v` (1.x).
- Workflow: `android-{ci,build,tag,release}.yml`, `ios-{ci,build,tag,release}.yml`, IPA chưa ký, `SHA256SUMS`, Bump Landing Download Version.
- Liên quan: `releases/README.md`, `app-update/`.
- **Nguồn:** README "Prerequisites", "Commands", "Android/iOS versioning", "FFmpeg player build".

### `app-shell/`
- Root destinations: Home, Insight, Library, Settings. Mỗi tab có stack độc lập và giữ nguyên trang khi chuyển tab.
- Android:
  - `App.kt`, `AppUiState`, `AppDestinationModels`, `AppIntent`, `AppDestinationContent`, `AppNavigationMetadata`.
  - `StackPageLayout` và contract về inset.
  - `NavigationChrome` và scroll accumulator.
  - Floating glass nav: các thông số capsule 72dp/36dp, Haze blur, pill có thể kéo.
- iOS: `AppRouter`, `AppTab`, `RootTabHeader` (large title được ghim, blur), Library dùng system nav bar.
- Theme: System, Light, Dark, OLED; primary `#E11D48`; token (`AirmedyColors` trên cả hai platform); glass.
- Design system:
  - Danh mục shared composables trên Android (`ui/components`) và component trên iOS (`Components/`), kèm quy tắc "dùng lại trước khi tạo mới".
  - Material Symbols.
  - Context menu và haptic.
  - Quy tắc dùng `Menu` thay `popover` trên iOS 26.
- Accessibility: touch target 48dp, semantics, chuyển động 200–300ms.
- Xoay màn hình: portrait khi smallest width dưới 600dp, theo auto-rotate từ 600dp trở lên.
- **Nguồn:** `ui/README.md` (Ownership, Navigation and shell, Theme tokens, Shared composables), phần "Mobile UI philosophy" của AGENTS.md, README "Navigation"/"Appearance".

### `settings/`
- Cây Settings trên cả hai platform: Appearance, Playback, Lyrics, Sync, Integrations, About. Mỗi mục link sang trang feature sở hữu nó.
- Nơi lưu preference:
  - Android: DataStore (`ThemePreferences`, `PlaybackPreferences`, …).
  - iOS: `UserDefaults`.
- Quy tắc: sửa setting không được khởi động foreground service.
- About: phiên bản, GitHub, Sponsor, License, NOTICES.

### `pairing/`
- Shared: `PairingProtocol` (parse QR, topic MQTT, request/response có chữ ký) và `MobilePairingUseCase`.
- Luồng pair:
  - Từ QR hoặc từ link `airmedy://pair/v2?...`. Link mở Sync Settings, có thể dán từ clipboard; QR và link dùng cùng một parser.
  - Phải chờ có quyền Local Network trước khi pair.
- Lưu identity: Android Keystore/encrypted, iOS Keychain (`PairingIdentityStore`).
- Session MQTT:
  - Keep-alive 15 giây.
  - Chỉ reconnect khi app đang hiển thị.
  - Thử route đã xác thực trước, sau đó route trong QR.
  - Browse `_airmedy-pair._tcp` tối đa 15 giây.
  - Đóng session khi mất hoặc đổi mạng.
  - Giữ session 5 phút ở background, trừ khi đang có hold (sync hoặc reconciliation).
- Android 17 trở lên: quyền `ACCESS_LOCAL_NETWORK`. Nếu bị từ chối, vẫn giữ pairing và phát offline.
- Unpair và revoke: xoá route đã xác thực, xoá mirror trên iOS.
- Android: `HiveMqSyncSession`, `TrustedDesktopDiscovery`, `AndroidNetworkChanges`. iOS: `MQTTClient`, `SyncSession`, `TrustedDesktopDiscovery`.
- Desktop interop: link `catalog/mobile-sync#pairing`.
- **Nguồn:** phần sync connection trong README, "Local network permission" trong `ui/README.md`.

### `library-sync/`
- Shared: `LibrarySync`, `SyncCompatibility` (hello quảng bá các định dạng lyrics được hỗ trợ), thứ tự transfer, validate request và receipt.
- Vòng đời plan: nhận plan → kiểm tra manifest → pull asset qua HTTP có xác thực (SHA-256) → stage → kích hoạt snapshot.
- Lưu trữ mirror:
  - Android: Room (`SyncDatabase`, schema 13, migration).
  - iOS: SQLite (`LibrarySyncStore`, `user_version`, các bảng `sync_*`).
  - Asset lưu theo hash, không có phần mở rộng.
- Mapping document: date `release_date`/`original_date` (không có `year`), document lyric `{track_id, content, source, format, meta}`, cờ `library_analysis_enabled`.
- Ảnh hưởng khi kích hoạt snapshot:
  - Track đang phát không còn trong snapshot thì dừng phát và xoá queue.
  - Bật hoặc tắt Mood Radio.
  - Reload Library và Home.
- Android: foreground service `dataSync`, notification tiến độ, huỷ, wake lock khi chờ plan (tối đa 10 phút).
- Huỷ, thiếu dung lượng, retry, sync bị ngắt giữa chừng.
- **Nguồn:** README (đoạn sync và date/lyric documents), AGENTS (foreground service), root `catalog/mobile-sync` (chỉ link).

### `playlists/`
- Shared: `PlaylistSync`, các mutation (`SET_FAVORITE`, `MOVE_TRACK`, `SET_ARTWORK`, tạo, xoá, thêm, …).
- Luồng reconciliation:
  - Chạy trên stream MQTT riêng.
  - Mutation được giữ lại cho đến khi có kết quả cuối (`applied`, `duplicate`, `stale`, `rejected`, `scope-conflict`).
  - Ack sau khi đã publish kết quả có chữ ký.
- Local projection:
  - Hiển thị theo kiểu optimistic.
  - Khi xoá, projection giữ nguyên cho đến khi snapshot mới được kích hoạt.
  - Playlist chỉ có ở local bị bỏ khi gặp `scope-conflict`.
- Staging artwork: SHA-256, MIME, kích thước, đường dẫn tương đối.
- Favorites: glyph ngôi sao; không reorder được Favorites và smart playlist.
- UI: tạo playlist, editor và reorder trên Android và iOS (`LibraryPlaylistEditor`, `playlist_edits`).
- **Nguồn:** README "Playlist reconciliation", một phần `ui/README.md`, `ios-library` § Playlists.

### `library/`
- Home: Keep listening, Most played, You seem to have forgotten, Recently Added. Ẩn section rỗng.
- Danh sách Library: Search, Artists, Albums, Tracks, Genres, Composers, Playlists. Danh sách ảo hoá, alphabet index.
- **Quy tắc sort (logic chung giữa hai platform, nên viết một lần):**
  - Các tuỳ chọn sort của Tracks và Albums.
  - Thứ tự fallback của Year / Release Date / Original Date.
  - Item không có date đứng đầu khi tăng dần.
  - Sort title và tie-break.
  - Sort được lưu riêng cho từng danh sách.
- Search: loại kết quả, xếp hạng, đi tới trang chi tiết.
- Trang chi tiết: Album (thời lượng `m:ss` / `h:mm:ss`), Artist, Genre, Composer, Playlist.
- Track Info: thứ tự field, độ chính xác của date.
- Context menu: hành động, haptic, preview.
- Android: `Library*Content/ViewModel`, `LibraryDisplayPreferences`. iOS: `Features/Library/*`, `Features/Home`.
- **Nguồn:** `ios-library` (gần như toàn bộ), `ui/README.md` § Screen families.

### `playback/`
- **Shared contract (đưa lên đầu trang):** `PlaybackQueue` gồm thứ tự gốc, thứ tự đang phát, cursor, shuffle, repeat, ID duy nhất; `VolumeNormalization`; ngưỡng của `ListeningTracker` (chi tiết ở trang listening).
- Bảng lệnh: play, shuffle, next, previous (restart nếu đã quá 3 giây), seek, playNext, append, reorder, … Kèm hành vi khi hết queue mà repeat đang tắt.
- Preload, gapless, crossfade: cửa sổ fade, chỉnh queue trong lúc fade.
- Normalization: chế độ album, tự tắt khi không có dữ liệu phân tích.
- EQ 10 band.
- Engine:
  - Android: `PlaybackController` → `PlaybackService` → `AndroidPlaybackRuntime` → JNI → FFmpeg + AAudio. Không có fallback Media3.
  - iOS: `PlaybackModel` → actor `PlaybackService` → `AudioEngineGraph` / `AudioDeck` ×2 → SFBAudioEngine, fallback DSD.
- Tích hợp hệ thống:
  - Android: audio focus, MediaSession, notification, output switcher.
  - iOS: AVAudioSession, interruption, mất route, `MPRemoteCommandCenter`, Now Playing, stall monitor.
- Khôi phục session: khôi phục ở trạng thái pause; bỏ track không còn tồn tại; nhịp lưu (Android dùng DataStore, iOS dùng UserDefaults JSON).
- **Nguồn:** `player/` (Android), `ios-player` § Architecture/Contract/System integration.

### `player-ui/`
- Mini player: swipe, play/pause.
- Fullscreen player:
  - Metadata, controls, favorite.
  - Panel queue (kéo để sắp xếp).
  - Panel lyrics (chi tiết render nằm ở trang lyrics).
- Adaptive layout (Android): Square, Phone, Wide, ngưỡng dp, typography và khoảng cách trên màn hình lớn, gesture theo từng layout.
- iOS: layout của `FullScreenPlayerView`, backdrop.
- Background: Solid hoặc Living artwork (mesh, shader, dither, artwork blending), tham số living artwork, slider âm lượng hệ thống.
- Tự ẩn controls khi xem lyrics, giữ màn hình sáng.
- **Nguồn:** `ui/README.md` § Player UI contracts (khoảng 370 dòng), README "Fullscreen player layouts", `ios-player` § UI.

### `mood-radio/`
- Shared: `MoodRadio` (chọn seed, refill).
- Điều kiện:
  - `library_analysis_enabled` trong snapshot đang dùng.
  - Track có đủ energy, danceability, brightness và tempo.
- Điểm vào: Home, Library, Search, fullscreen, hàng queue.
- Kết thúc session khi snapshot thay thế bị tắt phân tích.
- **Nguồn:** `ios-player` § Mood Radio, đoạn Mood Radio trong `ui/README.md`.

### `listening/`
- Shared: `ListeningTracker` (điều kiện tính một lượt nghe, attempt completed/skipped/stopped), `ListeningSync`.
- Lưu trữ:
  - Raw session và attempt, kèm aggregate theo ngày, ghi trong cùng transaction.
  - Raw giữ 180 ngày, aggregate giữ vĩnh viễn.
  - Attempt còn mở được đóng thành `stopped` khi khởi động.
- Đồng bộ hai chiều khi Sync: chỉ upload dữ liệu của chính thiết bị, desktop trả về hợp của mọi thiết bị, idempotent.
- `sourceDeviceId` là mobile ID trong pairing.
- **Nguồn:** README "Listening tracking", `ios-player` § Contract (listening).

### `insight/`
- Phạm vi: 7 ngày, 30 ngày, toàn bộ, chọn riêng cho Library và History.
- Library: tổng số, phân loại chất lượng (hi-res, unknown), biểu đồ tăng trưởng, cách đếm playlist.
- History: filter theo thiết bị, streak, so sánh với khoảng trước, outcome, xếp hạng, thời lượng session trung bình.
- Android: `InsightViewModel`, `InsightCharts`. iOS: `Features/Insight`, `LibraryInsight`.
- **Nguồn:** `ios-insight`, cộng phần tương ứng trên Android (hiện chưa có tài liệu).

### `lyrics/`
- Nguồn và thứ tự chọn: Desktop sync (mặc định), cache của provider, tự động fetch qua plugin, Find Lyrics (bỏ ISRC khi sửa term).
- Shared parser: `PrepareLyrics`, LRC/SPL, TTML, YRC/QRC/LYL/LYS/LQE.
  - Nhận diện format khi lyrics không gắn tag.
  - Trạng thái invalid (rỗng, lớn hơn 1 MiB, TTML lỗi).
  - Phải giữ đồng bộ với `Airmedy/Infrastructure/Lyrics`.
- Timeline và auxiliary track: nhóm dòng, khoảng nghỉ từ 7 giây, duet, background vocal, translation/romanization.
- Render: follow mode (anchor 40dp, fade, spring, tiếp tục follow sau 3 giây), karaoke sweep theo format, glow, credit (chỉ link http/https).
- Cache: Room schema 13 (source, format, credit), `provider_lyrics` trên iOS.
- **Nguồn:** README "Lyrics", `ios-player` § Lyrics.

### `lyrics-plugins/`
- Shared: `LyricsPluginService`, các port `LyricsPluginStore` / `LyricsPluginSettings`.
- Cài plugin từ ZIP: luật layout (cặp file ở root được ưu tiên, nếu không thì đúng một thư mục cấp 1), validate path, kích thước, checksum.
- Plugin đi kèm (lrc.red, LRCLIB) lấy từ root `plugins/`.
- Sandbox `NativeLua`: JNI trên Android, C bridge trên iOS. `host.request` phải đồng nhất giữa OkHttp và `LyricsPluginHTTP`.
- Settings:
  - Thứ tự và trạng thái bật/tắt provider, version trong manifest.
  - Mặc định ưu tiên format: TTML, LQE, LYS, YRC, QRC, SPL, LRC, LYL, plain. Ưu tiên format đứng trước ưu tiên provider.
  - Upgrade từ toggle LRCLIB cũ.
- Bỏ kết quả có timing không khớp với format đã khai báo; lỗi của một provider không làm mất kết quả từ provider khác.
- Verify: host test Lua với dylib.
- **Nguồn:** README "Lyrics provider plugins", `ios-lyrics-plugins`.

### `lastfm/`
- Shared: `LastFmScrobbleTracker`.
- Auth qua browser, callback `airmedy://lastfm/auth`. Session lưu bằng Keystore + DataStore trên Android, Keychain trên iOS.
- Gửi Now Playing, scrobble, love/unlove trực tiếp, không phụ thuộc desktop.
- Không có secrets thì nút Connect bị tắt.
- **Nguồn:** README "Last.fm", `ios-lastfm`.

### `app-update/`
- Shared: `CheckForAppUpdate`, `ReleaseChannel` (`android-v` / `ios-v`), các port `AppReleaseSource` / `UpdateNoticeStore`.
- Quy tắc:
  - Mỗi phiên bản chỉ thông báo một lần, lưu lại trước khi hiển thị.
  - Chỉ chạy trên flavor prod / bản Release.
  - Lỗi không chặn khởi động.
- UI: dialog Markdown trên Android, sheet trên iOS.
- Liên quan: `releases/README.md`, `build-and-release/`.
- **Nguồn:** README "Android update notices", `ui/README.md` § Startup update notice, `ios-update`.

## 6. Bảng chuyển nội dung (cũ → mới)

| Nguồn cũ | Trang mới |
| --- | --- |
| `player/` | `playback/` (queue chuyển lên Shared contract) |
| `ios-player` § Architecture, Contract, System | `playback/` |
| `ios-player` § Mood Radio | `mood-radio/` |
| `ios-player` § UI | `player-ui/` |
| `ios-player` § Lyrics | `lyrics/` |
| `ui/` § Ownership, Navigation, Theme tokens, Shared composables | `app-shell/` |
| `ui/` § Startup update notice | `app-update/` |
| `ui/` § Local network permission | `pairing/` |
| `ui/` § Screen families (library, sort, Track Info) | `library/` |
| `ui/` § Screen families (playlist, favorite) | `playlists/` |
| `ui/` § Screen families (Settings, About) | `settings/` |
| `ui/` § Player UI contracts | `player-ui/` |
| `ui/` § Tests | phần Verification của từng trang |
| `ios-library` | `library/` + `playlists/` |
| `ios-insight` | `insight/` |
| `ios-lastfm` | `lastfm/` |
| `ios-lyrics-plugins` | `lyrics-plugins/` |
| `ios-update` | `app-update/` |
| README: Navigation, Appearance | `app-shell/` |
| README: đoạn pairing và sync | `pairing/`, `library-sync/` |
| README: Fullscreen player layouts | `player-ui/` |
| README: Prerequisites, Commands, versioning, FFmpeg | `build-and-release/` (README chỉ giữ lệnh nhanh) |
| README: Lyrics provider plugins, Lyrics | `lyrics-plugins/`, `lyrics/` |
| README: Last.fm, Listening, Playlist reconciliation | `lastfm/`, `listening/`, `playlists/` |
| AGENTS: Mobile UI philosophy | `app-shell/` (AGENTS chỉ giữ quy tắc ngắn và link) |

## 7. Cần sửa cùng lúc ngoài catalog

- **`mobile/AGENTS.md`:**
  - Bỏ "iOS frozen" và "Out of scope: iOS".
  - Thay Wails, WebSocket và Go/Vue bằng desktop Swift.
  - Thêm lệnh verify cho iOS (`xcodebuild test … iPhone 17`).
  - Đổi phần "Mobile UI catalog maintenance" thành quy tắc bảo trì cho toàn bộ catalog, trỏ về `catalog/README.md`.
- **`mobile/README.md`:** rút gọn còn status, module, prerequisites, lệnh nhanh và link vào catalog. Bỏ mọi contract tính năng.
- **Root `catalog/mobile-sync/README.md`:** quyết định section "From Sync to an active Android library" giữ ở đâu. Đề xuất giữ phần ack phía desktop và chuyển hành vi client sang `mobile/catalog/library-sync`, có link hai chiều.
- **Link vào catalog trong code và doc khác:** `grep -rn 'catalog/ios-\|catalog/ui\|catalog/player'` trong `mobile/`, `AGENTS.md`, `.agents/`, `catalog/`, rồi sửa đường dẫn.
- Quy tắc ở root AGENTS.md ("documentation-only changes need reference and whitespace checks"): sau khi viết xong, kiểm tra link chết.

## 8. Thứ tự thực hiện đề xuất

1. `README.md` (mục lục và template) cùng `architecture/`. Hai trang này chốt khung.
2. Các feature có logic chung nhiều: `playback/`, `listening/`, `lyrics/`, `library-sync/`, `pairing/`.
3. `playlists/`, `library/`, `player-ui/`, `app-shell/`.
4. Các trang nhỏ: `mood-radio/`, `insight/`, `lyrics-plugins/`, `lastfm/`, `app-update/`, `settings/`, `build-and-release/`.
5. Xoá trang cũ, rút gọn README/AGENTS, sửa link, chạy check link.

Mỗi trang viết dựa trên code hiện tại, không chỉ chép lại tài liệu cũ: tài liệu cũ có chỗ đã sai (như "iOS frozen"). Khi viết, đối chiếu với các test trong `commonTest`, `androidApp/src/test`, `androidTest` và `iosAppTests` để lấy ví dụ và phần Verification.
