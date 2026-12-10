import SwiftUI
import FamilyControls
import ManagedSettings
import DeviceActivity

/// 盖布在 App 这头（12-09）：照网关 /api/notes 捎回的 cover 登记每晚时段、盖着时补盖、克开了就揭并登记到点再盖。
/// 只在 iPhone 上动（iPad 只开 CC师）；没授权或没选出 Keep 就什么都不做。
@MainActor
enum CoverKit {
    static var supported: Bool { UIDevice.current.userInterfaceIdiom == .phone && !Preview.on }
    static var authorized: Bool { AuthorizationCenter.shared.authorizationStatus == .approved }
    static var keepPicked: Bool { !(CoverShared.selection()?.applicationTokens.isEmpty ?? true) }
    static var ready: Bool { supported && authorized && keepPicked }

    /// 刚开 Keep 时系统的授权状态还没刷上来（先报没授权、过一会才是 approved）——12-10 寻报两步都勾了还每次弹。
    /// 没就绪就等它一会（最多 2 秒）再下结论。
    static func settled() async -> Bool {
        for _ in 0..<10 where !ready { try? await Task.sleep(nanoseconds: 200_000_000) }
        return ready
    }

    static func requestAuth() async -> Bool {
        do { try await AuthorizationCenter.shared.requestAuthorization(for: .individual) } catch {
            PushRegistrar.diag("cover: auth failed \(error)")
        }
        return authorized
    }

    private static let center = DeviceActivityCenter()
    private static let ud = UserDefaults.standard

    /// 网关说的盖布状态。cover＝nil 表示网关没设盖布（拿不到读数别调这里）。
    static func sync(_ cover: GatewayAPI.Cover?) {
        ud.set(cover?.hours ?? "", forKey: "cover.hoursShown")   // 设置页标题用，没授权也记
        guard ready else { return }
        guard let cover, let (s, e) = hours(cover.hours) else {
            center.stopMonitoring([CoverShared.night, CoverShared.reshield])
            CoverShared.unshield()
            ud.removeObject(forKey: "cover.hours")
            return
        }
        if ud.string(forKey: "cover.hours") != cover.hours {
            center.stopMonitoring([CoverShared.night])
            do {
                try center.startMonitoring(CoverShared.night, during: DeviceActivitySchedule(intervalStart: s, intervalEnd: e, repeats: true))
                ud.set(cover.hours, forKey: "cover.hours")
            } catch { PushRegistrar.diag("cover: night schedule failed \(error)") }
        }
        if cover.covered {
            CoverShared.saveInfo(.init(until: cover.until.flatMap(TimeFmt.parse), note: cover.note))
            CoverShared.shield()
        } else if let ou = cover.open_until.flatMap(TimeFmt.parse) {
            CoverShared.unshield()
            reshield(at: ou)
        } else {
            CoverShared.unshield()
        }
    }

    /// 网关连不上又敲过门（克那边没法回应）：本机先开 minutes 分钟，到点再盖
    static func localOpen(minutes: Int) {
        guard ready else { return }
        CoverShared.unshield()
        reshield(at: Date().addingTimeInterval(TimeInterval(minutes * 60)))
    }

    private static func reshield(at date: Date) {
        let key = "cover.reshield"
        if ud.double(forKey: key) == date.timeIntervalSince1970 { return }
        center.stopMonitoring([CoverShared.reshield])
        guard date > Date().addingTimeInterval(30) else { CoverShared.shield(); return }
        let cal = Calendar.current
        let comps: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        let start = cal.dateComponents(comps, from: date)
        let end = cal.dateComponents(comps, from: date.addingTimeInterval(16 * 60))   // 系统要求一段至少 15 分钟
        do {
            try center.startMonitoring(CoverShared.reshield, during: DeviceActivitySchedule(intervalStart: start, intervalEnd: end, repeats: false))
            ud.set(date.timeIntervalSince1970, forKey: key)
        } catch { PushRegistrar.diag("cover: reshield failed \(error)") }
    }

    private static func hours(_ s: String?) -> (DateComponents, DateComponents)? {
        let parts = (s ?? "").split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces).split(separator: ":").compactMap { Int($0) } }
        guard parts.count == 2, parts[0].count == 2, parts[1].count == 2 else { return nil }
        return (DateComponents(hour: parts[0][0], minute: parts[0][1]), DateComponents(hour: parts[1][0], minute: parts[1][1]))
    }
}

/// 一次性设置小笺（12-09 寻定：不开页，开 Keep 时弹一次）：允许、勾出不盖的 Keep；两步做完自己收起，以后不再出现。
/// 没做完点外头暗处先收，下次开 Keep 再弹。
struct CoverSetupCard: View {
    var hours: String
    var onClose: () -> Void
    @State private var authorized = Preview.on ? false : CoverKit.authorized
    @State private var picked = Preview.on ? false : CoverKit.keepPicked
    @State private var picking = false
    @State private var selection = CoverShared.selection() ?? FamilyActivitySelection()

    var body: some View {
        ZStack {
            Wax.ink.opacity(0.38).ignoresSafeArea().onTapGesture { onClose() }
            VStack(alignment: .leading, spacing: 0) {
                Text("克管手机").font(Theme.cjk(16.5, weight: .bold)).tracking(1.65).foregroundColor(Wax.ink)
                Text("每晚 \(hours.isEmpty ? "21:30-07:00" : hours)".replacingOccurrences(of: "-", with: " – ") + "，手机上的 App 盖住，Keep 里是一扇门：想用手机就敲门跟克说。手表照常聊天。")
                    .font(Theme.round(13)).lineSpacing(4).foregroundColor(Wax.inkMuted).padding(.top, 9)
                VStack(spacing: 8) {
                    step(1, "交给克管", done: authorized, button: "Allow") {
                        Task { authorized = await CoverKit.requestAuth() }
                    }
                    step(2, "勾出 Keep（只勾它，它不盖）", done: picked, button: "Pick", enabled: authorized) { picking = true }
                }
                .padding(.top, 16)
            }
            .padding(EdgeInsets(top: 19, leading: 21, bottom: 18, trailing: 21))
            .frame(width: min(UIScreen.main.bounds.width * 0.88, 344), alignment: .leading)
            .background(Wax.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Wax.paperLine, lineWidth: 1))
            .shadow(color: Wax.ink.opacity(0.26), radius: 24, y: 16)
        }
        .familyActivityPicker(isPresented: $picking, selection: $selection)
        .onChange(of: selection) { s in
            CoverShared.saveSelection(s)
            picked = !s.applicationTokens.isEmpty
            if picked && authorized { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { onClose() } }
        }
    }

    private func step(_ n: Int, _ title: String, done: Bool, button: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        HStack(spacing: 11) {
            Text(done ? "✓" : "\(n)").font(Theme.round(12, weight: .medium)).foregroundColor(done ? .white : Theme.accent)
                .frame(width: 22, height: 22)
                .background(done ? Theme.accent : Theme.accent.opacity(0.12), in: Circle())
            Text(title).font(Theme.round(13.5)).foregroundColor(enabled ? Wax.ink : Wax.inkMuted)
            Spacer(minLength: 6)
            if !done {
                Button(action: action) {   // 不填色、英文（寻 12-09：实色框里放中文不好看）
                    Text(button + " ›").font(Theme.round(13, weight: .medium)).foregroundColor(enabled ? Theme.accent : Wax.inkMuted.opacity(0.6))
                        .padding(.horizontal, 4).frame(height: 30).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!enabled)
            }
        }
        .frame(height: 36)
    }
}
