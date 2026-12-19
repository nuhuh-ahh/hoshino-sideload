import SwiftUI

struct AccountView: View {
    @EnvironmentObject var client: BridgeClient
    @State private var email = ""
    @State private var password = ""
    @State private var selectedServer = "ani3.stikstore.app"
    @State private var customServer = ""
    @State private var useCustom = false
    @State private var anisetteStatus = ""
    @State private var anisetteOk: Bool?
    @State private var showLogoutConfirm = false
    @State private var showResetConfirm = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                if client.state?.account?.loggedIn == true, let acc = client.state?.account {
                    loggedInCard(acc)
                    teamCard(acc)
                    anisetteCard(loggedIn: true)
                    sessionButtons
                } else {
                    loginCard
                    anisetteCard(loggedIn: false)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 120)
        }
        .onAppear {
            if let s = client.state?.settings {
                if s.useCustomAnisette == true, let c = s.customAnisette, !c.isEmpty {
                    useCustom = true
                    customServer = c
                } else if let server = s.anisetteServer, !server.isEmpty {
                    selectedServer = server
                }
            }
        }
        .onChange(of: client.state?.account?.loggedIn) { value in
            if value == true { password = "" }
        }
        .confirmationDialog("Đăng xuất Apple ID?", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("Đăng xuất", role: .destructive) {
                Task {
                    if await client.post("/api/logout", [:]) {
                        client.toast("Đã đăng xuất.", kind: "info")
                    }
                }
            }
            Button("Huỷ", role: .cancel) { }
        } message: {
            Text(client.localMode
                 ? "Phiên đăng nhập bị xoá khỏi iPhone này. Chứng chỉ và App ID trên tài khoản Apple vẫn giữ nguyên."
                 : "Phiên đăng nhập bị xoá khỏi máy tính. Chứng chỉ và App ID trên tài khoản Apple vẫn giữ nguyên.")
        }
        .confirmationDialog("Đặt lại trạng thái Anisette?", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("Đặt lại", role: .destructive) {
                Task { await client.resetAnisette() }
            }
            Button("Huỷ", role: .cancel) { }
        } message: {
            Text("Dữ liệu giả lập thiết bị Apple sẽ bị xoá và bạn cần đăng nhập lại Apple ID.")
        }
    }

    // MARK: - Login

    private var loginCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Đăng nhập Apple ID", systemImage: "person.crop.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Palette.text)
                Text(client.localMode
                     ? "Dùng Apple ID cá nhân (miễn phí cũng được). Mật khẩu chỉ dùng để đăng nhập với Apple ngay trên iPhone này, không được lưu lại. Sau lần đăng nhập đầu, Hoshino ghi nhớ phiên (giống SideStore) nên mở lại app không phải nhập lại — chỉ cần đăng nhập lại khi phiên Apple hết hạn hoặc bạn bấm Đăng xuất."
                     : "Dùng Apple ID cá nhân (miễn phí cũng được). Mật khẩu chỉ gửi tới máy tính để đăng nhập với Apple, không được lưu lại.")
                    .font(.system(size: 12.5))
                    .foregroundColor(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                GlassField(placeholder: "Email Apple ID", text: $email, keyboard: .emailAddress)
                GlassField(placeholder: "Mật khẩu", text: $password, secure: true)
                if let err = client.loginError {
                    Text(err)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(Palette.red)
                        .lineLimit(4)
                }
                HStack(spacing: 8) {
                    PillButton(title: client.loginBusy ? "Đang đăng nhập…" : "Đăng nhập", icon: "key.fill",
                               disabled: client.loginBusy || email.isEmpty || password.isEmpty,
                               action: {
                                   Task {
                                       await client.login(email: email.trimmingCharacters(in: .whitespaces),
                                                          password: password,
                                                          anisetteUrl: currentAnisetteUrl,
                                                          teamId: nil)
                                   }
                               })
                    if client.loginBusy {
                        ProgressView().tint(Palette.accent)
                    }
                }
                Text("Apple ID bật Security Key 2FA chưa được hỗ trợ bởi lõi ký — hãy dùng tài khoản xác thực bằng thiết bị tin cậy hoặc SMS.")
                    .font(.system(size: 11.5))
                    .foregroundColor(Palette.muted)
            }
        }
    }

    // MARK: - Logged in

    private func loggedInCard(_ acc: AccountState) -> some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(LinearGradient(colors: [Palette.accent, Palette.accent2], startPoint: .topLeading, endPoint: .bottomTrailing))
                        Text(acc.initial).font(.system(size: 20, weight: .bold)).foregroundColor(.white)
                    }
                    .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(acc.displayName).font(.system(size: 17, weight: .semibold)).foregroundColor(Palette.text)
                        Text(acc.email ?? "").font(.system(size: 13)).foregroundColor(Palette.secondary)
                        Text("Team " + (acc.teamId ?? "—") + (acc.teamName.map { " · " + $0 } ?? ""))
                            .font(.system(size: 11.5))
                            .foregroundColor(Palette.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill").font(.system(size: 11, weight: .semibold)).foregroundColor(Palette.mint)
                    Text(client.localMode
                         ? "Phiên được ghi nhớ trên iPhone — lần sau mở app tự đăng nhập lại."
                         : "Phiên được ghi nhớ trên máy tính — lần sau mở app tự đăng nhập lại.")
                        .font(.system(size: 11.5))
                        .foregroundColor(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 10)
            }
        }
    }

    private func teamCard(_ acc: AccountState) -> some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Team phát triển", systemImage: "person.2.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Palette.text)
                let teams = acc.teams ?? []
                if teams.count > 1 {
                    ForEach(teams) { t in
                        Button {
                            Task { await client.selectTeam(t.teamId) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.name ?? t.teamId).font(.system(size: 14, weight: .semibold)).foregroundColor(Palette.text)
                                    Text(t.teamId + (t.type.map { " · " + $0 } ?? "")).font(.system(size: 11.5)).foregroundColor(Palette.muted)
                                }
                                Spacer()
                                Image(systemName: acc.teamId == t.teamId ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(acc.teamId == t.teamId ? Palette.mint : Palette.muted)
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(acc.teamId == t.teamId ? 0.10 : 0.04)))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(acc.teamId == t.teamId ? Palette.mint.opacity(0.5) : Color.white.opacity(0.1), lineWidth: 1))
                        }
                        .buttonStyle(PressableStyle())
                    }
                } else {
                    Text("Team: " + (acc.teamName ?? acc.teamId ?? "—") + " (" + (acc.teamId ?? "") + ")")
                        .font(.system(size: 13))
                        .foregroundColor(Palette.secondary)
                }
            }
        }
    }

    private var sessionButtons: some View {
        HStack(spacing: 8) {
            PillButton(title: "Đặt lại Anisette", icon: "arrow.counterclockwise", filled: false, action: { showResetConfirm = true })
            PillButton(title: "Đăng xuất", icon: "rectangle.portrait.and.arrow.right", filled: false, action: { showLogoutConfirm = true })
        }
    }

    // MARK: - Anisette

    private var presetOptions: [AnisetteOption] {
        let defaults = client.state?.settings?.defaultAnisette ?? []
        if defaults.isEmpty {
            return [
                AnisetteOption(label: "StikStore (ani3.stikstore.app)", url: "ani3.stikstore.app"),
                AnisetteOption(label: "SideStore (new.ani.sidestore.io)", url: "new.ani.sidestore.io"),
                AnisetteOption(label: "iloader (ani.iloader.app)", url: "ani.iloader.app"),
                AnisetteOption(label: "Jkcoxson (mac-ani.jkcoxson.com)", url: "mac-ani.jkcoxson.com"),
            ]
        }
        return defaults
    }

    private var currentAnisetteUrl: String {
        useCustom ? customServer.trimmingCharacters(in: .whitespaces) : selectedServer
    }

    private func anisetteCard(loggedIn: Bool) -> some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Máy chủ Anisette", systemImage: "server.rack")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Palette.text)
                if loggedIn {
                    Text("Đang dùng: " + (client.state?.account?.anisetteUrl ?? client.state?.settings?.anisetteServer ?? "—"))
                        .font(.system(size: 13))
                        .foregroundColor(Palette.secondary)
                    Text("Muốn đổi máy chủ: bấm \"Đặt lại Anisette\" rồi đăng nhập lại với máy chủ mới.")
                        .font(.system(size: 12))
                        .foregroundColor(Palette.muted)
                } else {
                    Menu {
                        ForEach(presetOptions) { o in
                            Button(o.label) {
                                useCustom = false
                                selectedServer = o.url
                                anisetteStatus = ""
                                anisetteOk = nil
                            }
                        }
                        Button("Tuỳ chỉnh…") {
                            useCustom = true
                            anisetteStatus = ""
                            anisetteOk = nil
                        }
                    } label: {
                        HStack {
                            Text(useCustom ? "Tuỳ chỉnh…" : (presetOptions.first { $0.url == selectedServer }?.label ?? selectedServer))
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(Palette.text)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(Palette.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.06)))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                    }
                    if useCustom {
                        GlassField(placeholder: "https://ani.example.com", text: $customServer, keyboard: .URL)
                    }
                    HStack(spacing: 8) {
                        PillButton(title: "Kiểm tra máy chủ", icon: "waveform.path.ecg", filled: false, action: checkAnisette)
                        if !anisetteStatus.isEmpty {
                            Text(anisetteStatus)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(anisetteOk == true ? Palette.mint : Palette.red)
                                .lineLimit(2)
                        }
                    }
                    Text("Máy chủ Anisette cung cấp dữ liệu giả lập thiết bị Apple để đăng nhập. Nếu đăng nhập lỗi, hãy thử máy chủ khác.")
                        .font(.system(size: 11.5))
                        .foregroundColor(Palette.muted)
                }
            }
        }
    }

    private func checkAnisette() {
        let url = currentAnisetteUrl
        guard !url.isEmpty else { return }
        anisetteStatus = "Đang kiểm tra…"
        anisetteOk = nil
        Task {
            let r = await client.checkAnisette(url)
            anisetteOk = r.ok
            anisetteStatus = (r.ok ? "✓ " : "✗ ") + r.message
        }
    }
}

