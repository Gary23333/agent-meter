import AppKit
import SwiftUI

@MainActor
enum SyncWindow {
    private static var window: NSWindow?
    private static let delegate = ReleaseOnClose()

    private final class ReleaseOnClose: NSObject, NSWindowDelegate {
        func windowWillClose(_ notification: Notification) {
            SyncWindow.window?.contentViewController = nil
            SyncWindow.window = nil
        }
    }

    static func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 586, height: 660),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "多设备同步"
            w.contentMinSize = NSSize(width: 468, height: 410)
            w.isReleasedWhenClosed = false
            w.delegate = delegate
            w.contentViewController = NSHostingController(rootView: SyncPairingView().environment(UsageStore.shared))
            w.center()
            window = w
        }
        StatusBarController.shared.closePanel()
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak window] in window?.makeKey() }
    }
}

private enum PairMode: String, CaseIterable, Identifiable {
    case host, join
    var id: String { rawValue }
    var label: String { self == .host ? "创建配对码" : "输入配对码" }
}

private struct SyncDeviceRow: Identifiable {
    let id: String
    let name: String
    let isLocal: Bool
    let version: String
    let detail: String
    let observedAt: Date?
}

struct SyncPairingView: View {
    @Environment(UsageStore.self) private var store
    private let configurationLoader: () -> SyncConfiguration?

    init(configurationLoader: @escaping () -> SyncConfiguration? = SyncConfigurationStore.load) {
        self.configurationLoader = configurationLoader
    }
    @State private var config: SyncConfiguration?
    @State private var showingPairing = false
    @State private var mode: PairMode = .host
    @State private var deviceName = ""
    @State private var codeInput = ""
    @State private var invitation: PairingInvitation?
    @State private var initiator: PairingInitiator?
    @State private var joiner: PairingJoiner?
    @State private var pendingJoin: SyncConfiguration?
    @State private var verificationCode: String?
    @State private var task: Task<Void, Never>?
    @State private var operationID: UUID?
    @State private var working = false
    @State private var copied = false
    @State private var errorMessage: String?
    @State private var removing: SyncDeviceRow?
    @State private var confirmingLeave = false

