# Hoshino Sideload

Công cụ sideload IPA lên iPhone qua **cáp USB Lightning** trên Windows — cùng cách hoạt động với iLoader:
đăng nhập Apple ID, ký ứng dụng bằng chứng chỉ phát triển cá nhân rồi cài thẳng lên máy, theo dõi hạn 7 ngày
và **làm mới (refresh)** ứng dụng chỉ bằng một cú bấm.

- **Giao diện:** WPF / .NET 10, tiếng Việt, 1 file `HoshinoSideload.exe` (~500 KB, cần .NET 10 Desktop Runtime), chạy nền dưới khay hệ thống.
- **Engine:** Rust (`hoshino-engine.exe`, ~13 MB, không cần cài gì thêm), giao tiếp với UI qua JSON-lines trên stdin/stdout.
- **Lõi ký & cài:** dùng crate mã nguồn mở [isideload](https://github.com/nab138/isideload) 0.6.4 (MIT) — cùng lõi mà iLoader dùng — và [idevice](https://github.com/jkcoxson/idevice) 0.1.68 (MIT) để nói chuyện với iPhone qua usbmuxd.
- **Hoshino Mobile:** app iPhone (SwiftUI, giao diện Liquid Glass) trong `mobile/` — điều khiển Hoshino Sideload trên máy tính qua Wi-Fi (HTTP bridge cổng 8765); IPA build bằng GitHub Actions (`.github/workflows/build-ios.yml`), sau đó ký & cài bằng chính app này.
- **Bản 1.1:** thêm Nguồn ứng dụng (AltStore/SideStore JSON), tự đặt pairing file (lockdown + RPPairing cho iOS 17.4+) vào SideStore / LiveContainer / StikDebug / Hoshino Mobile, chọn nhiều team, chạy nền + tự khởi động cùng Windows, HTTP bridge cho Hoshino Mobile.
- **Bản 1.2:** **Tắt / Bật lại ứng dụng kiểu SideStore** (deactivate: gỡ khỏi iPhone nhưng giữ bản sao lưu IPA trong thư viện; activate: ký lại & cài lại từ bản sao lưu), **tự làm mới chính Hoshino Mobile** (thẻ trong Cài đặt của app), giao diện Hoshino Mobile gọn theo màn hình iPhone XS 375×812, chuyển động kiểu iOS 27 (spring, matched geometry tab bar, staggered, haptics), Liquid Glass đậm hơn (sheen, glow, focus ring, progress gradient), **gửi chứng chỉ ký (.p12) cho LiveContainer** để LiveContainer ký & cài IPA ngay trên iPhone (engine + PC v1.3, Hoshino Mobile `mobile-v1.1.1`).
- **Bản 1.4:** khi gửi chứng chỉ cho LiveContainer, PC gửi kèm `hoshino-bridge.json` (địa chỉ + mã kết nối) để app tự cấu hình; sửa race hộp thoại 2FA (mã sai không còn bị mất thông báo lỗi).
- **Hoshino LC (v2):** bản **LiveContainer + SideStore** fork riêng (`nuhuh-ahh/LiveContainer`) có thêm **tab Hoshino** — bảng điều khiển Liquid Glass nối tới Hoshino Sideload trên PC qua Wi-Fi và **nhập chứng chỉ ký vào LiveContainer bằng một chạm** (PC xuất `.p12` → tab kiểm tra team → ghi thẳng vào `LCCertificateData`, không cần chọn tệp hay gõ mật khẩu). Build bằng `.github/workflows/build-hoshino-lc.yml`.

## Tải về (bản build sẵn)

- **Hoshino Mobile IPA** (unsigned, arm64, iOS 16+): [Release `mobile-v1.2.0`](https://github.com/nuhuh-ahh/hoshino-sideload/releases/download/mobile-v1.2.0/HoshinoMobile.ipa) — chuyển tab mượt hơn (giữ trang sống, trượt ngang nhẹ + crossfade, spring tới hạn), Liquid Glass đậm hơn (specular, viền kép, glow). Bản cũ: [`mobile-v1.1.1`](https://github.com/nuhuh-ahh/hoshino-sideload/releases/download/mobile-v1.1.1/HoshinoMobile.ipa), [`mobile-v1.1.0`](https://github.com/nuhuh-ahh/hoshino-sideload/releases/download/mobile-v1.1.0/HoshinoMobile.ipa), [`mobile-v1.0.0`](https://github.com/nuhuh-ahh/hoshino-sideload/releases/download/mobile-v1.0.0/HoshinoMobile.ipa) — đồng thời có sẵn ở `dist/mobile/HoshinoMobile.ipa` trong repo local.
- **Hoshino LC IPA** (unsigned, arm64 — LiveContainer + SideStore + tab Hoshino): [Release `lc-v1.0.0`](https://github.com/nuhuh-ahh/hoshino-sideload/releases/tag/lc-v1.0.0) — `LiveContainer.ipa` (LiveContainer + tab Hoshino) và `LiveContainer+SideStore.ipa` (kèm SideStore nhúng sẵn). Ký & cài bằng Hoshino Sideload với **đúng Apple ID** bạn dùng để gửi chứng chỉ.
- **Hoshino Sideload cho Windows** (v1.4): [Release `v1.4`](https://github.com/nuhuh-ahh/hoshino-sideload/releases/tag/v1.4) (bản cũ: [`v1.3`](https://github.com/nuhuh-ahh/hoshino-sideload/releases/tag/v1.3), [`v1.2`](https://github.com/nuhuh-ahh/hoshino-sideload/releases/tag/v1.2), [`v1.1`](https://github.com/nuhuh-ahh/hoshino-sideload/releases/tag/v1.1)) — tải `HoshinoSideload.exe` + `hoshino-engine.exe`, đặt cùng thư mục rồi chạy.

## Ảnh chụp

| | |
|---|---|
| ![Thiết bị](renders/01-device.png) | ![Cài đặt IPA](renders/08-install-progress.png) |
| ![Ứng dụng](renders/14-apps-two-items.png) | ![Đăng nhập](renders/04-2fa-dialog.png) |
| ![Chứng chỉ](renders/16-certs.png) | ![App ID](renders/17-appids.png) |

## Yêu cầu

- Windows 10/11 x64, đã cài **.NET 10 Desktop Runtime**.
- **Apple Mobile Device Service** (usbmuxd) đang chạy trên cổng `127.0.0.1:27015` — có sẵn khi cài **iTunes** (bản tải từ apple.com) hoặc ứng dụng **Apple Devices** (Microsoft Store). App tự kiểm tra và báo nếu thiếu.
- Apple ID cá nhân (tài khoản miễn phí cũng được — app sẽ tạo chứng chỉ phát triển và profile 7 ngày).
- Cáp USB Lightning, iPhone đã mở khoá và bấm **Tin cậy**.

## Chạy

```
dist\HoshinoSideload.exe
```

Hai file `HoshinoSideload.exe` và `hoshino-engine.exe` phải nằm cùng thư mục.

## Sử dụng nhanh

1. **Cắm iPhone** bằng cáp USB → mở khoá máy → bấm **Tin cậy**. Mục *Thiết bị* hiện tên, model, iOS, UDID, serial, pin.
2. Vào **Cài đặt**, nhập **Apple ID + mật khẩu**, chọn **máy chủ Anisette** (mặc định `ani3.stikstore.app`, có sẵn preset SideStore / StikStore / iloader / Jkcoxson / tuỳ chỉnh — bấm **Kiểm tra** để đo độ trễ) rồi bấm **Đăng nhập**.
3. Nhập **mã 2FA 6 số** (hiện trên thiết bị Apple của bạn). Sai mã sẽ được hỏi lại kèm lý do; có thể *Gửi lại mã*, *Gửi tới thiết bị* hoặc chọn số điện thoại khác để nhận SMS.
4. Vào **Cài đặt IPA**, kéo & thả file `.ipa` (hoặc bấm để chọn) → xem trước tên / bundle ID / phiên bản / dung lượng / icon → bấm **Ký & Cài lên iPhone**. Tiến trình chia 4 bước: Chuẩn bị → Ký ứng dụng → Truyền sang iPhone → Cài đặt.
5. Vào **Ứng dụng**: mỗi app hiển thị hạn còn lại (badge màu), trạng thái *Đang có trên máy / Không thấy trên máy*, hạn chính xác tới từng phút. Nút **Làm mới** ký lại và cài đè để cộng thêm 7 ngày; **Làm mới tất cả** làm lần lượt toàn bộ thư viện; bật **Tự động làm mới** để app tự refresh khi còn dưới 24 giờ (lúc app đang mở và iPhone đang cắm). Nút **Tắt** (deactivate) gỡ app khỏi iPhone nhưng giữ bản sao lưu IPA trong `%APPDATA%\HoshinoSideload\backups\` để lát nữa bấm **Bật lại** (activate) — ký lại & cài lại từ bản sao lưu, giống SideStore. App đang tắt được bỏ qua khi Làm mới tất cả / tự động làm mới và hiển thị badge *Đã tắt*.
6. **Chứng chỉ** / **App ID**: xem, thu hồi chứng chỉ, xoá App ID để giải phóng hạn mức. **Nhật ký**: log realtime của engine + UI, lọc theo mức, sao chép, mở file log.

Mẹo: mục *Cài đặt IPA* có nút tải nhanh **SideStore** hoặc **SideStore + LiveContainer** bản mới nhất từ GitHub rồi ký & cài như IPA thường.

## Tính năng

| Nhóm | Chi tiết |
|---|---|
| Thiết bị | Quét USB mỗi 2,5 giây, hiển thị tên / model (map `iPhone15,3` → iPhone 14 Pro Max…) / iOS / UDID / serial / pin (qua lockdown session) / loại kết nối; trạng thái tin cậy. |
| Apple ID | Đăng nhập GSA + SRP qua máy chủ Anisette v3 (provisioning WebSocket), 2FA thiết bị tin cậy / SMS / chọn số, **chọn team khi tài khoản có nhiều team** (ComboBox trong Cài đặt, dùng team đã chọn cho App ID / chứng chỉ / ký), đăng xuất, đặt lại trạng thái Anisette. Mật khẩu **không** được lưu. |
| Anisette | Preset: StikStore (`ani3.stikstore.app`, mặc định), SideStore (`new.ani.sidestore.io`), StikStore dự phòng (`ani.stikstore.app`), iloader (`ani.iloader.app`), Jkcoxson (`mac-ani.jkcoxson.com`), hoặc URL tuỳ chỉnh. Nút kiểm tra gọi `/v3/client_info` và báo HTTP + độ trễ. |
| Cài IPA | Kéo & thả, đọc metadata trực tiếp từ zip (không giải nén cả file), lấy icon `AppIcon*.png`, đăng ký thiết bị + App ID + App Group + profile, ký Mach-O (CMS) và cài qua AFC + installation_proxy; báo tiến trình theo % và từng bước. |
| Thư viện & làm mới | Lưu `library.json` (bundle ID gốc + bundle ID đã kèm Team ID, đường dẫn IPA, hạn, profile…). Refresh = ký lại + cài đè, cập nhật hạn mới lấy từ `ExpirationDate` của `embedded.mobileprovision`. Tự động refresh theo hạn 24h. Gỡ khỏi máy (uninstall qua installation_proxy) hoặc xoá khỏi thư viện. |
| Chứng chỉ cho LiveContainer | Xuất chứng chỉ + khoá riêng của Apple ID dạng PKCS#12 (mật khẩu mặc định = machine ID, tự copy) và ghi `hoshino-cert.p12` + `hoshino-cert-pass.txt` vào `Documents` của LiveContainer qua House Arrest — LiveContainer (chế độ JIT-less) dùng chứng chỉ này để ký & cài IPA ngay trên iPhone, không cần thêm App ID. Nút trên trang Pairing file, thẻ trong Cài đặt của Hoshino Mobile, hoặc `POST /api/send_cert_livecontainer`. |
| Tắt / Bật lại (SideStore-style) | **Tắt**: tự lưu bản sao lưu IPA vào `backups/` (nếu IPA gốc mới hơn thì làm mới bản sao lưu trước), gỡ app khỏi iPhone, đánh dấu `deactivated` — app vẫn nằm trong thư viện với badge *Đã tắt* + *Có bản sao lưu IPA*, bỏ qua khi làm mới tất cả / tự động làm mới. **Bật lại**: ký & cài lại từ bản sao lưu (hoặc IPA gốc), hạn mới 7 ngày. Xoá khỏi thư viện thì xoá luôn bản sao lưu. |
| Giới hạn tài khoản | Khi Apple báo đạt giới hạn chứng chỉ, app hiện hộp thoại cho chọn chứng chỉ cũ để thu hồi rồi tự tiếp tục cài. Lỗi hết App ID / hết hạn mức có gợi ý tiếng Việt. |
| Khác | Toast thông báo, hộp thoại xác nhận, log file `logs/app.log`, giao diện tối tự vẽ (title bar riêng), cửa sổ nhớ thiết bị đã chọn. |
| Nguồn ứng dụng | Thêm URL nguồn AltStore/SideStore (JSON, hỗ trợ cả `versions[]` lẫn định dạng cũ), tải icon, duyệt danh sách, **Tải & Cài** (tải IPA → kiểm tra → ký → cài, có tiến trình). Preset sẵn `https://apps.sidestore.io/`. |
| Pairing file | Tạo pairing file kiểu iLoader: lấy lockdown pairing record, bật Wi-Fi debugging, với **iOS 17.4+ tạo thêm RPPairing** (remote pairing, host `hoshino-xxxxxx`, cache lại) rồi gộp thành 1 plist. Tự đặt vào Documents của **SideStore** (`ALTPairingFile.mobiledevicepairing`, `PairingFile_RemoteRP.plist`, `PairingFile_Lockdown.plist`), **LiveContainer** (`SideStore/Documents/ALTPairingFile.mobiledevicepairing`), **StikDebug / StikStore / Feather / Protokolle** (`pairingFile.plist`) và **Hoshino Mobile** qua House Arrest/AFC. Có nút đặt từng app, đặt tất cả, xuất ra file, và **tự động đặt khi kết nối thiết bị / sau khi cài app**. |
| Chạy nền | Thu nhỏ xuống khay hệ thống khi đóng cửa sổ (vẫn quét thiết bị + tự động làm mới), menu khay (Mở, Làm mới tất cả, Thoát), tuỳ chọn **Tự khởi động cùng Windows** (`HKCU\...\Run` với `--minimized`). |
| HTTP bridge | Máy chủ HTTP nhỏ trong app (cổng 8765, token 8 ký tự, ưu tiên IP LAN 192.168.x.x thay vì Tailscale) cho Hoshino Mobile: `/api/state` (kèm `deactivated`, `hasBackup`), `/api/events` (long-poll: 2FA, max_certs, progress, log, `install_done` có `refresh`/`activate`), `/api/login`, `/api/2fa`, `/api/team`, `/api/install`, `/api/refresh(_all)` (refresh app đang tắt = bật lại), `/api/deactivate`, `/api/activate`, `/api/uninstall`, `/api/remove`, `/api/sources*`, `/api/settings`, `/api/check_anisette`, `/api/pairing*`, `/api/provision_mobile`, `/api/send_cert_livecontainer`, `/api/quick_install`, `/api/reset_anisette`. |
| Hoshino Mobile | `mobile/HoshinoMobile.ipa` (sau khi build bằng GitHub Actions): app SwiftUI giao diện Liquid Glass cho iPhone XS / iOS 18 — 5 tab: Ứng dụng (hạn 7 ngày, làm mới, **tắt/bật lại có bản sao lưu IPA**, gỡ), Nguồn (duyệt + cài từ nguồn), Cài IPA (SideStore, LiveContainer, cài IPA từ máy tính), Tài khoản (Apple ID, 2FA, team, Anisette, kiểm tra máy chủ), Cài đặt (**làm mới chính Hoshino Mobile**, **chứng chỉ ký cho LiveContainer**, pairing file, tự động làm mới, kết nối máy tính). Giao diện co giãn theo màn hình (không tràn ngang trên 375 pt), chuyển động spring + matched geometry + staggered + haptics kiểu iOS 27. Máy tính tự gửi pairing + `hoshino-bridge.json` vào Documents của app để app tự kết nối. |

## Hoshino Mobile (IPA Liquid Glass) — build bằng GitHub Actions

Thư mục `mobile/` là một app SwiftUI thuần (không phụ thuộc thư viện ngoài), iOS 16+ (chạy tốt trên iPhone XS, iOS 18.7.9), tên hiển thị **Hoshino Mobile**, bundle ID `com.hoshino.mobile`.

Vì máy Windows không biên dịch được Swift/iOS, IPA được build trên GitHub Actions (macOS runner có Xcode):

1. Push thư mục `HoshinoSideload/` lên GitHub (đây là root repo).
2. Vào tab **Actions** → workflow **"Build Hoshino Mobile (unsigned IPA)"** → **Run workflow** (hoặc push tag `mobile-v1.1.0` / sửa file trong `mobile/`).
3. Workflow cài XcodeGen, sinh `HoshinoMobile.xcodeproj` từ `mobile/project.yml`, chạy `xcodebuild -sdk iphoneos CODE_SIGNING_ALLOWED=NO`, đóng gói `Payload/HoshinoMobile.app` thành **`HoshinoMobile.ipa`** và upload làm artifact `HoshinoMobile-unsigned-ipa` (kèm release nếu là tag `mobile-v*`).
4. Tải IPA về (artifact trong tab Actions, hoặc file đính kèm ở release `mobile-v1.1.0`), đặt vào `dist/mobile/HoshinoMobile.ipa` (hoặc `mobile/HoshinoMobile.ipa`).
5. Trong Hoshino Sideload: **Pairing file → Cài Hoshino Mobile** → app ký IPA bằng Apple ID của bạn rồi cài qua USB (như mọi IPA khác).
6. Trên máy tính: **Pairing file → Gửi pairing + cấu hình cho Hoshino Mobile** (gửi `PairingFile.plist`, `ALTPairingFile.mobiledevicepairing` và `hoshino-bridge.json` vào Documents của app). Mở app trên iPhone → app tự đọc cấu hình và kết nối máy tính qua Wi-Fi (hoặc nhập tay `http://<IP>:8765` + mã 8 ký tự trong Cài đặt).

Workflow thứ hai **"Build Hoshino Sideload (Windows)"** build engine Rust + UI .NET 10 và upload `dist/` (dùng khi không muốn build trên máy).

### Chế độ trên iPhone — không cần máy tính, không cần LiveContainer/SideStore (v1.3, hoàn thiện ở v1.4)

Từ v1.3, Hoshino Mobile **nhúng thẳng lõi ký Rust** (chính crate `hoshino-engine` của bản Windows, biên dịch thành static lib `libhoshino_engine.a` cho `aarch64-apple-ios` ngay trong workflow iOS). Trên iPhone app tự làm mọi thứ:

- **Đăng nhập Apple ID + 2FA + Anisette**, chọn team, tạo **App ID / chứng chỉ / profile** tự động khi cài (bạn không phải quản lý App ID).
- **Ghi nhớ phiên đăng nhập (v1.4, giống SideStore)**: sau lần đăng nhập đầu, engine lưu SPD (`session.plist`) + thông tin phiên (`session.json`, kèm team đang chọn) vào `Documents/hoshino-core/storage/`. Mở lại app, `account_info` tự khôi phục phiên (`DeveloperSession::from_account` → xin lại token `xcode.auth` bằng anisette đã lưu) — không phải nhập lại mật khẩu / 2FA. Chỉ đăng nhập lại khi phiên Apple hết hạn, bấm Đăng xuất hoặc Đặt lại Anisette.
- **Cài IPA**: tab **Cài IPA** → *Chọn file .ipa & cài* (Files). App ký bằng Apple ID rồi cài thẳng lên chính iPhone. Không có khái niệm "cài không cần Apple ID" kiểu LiveContainer nữa — mọi app đều được ký bằng Apple ID của bạn.
- **Thư viện**: làm mới, làm mới tất cả, tắt/bật lại (giữ bản sao lưu IPA trong `Documents/hoshino-core/backups/`), gỡ khỏi máy, xoá khỏi thư viện, **tự động làm mới** khi app đang mở và còn dưới 24 giờ.
- **Thư viện không còn trống sau khi đăng nhập (v1.4)**: khi máy tính gửi cấu hình, `mobile_provision` gửi kèm `library.json` → `hoshino-core/pc-library.json`, `settings.json` → `hoshino-core/pc-settings.json` và **các file IPA trong `backups/` (hoặc `ipaPath`)** → `hoshino-core/imported/<bundleId>.ipa`. App gộp thư viện này vào `local-state.json` (giữ IPA để làm mới không cần máy tính), tự thêm các app đã sideload đang có trên iPhone (bundle id có hậu tố team 10 ký tự) và tự tải các nguồn chỉ có URL. Nút **Tải lại** (góc phải tab Ứng dụng) + **kéo xuống để làm mới** quét lại thiết bị/tài khoản; thẻ "Chưa thấy ứng dụng nào" có nút **Quét ứng dụng trên iPhone** (thêm mọi app đang cài vào thư viện).
- **Nguồn AltStore/SideStore**: tải JSON + tải IPA + cài ngay trên iPhone.
- **Cấu hình lưu trên máy** (`Documents/hoshino-core/local-state.json`): thư viện, nguồn, cài đặt, phiên anisette/chứng chỉ/phiên Apple (`hoshino-core/storage`).
- **Animation (v1.4)**: spring mượt hơn (không wobble), chuyển tab có chiều sâu (trượt ngang + scale nhẹ), danh sách ứng dụng có hiệu ứng xuất hiện theo nhịp + transition khi thêm/xoá, thanh tiến trình bám sát tiến độ, nút làm mới xoay khi tải.

**Lần đầu vẫn cần máy tính một lần** (để lấy pairing file — iOS không cho app tự tạo):

1. Trên máy tính: cài Hoshino Mobile bằng Hoshino Sideload (như trước), mở app trên iPhone một lần.
2. Trên máy tính: **Pairing file → Gửi pairing + cấu hình cho Hoshino Mobile**. Engine gửi `PairingFile.plist`, `ALTPairingFile.mobiledevicepairing`, `hoshino-bridge.json`, **toàn bộ thư mục `engine/storage`** (anisette + chứng chỉ/khoá riêng + phiên Apple đã lưu), **`library.json` + `settings.json` + các IPA trong thư viện** vào `Documents/hoshino-core/` của app.
3. Trên iPhone: **Cài đặt → Chế độ trên iPhone → nhập cấu hình VPN loopback** (nút *Sao chép cấu hình* / *Lưu / mở bằng app VPN*): cài một app WireGuard (WireGuard, LocalDevVPN…) rồi dán/tạo tunnel từ `hoshino-vpn.conf` (`Address 10.7.0.10/24`, `AllowedIPs 10.7.0.1/32`, `Endpoint 127.0.0.1:51820`) và bật tunnel. Hoshino Mobile đã mở sẵn bộ nhận WireGuard loopback (boringtun) tại `127.0.0.1:51820` — tunnel này chỉ đi trong máy, không ra mạng ngoài.
4. Bấm **Kiểm tra lại kết nối** — khi dòng "Tunnel tới thiết bị hoạt động" chuyển xanh, app đã sẵn sàng. Từ đây có thể tắt máy tính; các lần sau mở app là chạy, phiên Apple tự khôi phục. Nếu trước đó đã đăng nhập trên máy tính và bấm *Gửi pairing + cấu hình* sau khi đăng nhập, app cũng nhận luôn phiên đó; nếu chưa có, chỉ cần đăng nhập một lần trên iPhone.

Cách hoạt động: `engine/src/ondevice.rs` thay usbmuxd bằng `idevice::provider::TcpProvider` trỏ tới `10.7.0.1` (chính iPhone qua tunnel), `engine/src/ffi.rs` mở C ABI `hoshino_core_init` / `hoshino_core_call` (cùng giao thức JSON-lines), `LocalCore.swift` + `LocalEngine.swift` trong app gọi vào đó. Trong app không còn thẻ LiveContainer/SideStore (phần Hoshino LC bên dưới vẫn giữ cho ai muốn dùng bản fork riêng).

> Lưu ý trung thực: phần tunnel loopback + ký/cài on-device được kiểm thử ở mức engine (mock/FFI, 14 check) và build/link thành công trên CI; chưa thể chạy thử trên iPhone thật trong môi trường này. App iOS không tự cài được VPN profile nên bước nhập cấu hình VPN một lần là bắt buộc; nếu app VPN bạn dùng không nhận `Endpoint 127.0.0.1:51820`, hãy dùng WireGuard chính thức (tạo tunnel từ file `hoshino-vpn.conf`).

**v1.4.1 — cài IPA ổn định qua tunnel:** lỗi `IdeviceError(Socket(UnexpectedEof …))` khi cài là do kết nối AFC qua tunnel bị đứt giữa lúc truyền (bộ đệm UDP mặc định của iOS chỉ vài KB nên mất gói khi VPN bơm burst lớn, hoặc VPN extension bị iOS tạm dừng). Bản này:
- `engine/src/localinstall.rs` (mới): tự truyền IPA qua AFC theo từng gói **256 KB**, mỗi thao tác có timeout, **tự kết nối lại và truyền tiếp từng tệp** khi đứt (tối đa 6 lần), thư mục staging riêng cho mỗi lần (`PublicStaging/hoshino-<ts>`) để không đụng lần cài lỗi trước, rồi thử lại `installation_proxy` tối đa 3 lần. Bước lấy thông tin thiết bị cũng thử lại 3 lần.
- `engine/src/ondevice.rs`: bộ nhận WireGuard loopback nâng bộ đệm UDP lên 4 MB, bộ đệm gói 70 KB, **gọi `update_timers`** (keepalive/rekey), chia nhỏ gói lớn (TSO) thành IPv4 fragment, tự khởi động lại nếu luồng chết, ghi log thống kê tốc độ tunnel mỗi 30 giây (hiện ở dòng log dưới đáy app).
- App: thẻ lỗi ở tab **Cài IPA** có nút **Thử lại** (cài lại đúng file .ipa vừa chọn, không phải chọn lại) và **Chọn file khác**; thông báo lỗi được diễn giải dễ hiểu. Nếu tunnel chết vì VPN loopback bị tắt, bật lại VPN rồi bấm **Thử lại**.

**v1.4.2 — truyền IPA không mất tiến độ:** v1.4.1 chỉ truyền tiếp theo *từng tệp*, nên nếu kết nối đứt giữa một tệp lớn (binary chính của app có thể vài chục MB) thì lần sau tệp đó phải truyền lại từ đầu — đứt hoài thì không bao giờ xong. Bản này:
- **Truyền tiếp theo từng byte:** sau mỗi lần đứt, app hỏi thẳng iPhone (`stFileInfo`) xem tệp đang dở đã có bao nhiêu byte, mở lại tệp ở chế độ đọc-ghi (`AfcFopenMode::Rw`), tua tới đúng vị trí đó rồi ghi tiếp. Gói AFC nhỏ lại còn **128 KB**, mỗi thao tác có timeout riêng.
- **Thử lại bền bỉ:** tối đa 40 lần kết nối lại, chờ tăng dần 0,3 → 2,5 giây; chỉ dừng khi 6 lần liên tiếp không thêm được byte nào (VPN thực sự tắt), nên kể cả tunnel đứt liên tục mỗi 1–2 MB thì tệp lớn vẫn về đích.
- **Kiểm tra trước khi cài:** sau khi truyền, so kích thước từng tệp trên iPhone với bản gốc — tệp nào thiếu thì truyền bù đúng phần thiếu; kiểm tra dung lượng trống trước khi bắt đầu (báo rõ nếu không đủ chỗ), dọn thư mục staging cũ (`PublicStaging/hoshino-*`) còn sót lại; lỗi hết dung lượng / bị từ chối quyền ghi được báo ngay thay vì thử lại vô ích.
- **Nhìn thấy tiến độ thật:** dòng log dưới thanh tiến trình hiện `Đang truyền IPA: 12,3/98,4 MB (12%) · 1,8 MB/s`, mỗi lần đứt ghi rõ đang ở MB nào, lúc cài ghi % của `installation_proxy`, và tổng kết tốc độ sau khi truyền xong.
- App xin iOS thêm thời gian chạy nền trong lúc cài (`beginBackgroundTask`), nên lỡ tay chuyển sang app khác một chút cũng không làm đứt tunnel.

### Chứng chỉ cho LiveContainer (cài IPA ngay trên iPhone)

LiveContainer ở chế độ JIT-less (mặc định trên iOS 18) ký các app cài bên trong bằng chính chứng chỉ đã ký LiveContainer — cùng team với Apple ID dùng để ký Hoshino Mobile / LiveContainer.

1. Trên máy tính: **Pairing file → Gửi chứng chỉ ký cho LiveContainer** (hoặc trong Hoshino Mobile: **Cài đặt → Chứng chỉ ký cho LiveContainer → Gửi chứng chỉ sang LiveContainer**).
2. Engine dùng lại chứng chỉ + khoá riêng trong `%APPDATA%\HoshinoSideload\engine\storage` (tạo mới nếu chưa có), xuất `.p12` (mật khẩu mặc định = machine ID của chứng chỉ, tự copy vào clipboard) rồi ghi `hoshino-cert.p12` + `hoshino-cert-pass.txt` vào `Documents` của LiveContainer qua House Arrest.
3. Trên iPhone: mở LiveContainer → **Settings → Import Certificate** → chọn `hoshino-cert.p12` → nhập mật khẩu → LiveContainer ký & cài IPA ngay trên máy (không cần Apple ID trong LiveContainer, không thêm App ID).
4. Lưu ý: LiveContainer kiểm tra team của chứng chỉ phải trùng team đã ký chính nó (ký LiveContainer bằng cùng Apple ID trong Hoshino Sideload là khớp). App cài trong LiveContainer vẫn hết hạn theo profile 7 ngày của tài khoản miễn phí và cần LiveContainer còn hạn.

### Refresh / đăng nhập ngay trên iPhone (không cần máy tính)?

Từ **v1.3** đã có sẵn **Chế độ trên iPhone** (xem mục phía trên): lõi Rust nhúng trong app tự ký/cài/làm mới/đăng nhập ngay trên iPhone khi có pairing file + VPN loopback, không cần LiveContainer, SideStore hay máy tính. Phần dưới đây là ghi chú thiết kế cũ (cách SideStore làm) để tham khảo.

Hoshino Mobile hiện là companion: ký, cài, làm mới đều do engine trên PC thực hiện qua cáp USB. Muốn làm mới & đăng nhập Apple ID ngay trên iPhone cần một bộ "SideStore-on-device":

1. **Tunnel cục bộ** — hồ sơ VPN WireGuard / StosVPN (hoặc StikDebug) để app nói chuyện với dịch vụ lockdown / installation_proxy của chính máy qua loopback; iOS 17.4+ bắt buộc dùng kèm RPPairing.
2. **Pairing file** — Hoshino Sideload đã tạo và đặt sẵn (lockdown + RPPairing).
3. **minimuxer (AGPL-3.0) + idevice/libimobiledevice** — AFC, installation_proxy, mount Developer Disk Image.
4. **Đăng nhập Apple ID + anisette v3 + ký app ngay trên máy** — SRP/2FA, tạo chứng chỉ & profile, ký app (tương đương lõi SideStore).
5. **Cài đè app đang chạy** qua installation_proxy cục bộ.

Đây đúng là kiến trúc của **SideStore** (AGPL-3.0) và bản **LiveContainer + SideStore** (LiveContainer nhúng SideStore dưới dạng framework `SideStoreApp.framework`, dùng chung 1 App ID). Hoshino Sideload đã có sẵn các mảnh phía PC: tạo/đặt pairing file + RPPairing, xuất chứng chỉ `.p12`, bridge điều khiển. Hướng phát triển tiếp (v2): fork **LiveContainer + SideStore**, thay lớp UI bằng Hoshino Mobile và nối vào bridge này — một IPA duy nhất vừa chứa LiveContainer (cài IPA không cần Apple ID, nhiều container) vừa chứa SideStore (làm mới / đăng nhập ngay trên máy khi có VPN profile + pairing file), không tốn thêm App ID. Lưu ý giấy phép: LiveContainer, SideStore và minimuxer đều là **AGPL-3.0** nên bản tích hợp phải công khai mã nguồn theo AGPL-3.0.

> Hoshino Mobile là **companion** điều khiển Hoshino Sideload trên máy tính (ký, cài, làm mới đều do engine trên PC thực hiện qua cáp USB — giống cách iLoader/AltServer hoạt động). Nó không tự ký IPA trên máy.
>
> **Tự làm mới chính nó:** khi Hoshino Mobile được cài từ Hoshino Sideload, app nằm trong thư viện trên máy tính với bundle ID `com.hoshino.mobile.<TEAM>`. Mở Cài đặt trong app → thẻ **"Làm mới chính Hoshino Mobile"** → bấm *Làm mới Hoshino Mobile*: máy tính ký lại IPA rồi cài đè qua cáp USB (iOS sẽ đóng app trong lúc cài, mở lại bình thường, hạn +7 ngày). Bật *Tự động làm mới* trên máy tính thì app cũng được gia hạn tự động khi còn dưới 24 giờ. iPhone không tự ký lại app đã cài nếu không có máy tính (iOS không cho app tự ghi đè chữ ký của chính nó).
>
> **Tắt / Bật lại:** trong tab Ứng dụng, nút **Tắt** (hoặc menu ⋯ → *Tắt (giữ bản sao lưu)*) gỡ app khỏi iPhone nhưng máy tính giữ bản sao lưu IPA trong `backups/`; app chuyển sang trạng thái *Đã tắt* và hiện nút **Bật lại** — bấm là ký & cài lại từ bản sao lưu (giống SideStore). Xoá khỏi thư viện sẽ xoá luôn bản sao lưu.
>
> Phần "cài IPA không cần Apple ID + nhiều phiên bản" dùng **LiveContainer** (app cài kèm, có nút cài/mở trong tab Cài IPA) — LiveContainer tự cài IPA trong app, nhân bản (clone) nhiều phiên bản và có cài đặt riêng; việc viết lại toàn bộ LiveContainer từ đầu là không khả thi trên môi trường này nên app tích hợp sẵn LiveContainer thay vì làm lại.

### Hoshino LC — LiveContainer + SideStore + tab Hoshino (v2)

`mobile/lc-overlay/` là phần bổ sung cho fork **`nuhuh-ahh/LiveContainer`** (nhánh `main`, đồng bộ từ upstream LiveContainer/LiveContainer 3.8.0):

- `Hoshino/HoshiTheme.swift`, `HoshiModels.swift`, `HoshiBridge.swift` — dùng lại đúng bộ giao diện Liquid Glass + motion + `BridgeClient` của Hoshino Mobile (đổi tên hàm ngày/tháng để không đụng code LiveContainer).
- `Hoshino/HoshiRootView.swift` — **tab Hoshino** (tab thứ 5 trong LiveContainer): đầu trang + trạng thái kết nối, thẻ kết nối (địa chỉ + mã, tự đọc `Documents/hoshino-bridge.json` do PC gửi), thẻ **Chứng chỉ ký LiveContainer**, thẻ thiết bị / Apple ID / *Làm mới tất cả*, danh sách ứng dụng trong thư viện PC (làm mới / bật lại app đang tắt), thanh tiến trình cài và toast.
- `patch_lctab.py` — thêm `case hoshino` vào `LCTabIdentifier` và tab `HoshiRootView()` vào `LCTabView` (chạy lại nhiều lần không đổi gì).

Cách dùng:

1. Trên PC: cài **Hoshino LC** (IPA ở release `lc-v1.0.0`) bằng Hoshino Sideload — dùng đúng Apple ID sẽ dùng cho chứng chỉ. Mở app một lần.
2. Trên PC: **Pairing file → Gửi chứng chỉ ký cho LiveContainer** (hoặc trong Hoshino Mobile / tab Hoshino của Hoshino LC bấm *Nhận chứng chỉ từ PC*). PC ghi `hoshino-cert.p12`, `hoshino-cert-pass.txt` và `hoshino-bridge.json` vào `Documents` của LiveContainer.
3. Trên iPhone: mở Hoshino LC → tab **Hoshino** → app tự đọc cấu hình và kết nối máy tính → bấm **Nhận chứng chỉ từ PC**: tab đọc `hoshino-cert.p12`, kiểm tra team trùng team đã ký LiveContainer (`LCUtils.getCertTeamId` ↔ `LCSharedUtils.teamIdentifier()`), rồi ghi `LCCertificateData` / `LCCertificatePassword` / `LCCertificateUpdateDate` đúng như *Settings → Import Certificate* của LiveContainer. Sau đó cài IPA trong tab **Apps** của LiveContainer là ký được ngay (không cần chọn tệp, không gõ mật khẩu).
4. Trong tab Hoshino cũng xem được thiết bị, Apple ID, làm mới tất cả hoặc từng app trong thư viện PC.

> Bản `LiveContainer+SideStore.ipa` nhúng sẵn SideStore (nightly) — dùng cho hướng on-device refresh/đăng nhập khi có VPN profile + pairing file (Hoshino Sideload đã đặt sẵn pairing file cho LiveContainer). Bản tích hợp này là **AGPL-3.0** theo giấy phép của LiveContainer/SideStore.

### GitHub Actions — các file

- `.github/workflows/build-ios.yml` — build IPA không ký (macos-15, XcodeGen, xcodebuild, zip, artifact + release).
- `.github/workflows/build-windows.yml` — build engine + UI Windows (windows-latest, Rust + .NET 10, artifact + release).
- `.github/workflows/build-hoshino-lc.yml` — build **Hoshino LC** (macos-26 vì LiveContainer cần SDK iOS 26): checkout fork LiveContainer, copy overlay vào `LiveContainerSwiftUI/Hoshino/`, chạy `patch_lctab.py`, `xcodebuild archive`, đóng gói `LiveContainer.ipa` + `LiveContainer+SideStore.ipa`, artifact `HoshinoLC-unsigned-ipa` + release khi push tag `lc-v*`.

## Giới hạn của Apple ID miễn phí (Apple quy định, không phải của app)

- Ứng dụng hết hạn sau **7 ngày** → cần làm mới (refresh) trước khi hết hạn.
- Tối đa **3 ứng dụng** sideload cùng lúc.
- Tối đa **10 App ID** mỗi 7 ngày, **3 chứng chỉ** phát triển.
- Không hỗ trợ Apple ID bật **Security Key** 2FA.
- App đã cài sẽ có bundle ID dạng `com.goc.<TEAMID>` (Apple yêu cầu thêm Team ID khi ký bằng tài khoản miễn phí) — đây là lý do mục Ứng dụng hiển thị bundle ID có hậu tố team.

## Kiến trúc

```
┌──────────────────────────── HoshinoSideload.exe (WPF .NET 10) ────────────────────────────┐
│ MainWindow.xaml(.cs)  — 7 trang, overlay 2FA / thu hồi chứng chỉ / xác nhận, toast         │
│ Selftest.cs           — --selftest: kịch bản kiểm thử UI + chụp PNG từng màn hình          │
└───────────────▲──────────────────────────────────────────────────────────┬────────────────┘
                │ stdin: {"id":1,"method":"login","params":{...}}          │ stdout: response / event
                │                                                        ▼
┌──────────────────────────── hoshino-engine.exe (Rust, tokio) ─────────────────────────────┐
│ main.rs     đọc JSON-lines, spawn task theo từng request, --mock cho bộ test UI            │
│ handlers.rs login / 2FA / devices / inspect_ipa / install_ipa / installed apps / certs…     │
│ ipa.rs      đọc Info.plist + icon từ zip                                                    │
│ logging.rs  tracing → event "log" cho UI                                                    │
│ isideload 0.6.4  (GSA SRP, anisette v3, developer API, ký apple-codesign-quick, install)   │
│ idevice 0.1.68   (usbmuxd TCP 27015 → lockdown → installation_proxy / AFC)                 │
└─────────────────────────────────────────────────────────────────────────────────────────────┘
```

Sự kiện engine gửi lên UI: `ready`, `log`, `progress` (op/phase/value), `two_factor` (kèm danh sách số điện thoại, `lastError`), `max_certs`.
UI trả lời bằng `two_factor_response` / `max_certs_response` (có hàng đợi một-shot, đăng ký kênh **trước** khi phát sự kiện để không mất phản hồi nhanh).

## Cấu trúc thư mục

```
HoshinoSideload/
├─ dist/                     HoshinoSideload.exe + hoshino-engine.exe (+ mobile/HoshinoMobile.ipa nếu đã build)
├─ engine/                   Rust crate (main, handlers, pairing, mock, ipa, logging, proto, state)
├─ ui/                       WPF .NET 10 (MainWindow.xaml/.cs, Features.cs, MobileBridge.cs,
│                            Selftest.cs, SelftestFeatures.cs, Core/, Themes/)
├─ mobile/                   App iPhone SwiftUI Liquid Glass (project.yml, HoshinoMobile/Sources,
│                            Resources/Info.plist, Assets.xcassets, tools/make_icon.py, README.md)
│  └─ lc-overlay/            Overlay cho fork LiveContainer: Hoshino/*.swift (tab Hoshino) + patch_lctab.py
├─ tests/                    engine_protocol_test.py (mock + real), pairing_probe.py, login_probe.py
├─ .github/workflows/        build-ios.yml (IPA), build-windows.yml, build-hoshino-lc.yml (Hoshino LC)
├─ renders/                  26 ảnh chụp các màn hình do --selftest xuất ra
├─ test-output/              selftest.log của lần chạy bản dist
└─ README.md
```

## Dữ liệu & bảo mật

- `%APPDATA%\HoshinoSideload\settings.json` — máy chủ Anisette, email, thiết bị đã chọn, bật/tắt tự động làm mới.
- `%APPDATA%\HoshinoSideload\library.json` — thư viện ứng dụng (đường dẫn IPA gốc, hạn, profile, cờ `deactivated`…).
- `%APPDATA%\HoshinoSideload\backups\<bundle-id>.ipa` — bản sao lưu IPA của các ứng dụng đang **tắt** để bật lại sau.
- `%APPDATA%\HoshinoSideload\logs\app.log` — nhật ký.
- `%APPDATA%\HoshinoSideload\engine\storage\` — trạng thái Anisette (`ani_state`) và chứng chỉ + khoá riêng RSA của bạn (dùng lại cho các lần cài sau). Đây là dữ liệu nhạy cảm, tương đương chứng chỉ Xcode trên máy; không chia sẻ thư mục này. (Khác iLoader: bản này lưu ra file thay vì Windows Credential Manager.)
- **Không lưu mật khẩu Apple ID.** Chỉ email được ghi nhớ để điền sẵn.

## Build từ mã nguồn

Cần Rust (rustup, toolchain MSVC) và .NET 10 SDK.

```bash
# Engine (lần đầu ~15–20 phút trên máy chậm, sau đó incremental vài giây)
cd engine && cargo build --release

# UI
cd ui && dotnet publish -c Release -r win-x64 --self-contained false \
  -p:PublishSingleFile=true -p:DebugType=none -o ../dist

# Copy engine vào dist
cp engine/target/release/hoshino-engine.exe dist/
```

## Kiểm thử

```bash
# 1) Giao thức engine — mock (37 check: login/2FA, team, pairing, install, refresh…)
python tests/engine_protocol_test.py dist/hoshino-engine.exe mock

# 2) Giao thức engine — thật (10 check: usbmuxd, thiết bị, đọc IPA, anisette server thật)
python tests/engine_protocol_test.py dist/hoshino-engine.exe real

# 3) Self-test UI + chụp 26 ảnh màn hình (87 check, dùng engine --mock, dữ liệu ở thư mục tạm)
dist/HoshinoSideload.exe --selftest --render renders --out test-output

# 4) Pairing file thật trên iPhone đang cắm (tạo lockdown + RPPairing cho iOS 17.4+)
python tests/pairing_probe.py dist/hoshino-engine.exe real

# 5) Thăm dò đường đăng nhập thật (máy chủ anisette chết + Apple ID giả)
python tests/login_probe.py dist/hoshino-engine.exe
```

Kết quả lần chạy cuối (bản `dist` v1.2, 19/12/2026):

| Bộ test | Kết quả |
|---|---|
| Engine mock | **ALL PASS (37 checks)** — gồm 2 team giả, `select_team`, `pairing_status/place/generate/export`, `mobile_provision` |
| Engine thật | **ALL PASS (10 checks)** — nhận diện iPhone thật cắm qua USB (iPhone XS, iOS 18.7.9): tên, model, iOS, UDID, serial, pin; `check_anisette` StikStore HTTP 200 (572 ms), SideStore HTTP 200 (13 s từ mạng hiện tại) |
| Pairing probe (thật, iPhone XS iOS 18.7.9) | `pairing_status`: iOS 18.7.9, `supportsRppairing: true`; `pairing_generate`: tạo RPPairing thành công (host `hoshino-xxxxxx`), pairing file **9.874 bytes**, cache lại cho lần sau |
| UI self-test (`dist/HoshinoSideload.exe`) | **ALL PASS (87 checks)** — 0 lỗi binding WPF, 0 exception, 0 crash log; kiểm tra cả HTTP bridge (ping, 401 khi thiếu/sai token, login qua bridge + 2FA qua long-poll, team, nguồn ứng dụng cục bộ tải & cài, pairing, mobile provision, refresh, settings, uninstall, logout, **deactivate/activate + bản sao lưu IPA + `/api/refresh_all` bỏ qua app đang tắt**, **gửi chứng chỉ ký cho LiveContainer qua UI + bridge**); 26 ảnh PNG |
| Login probe | Anisette chết → lỗi `anisette` sau 1,1 s với chuỗi nguyên nhân gọn; anisette StikStore provisioning thành công, GSA trả lời lỗi xác thực sau 5,4 s (`kind: auth`) |

> Lưu ý trung thực: đường **ký + cài lên iPhone** và **đăng nhập bằng Apple ID thật (có 2FA)** chưa thể chạy thử ở đây vì môi trường không có Apple ID thật và không thao tác được trên iPhone. Code iOS (`mobile/`) được biên dịch qua GitHub Actions (`build-ios.yml`), lần build `mobile-v1.1.0` đã thành công (artifact `HoshinoMobile-unsigned-ipa`); giao diện trên máy thật chưa được chụp lại từ iPhone.

## Xử lý sự cố

| Hiện tượng | Cách xử lý |
|---|---|
| "Không kết nối được usbmuxd" / không thấy thiết bị | Cài iTunes (bản từ apple.com, không phải Microsoft Store) hoặc Apple Devices; kiểm tra dịch vụ *Apple Mobile Device Service* đang chạy; thử cổng USB/cáp khác. |
| Thiết bị hiện "Chưa tin cậy" | Mở khoá iPhone, bấm **Tin cậy**, rút cắm lại cáp. |
| Đăng nhập lỗi (auth / anisette) | Kiểm tra email/mật khẩu; bấm **Kiểm tra** cạnh máy chủ Anisette; đổi máy chủ (StikStore ↔ SideStore ↔ iloader ↔ Jkcoxson); bấm **Đặt lại trạng thái Anisette** rồi đăng nhập lại. |
| Sai mã 2FA | Nhập lại mã mới; dùng *Gửi lại mã* / *Gửi tới thiết bị* / chọn số SMS khác. |
| "Đã đạt giới hạn chứng chỉ" | Tick chứng chỉ cũ trong hộp thoại để thu hồi rồi tiếp tục (hoặc thu hồi ở mục Chứng chỉ). |
| Hết App ID / "Not enough available app IDs" | Xoá App ID không dùng ở mục App ID hoặc đợi hạn 7 ngày. |
| App báo "Đã hết hạn" | Bấm **Làm mới** (cần file IPA gốc còn trên máy); nếu mất file, xoá khỏi thư viện và cài lại từ IPA. |
| Muốn tạm gỡ app nhưng giữ để cài lại sau | Bấm **Tắt** cạnh app (hoặc trong Hoshino Mobile: ⋯ → *Tắt (giữ bản sao lưu)*) — app bị gỡ khỏi iPhone, IPA được lưu trong `backups/`; bấm **Bật lại** để ký & cài lại (không cần file IPA gốc). |
| Muốn LiveContainer cài IPA bằng chứng chỉ của mình | **Hoshino LC:** tab **Hoshino → Nhận chứng chỉ từ PC** (một chạm, tự kiểm tra team). **LiveContainer thường:** Máy tính: **Pairing file → Gửi chứng chỉ ký cho LiveContainer**; iPhone: LiveContainer → **Settings → Import Certificate** → `hoshino-cert.p12`, nhập mật khẩu (đã copy sẵn). Chứng chỉ phải cùng team đã ký LiveContainer. |
| Tab Hoshino báo team chứng chỉ khác team LiveContainer | LiveContainer đang được ký bằng Apple ID khác với tài khoản đang đăng nhập trên PC. Cài lại Hoshino LC bằng đúng Apple ID đó (hoặc đăng nhập đúng tài khoản trên PC) rồi bấm *Nhận chứng chỉ từ PC* lại. |
| Hoshino Mobile hết hạn / muốn tự làm mới | Trong app: **Cài đặt → Làm mới chính Hoshino Mobile → Làm mới Hoshino Mobile** (iPhone cắm vào máy tính đang chạy Hoshino Sideload). Hoặc bấm *Làm mới* cho `com.hoshino.mobile.…` trong thư viện trên máy tính. |
| Muốn xem lỗi chi tiết | Mục **Nhật ký** (lọc "Lỗi") hoặc `%APPDATA%\HoshinoSideload\logs\app.log`. |
| Hoshino Mobile không kết nối được máy tính | Điện thoại và PC phải cùng mạng Wi-Fi; cho phép `HoshinoSideload.exe` qua Windows Firewall (hoặc bấm "Khởi động lại" cạnh địa chỉ bridge trong Cài đặt); kiểm tra đúng IP LAN `192.168.x.x` + mã 8 ký tự; hoặc bấm **Gửi pairing + cấu hình cho Hoshino Mobile** rồi trong app bấm **Đọc cấu hình từ máy tính**. |
| "Không truy cập được Documents của …" khi đặt pairing | Mở ứng dụng đích trên iPhone ít nhất một lần (SideStore / LiveContainer / StikDebug) rồi thử lại — House Arrest chỉ hoạt động với app đã chạy. |

## Giới hạn đã biết

- **Security Key 2FA**: chưa hỗ trợ (lõi `isideload` và cả iLoader/AltStore đều chưa hỗ trợ); app báo rõ khi gặp. Dùng Apple ID 2FA thiết bị tin cậy / SMS.
- **Hoshino Mobile** là companion điều khiển máy tính qua Wi-Fi (cần PC bật Hoshino Sideload, có thể chạy nền/khay hệ thống + tự khởi động cùng Windows). Không tự ký IPA trên máy.
- **LiveContainer**: app tích hợp sẵn LiveContainer (cài/mở từ tab Cài IPA) cho việc cài IPA không cần Apple ID và chạy nhiều phiên bản; không viết lại LiveContainer. Bản **Hoshino LC** (LiveContainer + SideStore + tab Hoshino) build từ fork `nuhuh-ahh/LiveContainer` qua GitHub Actions; chưa chạy thử trên iPhone thật trong môi trường này (chỉ xác nhận biên dịch + có symbol tab Hoshino trong binary).
- **On-device refresh trong Hoshino LC**: dùng SideStore nhúng sẵn cần hồ sơ VPN (WireGuard/StosVPN) cài một lần trên máy — app không cài profile VPN hộ được; chưa có UI Hoshino riêng cho bước này.
- Pairing file: đã tự đặt cho SideStore / LiveContainer / StikDebug / StikStore / Feather / Protokolle / Hoshino Mobile. SideStore vẫn cần cấu hình VPN (WireGuard) một lần theo hướng dẫn của SideStore — app không cài profile VPN hộ được.
- Tự động làm mới chạy khi app còn sống (kể cả khi thu xuống khay); tắt hẳn app thì không refresh.
- Chưa tải được IPA từ App Store (chỉ nhận file `.ipa` từ máy hoặc từ nguồn AltStore/SideStore).
- Code iOS chưa được biên dịch thử trên Windows — lần build đầu tiên chạy qua GitHub Actions (`build-ios.yml`).

## Giấy phép & ghi công

Mã nguồn MIT. Lõi ký/cài dựa trên các dự án mã nguồn mở:

- [isideload](https://github.com/nab138/isideload) của nab138 (MIT) — GSA/SRP, anisette v3, developer API, ký & cài.
- [idevice](https://github.com/jkcoxson/idevice) của jkcoxson (MIT) — usbmuxd, lockdown, AFC, installation_proxy.
- [apple-codesign-quick](https://github.com/Dadoum/apple-codesign-quick) của Dadoum — xử lý provisioning profile / chữ ký.
- Ý tưởng & tham chiếu luồng người dùng từ [iloader](https://github.com/nab138/iloader) (MIT).

Dự án cá nhân, không liên kết với Apple, SideStore, StikStore hay iLoader. Chỉ dùng với Apple ID và thiết bị của chính bạn.

Riêng bản **Hoshino LC** (`mobile/lc-overlay/` + fork LiveContainer/SideStore) là tác phẩm phái sinh của [LiveContainer](https://github.com/LiveContainer/LiveContainer) và [SideStore](https://github.com/SideStore/SideStore) nên phát hành theo **AGPL-3.0**; mã nguồn đầy đủ gồm fork `nuhuh-ahh/LiveContainer` + overlay trong repo này.