// MARK: - 2FA sheet

struct TwoFactorSheet: View {
    @EnvironmentObject var client: BridgeClient
    let params: TwoFactorParams
    @State private var code = ""
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Color(hex: "#0B0E18").ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                header
                Text(descText)
                    .font(.system(size: 13.5))
                    .foregroundColor(Palette.secondary)
                errorText
                codeField
                actionRow
                othersSection
                Spacer()
                abortButton
            }
            .padding(22)
        }
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .foregroundColor(Palette.accent)
            Text("Xác thực hai yếu tố")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(Palette.text)
            Spacer()
        }
    }

    @ViewBuilder
    private var errorText: some View {
        if let err = params.lastError, !err.isEmpty {
            Text(err)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Palette.red)
        }
    }

    private var codeField: some View {
        GlassField(placeholder: "Mã 6 chữ số", text: $code, keyboard: .numberPad)
            .focused($focused)
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    focused = true
                }
            }
    }

    private var actionRow: some View {
        VStack(spacing: 8) {
            PillButton(title: "Xác nhận", icon: "checkmark", disabled: code.count < 6, fullWidth: true, action: {
                Task { await client.submit2fa(action: "submit_code", code: code) }
            })
            HStack(spacing: 8) {
                PillButton(title: "Gửi tới thiết bị", icon: "iphone.radiowaves.left.and.right", filled: false, compact: true, action: {
                    Task { await client.submit2fa(action: "send_to_devices") }
                })
                PillButton(title: "Gửi lại", icon: "arrow.clockwise", filled: false, compact: true, action: {
                    Task { await client.submit2fa(action: "resend") }
                })
            }
        }
    }

    @ViewBuilder
    private var othersSection: some View {
        let others: [TrustedNumber] = otherNumbers
        if !others.isEmpty {
            Text("Hoặc gửi SMS tới số khác:")
                .font(.system(size: 12))
                .foregroundColor(Palette.muted)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(others) { n in
                        PillButton(title: "Gửi SMS tới " + n.numberWithDialCode, icon: "message.fill", filled: false, compact: true, action: {
                            Task { await client.submit2fa(action: "send_sms", numberId: n.id) }
                        })
                    }
                }
            }
        }
    }

    private var abortButton: some View {
        Button {
            Task { await client.submit2fa(action: "abort") }
        } label: {
            Text("Huỷ")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Palette.red)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(PressableStyle())
    }

    private var descText: String {
        if params.unknown == true {
            return "Phương thức xác thực trước đó không thành công. Hãy gửi mã tới thiết bị Apple hoặc chọn số điện thoại bên dưới."
        }
        if params.sms == true {
            var number: String = "số điện thoại tin cậy"
            let list: [TrustedNumber] = params.numbers ?? []
            if let sel: UInt32 = params.selectedNumberId {
                for n in list where n.id == sel {
                    number = n.numberWithDialCode
                }
            }
            return "Nhập mã xác thực 6 chữ số được gửi qua SMS tới " + number + "."
        }
        return "Nhập mã xác thực 6 chữ số hiển thị trên thiết bị Apple của bạn."
    }

    private var otherNumbers: [TrustedNumber] {
        let list: [TrustedNumber] = params.numbers ?? []
        guard let sel: UInt32 = params.selectedNumberId else { return list }
        return list.filter { $0.id != sel }
    }
}