    private var inPairing: Bool { config == nil || showingPairing }
    private var controlsBusy: Bool { working || store.syncRunning || store.syncManaging }
    private var expiry: Date? { invitation?.slot.expiresAt ?? joiner?.lookup.expiresAt }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                header
                if inPairing {
                    pairingCard
                } else {
                    overview
                    archiveOverview
                    deviceList
                    preferences
                }
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let message = store.syncMessage, config == nil {
                    Text(message).font(.callout).themeForeground(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("syncResult")
                }
                Text("设备间同步汇总用量、额度和选中的偏好设置。会话正文与登录凭据留在各自设备。")
                    .font(.caption).themeForeground(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 660, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 468, idealWidth: 586, minHeight: 410, idealHeight: 660)
        .themedRoot(store.theme)
        .onAppear {
            config = configurationLoader()
            deviceName = store.syncDeviceName
        }
        .onDisappear { stopPairing() }
        .onChange(of: store.syncPairingInvalidated) {
            stopPairing()
            config = configurationLoader()
            showingPairing = false
        }
        .confirmationDialog("移除同步设备", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { device in
            Button("移除「\(device.name)」", role: .destructive) {
                Task { await store.forgetSyncDevice(device.id) }
            }
        } message: { device in
            Text("「\(device.name)」的同步记录将从空间里清除。新版同步服务还会要求设备重新配对后才能上传。")
        }
        .alert("退出同步空间？", isPresented: $confirmingLeave) {
            Button("退出同步", role: .destructive) { leaveSpace() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机会停止同步并清除其他设备的同步缓存。")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 43, height: 43)
                .foregroundStyle(store.theme.accent[0])
                .background(store.theme.accent[0].opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("多设备同步").font(.system(size: 23, weight: .semibold)).themeForeground()
                    .accessibilityAddTraits(.isHeader)
                if inPairing {
                    Text("通过配对码连接你的设备").font(.callout).themeForeground(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var overview: some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    let status = store.syncRunning ? "正在同步" : store.syncManaging ? "正在更新设备" : "已配对"
                    Label(status, systemImage: store.syncRunning ? "arrow.clockwise" : "checkmark.circle.fill")
                        .font(.headline).themeForeground()
                    let last = store.lastSyncAt ?? localObservedDate
                    Text(last.map { "最近同步 " + Fmt.moment($0) } ?? "本机尚未完成首次同步")
                        .font(.callout).themeForeground(.secondary)
                }
                Spacer()
                if store.syncRunning { ProgressView().controlSize(.small).accessibilityLabel("正在同步") }
                Button("立即同步", systemImage: "arrow.clockwise") { Task { await store.syncNow() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(controlsBusy)
            }
            if let message = store.syncMessage {
                Text(message).font(.callout).themeForeground(.secondary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("syncResult")
            }
        }
    }

    @ViewBuilder private var archiveOverview: some View {
        if let archive = store.syncHistory?["archive"], !archive.isNull {
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    Label("用量持久化", systemImage: "archivebox.fill")
                        .font(.headline).themeForeground()
                    let rows = archive["rows"].double ?? 0
                    let oldest = archive["oldest_day"].string
                    let newest = archive["newest_day"].string
                    Text("\(Int(rows)) 行本机归档" + (oldest.map { " · \($0)" } ?? "") + (newest.map { " 至 \($0)" } ?? ""))
                        .font(.callout).themeForeground(.secondary)
                    if let restored = archive["restored_rows"].double, restored > 0 {
                        Text("当前从归档补回 \(Int(restored)) 行历史，不与实时用量重复计算。")
                            .font(.caption).foregroundStyle(store.theme.accent[0])
                    }
                    if let error = archive["write_error"].string {
                        Text(error).font(.caption).foregroundStyle(.orange)
                    }
                    Text("删除被统计 App 或其日志不会清除已归档用量。重装后可从加密云记录恢复；若钥匙串与所有配对设备都丢失，服务端无法解密。")
                        .font(.caption).themeForeground(.tertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func syncDate(_ value: JSON) -> Date? {
        value.date ?? value.double.map(Date.init(timeIntervalSince1970:))
    }

    private func reportedUpload(_ device: JSON) -> Date? {
        syncDate(device["uploaded_at"]) ?? syncDate(device["generated_at"])
    }

    private var localObservedDate: Date? {
        store.syncHistory?["devices"].array.first { $0["device"].string == config?.deviceID }.flatMap(reportedUpload)
    }

    private var devices: [SyncDeviceRow] {
        guard let config else { return [] }
        let local = SyncDeviceRow(id: config.deviceID, name: store.syncDeviceName, isLocal: true,
                                  version: UsageStore.appVersion, detail: "本机", observedAt: store.lastSyncAt ?? localObservedDate)
        let remote = (store.syncHistory?["devices"].array ?? []).compactMap { device -> SyncDeviceRow? in
            guard let id = device["device"].string, id != config.deviceID else { return nil }
            let name = SyncConfigurationStore.label(name: device["name"].string ?? "", device: id)
            let labels = [("days", "天用量"), ("quota", "个额度窗口"), ("accounts", "个账户")]
            let counts = labels.compactMap { key, label -> String? in
                guard let value = device[key].double, value > 0 else { return nil }
                return Fmt.grouped(value) + " " + label
            }
            return SyncDeviceRow(id: id, name: name, isLocal: false, version: device["app_version"].string ?? "",
                                 detail: counts.isEmpty ? "暂时没有可合并的明细" : counts.joined(separator: " · "),
                                 observedAt: reportedUpload(device))
        }
        return [local] + remote.sorted {
            ($0.observedAt ?? .distantPast) > ($1.observedAt ?? .distantPast)
        }
    }

    private var deviceList: some View {
        let rows = devices
        return Card {
            HStack {
                Text("设备").font(.headline).themeForeground().accessibilityAddTraits(.isHeader)
                Text("\(rows.count) 台").font(.caption).themeForeground(.secondary)
                Spacer()
                Button("添加设备", systemImage: "plus") {
                    stopPairing()
                    mode = .host
                    showingPairing = true
                    beginHosting()
                }
                .disabled(controlsBusy)
            }
            ForEach(rows) { row in
                if !row.isLocal { Divider() }
                deviceRow(row)
            }
            if rows.count == 1 {
                Text("另一台设备完成首次同步后，会在这里出现。").font(.caption).themeForeground(.secondary)
            }
        }
    }

    private func deviceRow(_ row: SyncDeviceRow) -> some View {
        HStack(spacing: 10) {
            Image(systemName: row.isLocal ? "laptopcomputer" : "display")
                .frame(width: 24).themeForeground(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.name).font(.system(size: 13, weight: .semibold)).themeForeground()
                    .lineLimit(1).truncationMode(.middle).help(row.name)
                Text(row.version.isEmpty ? row.detail : "\(row.detail) · v\(row.version)")
                    .font(.caption).themeForeground(.secondary).lineLimit(2)
            }
            Spacer(minLength: 6)
            if let observedAt = row.observedAt {
                Text(Fmt.moment(observedAt)).font(.caption).themeForeground(.secondary)
                    .help(row.isLocal ? "本机最近同步时间" : "远端上传或采样时间")
            } else {
                Text("暂无同步时间").font(.caption).themeForeground(.tertiary)
            }
            if !row.isLocal {
                Menu {
                    Button("移除设备…", role: .destructive) { removing = row }
                } label: {
                    Image(systemName: "ellipsis").accessibilityLabel("管理「\(row.name)」")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(controlsBusy)
            }
        }
        .padding(.vertical, 3)
    }

    private var preferences: some View {
        Card {
            Text("同步设置").font(.headline).themeForeground().accessibilityAddTraits(.isHeader)
            Picker("自动同步", selection: Binding(get: { store.syncInterval }, set: { store.syncInterval = $0 })) {
                ForEach(SyncInterval.allCases) { Text($0.label).tag($0) }
            }
            Toggle("同步界面偏好与预算", isOn: Binding(get: { store.syncPreferencesEnabled },
                                                    set: { store.syncPreferencesEnabled = $0 }))
            HStack(spacing: 8) {
                TextField("本机设备名称", text: $deviceName).onSubmit(saveDeviceName)
                Button("保存名称", action: saveDeviceName).disabled(deviceName == store.syncDeviceName || controlsBusy)
            }
            DisclosureGroup("连接详情") {
                if let config {
                    Text(config.baseURL).textSelection(.enabled)
                    Text("空间 " + config.shortenedSpace + " · 设备 " + config.shortenedDevice)
                        .monospaced().textSelection(.enabled)
                }
            }
            .font(.caption).themeForeground(.secondary)
            Divider()
            Button("退出同步空间…", role: .destructive) { confirmingLeave = true }
                .disabled(controlsBusy)
        }
    }

    private var pairingCard: some View {
        Card {
            if showingPairing {
                Button("返回设备列表", systemImage: "chevron.left") {
                    stopPairing()
                    showingPairing = false
                }
                .buttonStyle(.borderless)
            } else if config == nil {
                Picker("配对方式", selection: Binding(get: { mode }, set: {
                    guard mode != $0 else { return }
                    stopPairing()
                    mode = $0
                })) {
                    ForEach(PairMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            if mode == .host { hostContent } else { joinContent }
            if working {
                ProgressView().controlSize(.small).accessibilityLabel("正在处理配对")
            }
        }
    }

    @ViewBuilder private var hostContent: some View {
        if let invitation {
            Text("在另一台设备输入这组配对码。").font(.callout).themeForeground(.secondary)
            HStack(spacing: 12) {
                Text(PairingCode.grouped(invitation.slot.code)).font(.system(size: 32, weight: .semibold, design: .monospaced))
                    .themeForeground().textSelection(.enabled)
                Button(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(invitation.slot.code, forType: .string)
                }
            }
            countdown
            if let verificationCode {
                securityCode(verificationCode)
                Button("安全码一致，完成配对", action: finishHosting)
                    .buttonStyle(.borderedProminent).disabled(working)
            } else if errorMessage == nil {
                Text("等待另一台设备输入配对码…").font(.callout).themeForeground(.secondary)
            }
            HStack {
                Button("重新生成", action: beginHosting).disabled(working)
                Button("取消", action: cancelPairing).disabled(working)
            }
        } else {
            Text("创建配对码，在另一台设备输入后核对安全码。").font(.callout).themeForeground(.secondary)
            Button("生成配对码", action: beginHosting).buttonStyle(.borderedProminent).disabled(working)
        }
    }

    @ViewBuilder private var joinContent: some View {
        if joiner == nil {
            Text("输入另一台设备显示的 6 位配对码。").font(.callout).themeForeground(.secondary)
            HStack {
                TextField("000 000", text: $codeInput)
                    .font(.system(size: 20, design: .monospaced))
                    .onSubmit(beginJoining)
                Button("继续", action: beginJoining).buttonStyle(.borderedProminent)
                    .disabled(working || PairingCode.normalize(codeInput) == nil)
            }
        } else {
            if let verificationCode { securityCode(verificationCode) }
            if pendingJoin == nil {
                countdown
                if errorMessage == nil { Text("等待发起设备确认安全码…").font(.callout).themeForeground(.secondary) }
            } else {
                Button("安全码一致，加入空间", action: finishJoining).buttonStyle(.borderedProminent)
            }
            Button(errorMessage == nil ? "取消" : "重新输入", action: cancelPairing)
        }
    }

    private func securityCode(_ code: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("安全码 " + PairingCode.grouped(code))
                .font(.system(size: 21, weight: .semibold, design: .monospaced))
                .themeForeground().textSelection(.enabled)
            Text("请核对两台设备显示的安全码。").font(.callout).themeForeground(.secondary)
        }
    }

    @ViewBuilder private var countdown: some View {
        if let expiry {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let seconds = max(0, Int(ceil(expiry.timeIntervalSince(context.date))))
                Text(seconds > 0 ? "剩余 \(seconds / 60):\(String(format: "%02d", seconds % 60))" : "配对码已过期")
                    .font(.caption.monospacedDigit()).themeForeground(.secondary)
            }
        }
    }

    private func saveDeviceName() {
        guard !controlsBusy else { return }
        store.setSyncDeviceName(deviceName)
        deviceName = store.syncDeviceName
    }

    // Pairing operations are tied to this window and to the current invitation.
    private func runPairing(_ action: @escaping @MainActor () async throws -> Void) {
        let id = UUID()
        operationID = id
        task?.cancel()
        errorMessage = nil
        working = true
        task = Task { @MainActor in
            do { try await action() }
            catch {
                if !Task.isCancelled, operationID == id { errorMessage = Self.describe(error) }
            }
            if operationID == id { working = false; task = nil }
        }
    }

    private func beginHosting() {
        guard !working else { return }
        stopPairing()
        runPairing {
            let url = try serviceURL()
            let configuration = try await ensureHostConfiguration(baseURL: url)
            try Task.checkCancellation()
            config = configuration
            showingPairing = true
            let keys = try SyncKeys(masterKey: configuration.masterKey, spaceID: configuration.spaceID)
            let host = PairingInitiator(transport: try PairingService(baseURL: url), spaceID: configuration.spaceID,
                                        token: keys.authToken, masterKey: configuration.masterKey)
            let candidate = try await host.start()
            try Task.checkCancellation()
            initiator = host
            invitation = candidate
            working = false
            while Date() < candidate.slot.expiresAt {
                let state = try await host.poll(candidate)
                try Task.checkCancellation()
                switch state {
                case .waiting: try await Task.sleep(for: .seconds(2))
                case .needsApproval(let code), .sealed(let code):
                    verificationCode = code
                    return
                }
            }
            throw PairingError.expired
        }
    }

    private func beginJoining() {
        guard !working, let code = PairingCode.normalize(codeInput) else { return }
        stopPairing(keepInput: true)
        runPairing {
            let url = try serviceURL()
            let peer = try await PairingJoiner.begin(transport: try PairingService(baseURL: url), code: code)
            try Task.checkCancellation()
            joiner = peer
            verificationCode = peer.verificationCode
            working = false
            while Date() < peer.lookup.expiresAt {
                let state = try await peer.poll()
                try Task.checkCancellation()
                switch state {
                case .waiting: try await Task.sleep(for: .seconds(2))
                case .joined(let spaceID, let masterKey, _):
                    pendingJoin = SyncConfiguration(spaceID: spaceID, deviceID: SyncKeys.randomIdentifier(),
                                                    masterKey: masterKey, baseURL: url.absoluteString)
                    return
                }
            }
            throw PairingError.expired
        }
    }

    private func finishHosting() {
        guard !working, let initiator, let invitation, let verificationCode else { return }
        runPairing {
            try await initiator.approve(invitation, matching: verificationCode)
            try Task.checkCancellation()
            stopPairing()
            showingPairing = false
            store.pairingFinished()
        }
    }

    private func finishJoining() {
        guard let pendingJoin else { return }
        guard SyncConfigurationStore.save(pendingJoin) else {
            errorMessage = "无法把同步密钥写入钥匙串"
            return
        }
        UserDefaults.standard.set(true, forKey: SyncPreferenceSync.adoptKey)
        config = pendingJoin
        stopPairing()
        showingPairing = false
        store.pairingFinished()
    }

    private func leaveSpace() {
        guard !controlsBusy else { return }
        Task { @MainActor in
            await store.unpair()
            config = configurationLoader()
            stopPairing()
            showingPairing = false
            mode = .host
        }
    }

    private func cancelPairing() {
        stopPairing()
        showingPairing = false
    }

    private func stopPairing(keepInput: Bool = false) {
        operationID = nil
        task?.cancel()
        task = nil
        working = false
        invitation = nil
        initiator = nil
        joiner = nil
        pendingJoin = nil
        verificationCode = nil
        copied = false
        errorMessage = nil
        if !keepInput { codeInput = "" }
    }

    private func serviceURL() throws -> URL {
        guard let url = URL(string: SyncConfigurationStore.baseURL), url.scheme != nil else {
            throw PairingError.notConfigured
        }
        return url
    }

    private func ensureHostConfiguration(baseURL: URL) async throws -> SyncConfiguration {
        if let config = SyncConfigurationStore.load() { return config }
        let spaceID = SyncKeys.randomIdentifier()
        let masterKey = SyncKeys.randomMasterKey()
        let keys = try SyncKeys(masterKey: masterKey, spaceID: spaceID)
        let service = try SyncService(baseURL: baseURL)
        _ = try await service.createSpace(spaceID: spaceID, token: keys.authToken, authHash: keys.authHash)
        try Task.checkCancellation()
        let configuration = SyncConfiguration(spaceID: spaceID, deviceID: SyncConfigurationStore.deviceID(),
                                              masterKey: masterKey, baseURL: baseURL.absoluteString)
        guard SyncConfigurationStore.save(configuration) else { throw PairingError.cryptoFailed }
        UserDefaults.standard.set(true, forKey: SyncPreferenceSync.adoptKey)
        return configuration
    }

    private static func describe(_ error: Error) -> String {
        switch error as? PairingError {
        case .notConfigured: return "同步服务地址无效"
        case .unauthorized: return "配对凭证已失效，请重新生成配对码"
        case .notFound, .expired: return "配对码不存在或已过期，请重新生成"
        case .invalidCode: return "请输入 6 位数字配对码"
        case .invalidResponse: return "同步服务返回了无法识别的配对状态"
        case .transport: return "无法连接同步服务，请检查网络后重试"
        case .cryptoFailed: return "安全码或密钥校验失败，请重新配对"
        case .rejected("rate_limited"): return "操作太频繁，请稍后重试"
        case .rejected("pair_attempts_exceeded"): return "尝试次数过多，请重新生成配对码"
        case .rejected("pair_slot_already_paired"), .rejected("pair_slot_already_sealed"): return "这个配对码已使用，请重新生成"
        default: return "配对未完成，请重试"
        }
    }
}
