# Hoshino Mobile — app iPhone (Liquid Glass)

App SwiftUI thuần cho iPhone XS / iOS 18.7.9 (tối thiểu iOS 16), giao diện **Liquid Glass**: nền tối với các quầng sáng màu trôi chậm, thẻ kính `ultraThinMaterial` viền sáng gradient, thanh tab nổi với chỉ báo trượt `matchedGeometryEffect`, nút bấm co giãn theo lò xo, toast kính, sheet 2FA / thu hồi chứng chỉ.

Đây là **companion** của Hoshino Sideload trên máy tính: app kết nối qua Wi-Fi tới HTTP bridge của máy tính (cổng 8765, token 8 ký tự) để:

| Tab | Chức năng |
|---|---|
| **Ứng dụng** | Danh sách app trong thư viện: hạn còn lại (badge màu), trạng thái trên máy, Làm mới, Làm mới tất cả, Gỡ khỏi iPhone, Xoá khỏi thư viện, tiến trình cài. |
| **Nguồn** | Thêm/xoá URL nguồn AltStore/SideStore, tải lại, duyệt app (icon, tên, phiên bản, dung lượng), **Cài** (máy tính tải IPA rồi ký & cài). |
| **Cài IPA** | Cài IPA theo đường dẫn trên máy tính; cài nhanh SideStore / LiveContainer / SideStore+LiveContainer; mở LiveContainer (cài IPA không cần Apple ID + nhân bản nhiều phiên bản, có cài đặt riêng như LiveContainer). |
| **Tài khoản** | Đăng nhập Apple ID (2FA sheet: mã 6 số, gửi tới thiết bị, gửi lại, chọn số SMS), chọn team khi có nhiều team, xem/đổi máy chủ Anisette + kiểm tra, đặt lại Anisette, đăng xuất. |
| **Cài đặt** | Kết nối máy tính (URL + mã, đọc `hoshino-bridge.json` trong Documents), bật/tắt tự động làm mới & tự động đặt pairing file, trạng thái pairing file của app và của SideStore/LiveContainer/StikDebug…, nút đặt pairing / gửi cấu hình về app. |

## Cấu trúc

```
mobile/
├─ project.yml                        XcodeGen (iOS 16.0, bundle com.hoshino.mobile, không ký)
├─ HoshinoMobile/Sources/
│   ├─ HoshinoMobileApp.swift         @main, đọc cấu hình khi app active
│   ├─ Models.swift                   model Codable khớp JSON của bridge
│   ├─ BridgeClient.swift             URLSession + long-poll /api/events, actions
│   ├─ Theme.swift                    palette, LiquidBackground, GlassCard, PillButton, Chip, GlassField, AppIcon, Toast
│   ├─ RootView.swift                 header, tab bar kính, banner kết nối, sheets
│   ├─ AppsView.swift                 thư viện + làm mới
│   ├─ SourcesView.swift              nguồn ứng dụng
│   ├─ InstallView.swift              cài IPA / SideStore / LiveContainer
│   ├─ AccountView.swift              Apple ID, 2FA sheet, team, Anisette, MaxCerts sheet
│   └─ SettingsView.swift             kết nối, tự động làm mới, pairing, giới thiệu
├─ HoshinoMobile/Resources/
│   ├─ Info.plist                     ATS cho phép HTTP LAN, quyền Local Network, Files sharing, scheme livecontainer
│   └─ Assets.xcassets/               AppIcon (icon-1024.png) + AccentColor
└─ tools/make_icon.py                 sinh icon 1024×1024 bằng Python thuần (zlib PNG)
```

## Build bằng GitHub Actions

1. Push `HoshinoSideload/` lên GitHub (root repo = thư mục `HoshinoSideload`).
2. Actions → **Build Hoshino Mobile (unsigned IPA)** → *Run workflow* (hoặc push tag `mobile-v1.0.0`).
3. Workflow: `brew install xcodegen` → `xcodegen generate` → `xcodebuild -sdk iphoneos CODE_SIGNING_ALLOWED=NO` → zip `Payload/HoshinoMobile.app` → artifact **`HoshinoMobile-unsigned-ipa`** (và release nếu là tag).
4. Tải `HoshinoMobile.ipa` về, đặt vào `dist/mobile/HoshinoMobile.ipa` (cạnh `HoshinoSideload.exe`).
5. Trong Hoshino Sideload trên PC: **Pairing file → Cài Hoshino Mobile** (ký bằng Apple ID rồi cài qua USB) → **Gửi pairing + cấu hình cho Hoshino Mobile**.
6. Mở app trên iPhone: tự đọc `hoshino-bridge.json` trong Documents và kết nối; nếu chưa có cấu hình, nhập `http://<IP máy tính>:8765` + mã 8 ký tự (hiện trong Cài đặt của app trên PC).

Build cục bộ trên macOS (nếu có):

```bash
brew install xcodegen
cd mobile && xcodegen generate
xcodebuild -project HoshinoMobile.xcodeproj -scheme HoshinoMobile -configuration Release -sdk iphoneos -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
mkdir -p Payload && cp -R build/Build/Products/Release-iphoneos/HoshinoMobile.app Payload/ && zip -qry HoshinoMobile.ipa Payload
```