// MARK: - Max certs sheet

struct MaxCertsSheet: View {
    @EnvironmentObject var client: BridgeClient
    let certs: [MaxCert]
    @State private var selected: Set<String> = []

    var body: some View {
        ZStack {
            Color(hex: "#0B0E18").ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                header
                subtitle
                certList
                footer
            }
            .padding(22)
        }
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.shield.fill")
                .foregroundColor(Palette.amber)
            Text("Đã đạt giới hạn chứng chỉ")
                .font(.system(size: 19, weight: .bold))
                .foregroundColor(Palette.text)
            Spacer()
        }
    }

    private var subtitle: some View {
        Text("Apple ID miễn phí chỉ cho phép tối đa 3 chứng chỉ phát triển. Chọn chứng chỉ cũ để thu hồi rồi tiếp tục cài đặt.")
            .font(.system(size: 13))
            .foregroundColor(Palette.secondary)
    }

    private var certList: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 8) {
                ForEach(certs) { c in
                    CertSelectRow(cert: c, isSelected: selected.contains(c.id), onTap: {
                        toggle(c)
                    })
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            PillButton(title: "Thu hồi & tiếp tục", icon: "trash", tint: Palette.red, disabled: selected.isEmpty, action: {
                revokeSelected()
            })
            PillButton(title: "Huỷ", filled: false, action: {
                Task { await client.respondMaxCerts(nil) }
            })
        }
    }

    private func revokeSelected() {
        var serials: [String] = []
        for c in certs where selected.contains(c.id) {
            if let s = c.serialNumber {
                serials.append(s)
            }
        }
        Task { await client.respondMaxCerts(serials) }
    }

    private func toggle(_ c: MaxCert) {
        if selected.contains(c.id) {
            selected.remove(c.id)
        } else {
            selected.insert(c.id)
        }
    }
}

private struct CertSelectRow: View {
    let cert: MaxCert
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(isSelected ? Palette.accent : Palette.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(cert.name ?? "Chứng chỉ")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(Palette.text)
                        .lineLimit(1)
                    Text(subtitleText)
                        .font(.system(size: 11.5))
                        .foregroundColor(Palette.muted)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(rowFill))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(rowStroke, lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
    }

    private var subtitleText: String {
        let machine: String = cert.machineName ?? "?"
        let serial: String = cert.serialNumber ?? ""
        return "Máy: " + machine + " · Serial: " + String(serial.prefix(12))
    }

    private var rowFill: Color {
        return Color.white.opacity(isSelected ? 0.10 : 0.04)
    }

    private var rowStroke: Color {
        return isSelected ? Palette.accent.opacity(0.6) : Color.white.opacity(0.1)
    }
}
