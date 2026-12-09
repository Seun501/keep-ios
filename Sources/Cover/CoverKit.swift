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

/// 抽屉「盖布」页：交给克管手机前的两步——授权、选出不盖的 Keep；之后只显示每晚几点到几点。
struct CoverScreen: View {
    var onBack: () -> Void
    @State private var authorized = Preview.on ? Preview.screen == "coverdone" : CoverKit.authorized
    @State private var picked = Preview.on ? Preview.screen == "coverdone" : CoverKit.keepPicked
    @State private var picking = false
    @State private var selection = CoverShared.selection() ?? FamilyActivitySelection()
    @State private var hours: String = Preview.on ? "21:30-07:00" : (UserDefaults.standard.string(forKey: "cover.hoursShown") ?? "")

    var body: some View {
        ZStack {
            Theme.boardBg.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Button { onBack() } label: { BackChevron() }.buttonStyle(.plain).padding(.leading, -8)
                    Text("盖布").font(Theme.round(14)).foregroundColor(Theme.muted)
                    Spacer()
                }
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 18)

                VStack(alignment: .leading, spacing: 6) {
                    Text(hours.isEmpty ? "每晚" : "每晚 " + hours.replacingOccurrences(of: "-", with: " – "))
                        .font(.custom("Georgia", size: 26)).fontWeight(.light).foregroundColor(Theme.text)
                    Text("到点手机上的 App 盖住，Keep 里是一扇门。想用手机就敲门跟克说，他给你开一段。手表照常聊天。")
                        .font(Theme.round(13)).lineSpacing(4).foregroundColor(Theme.muted)
                }
                .padding(.horizontal, 22).padding(.bottom, 26)

                step(1, "交给克管", done: authorized, button: "允许") {
                    Task { authorized = await CoverKit.requestAuth() }
                }
                step(2, "选出 Keep（只勾 Keep，它不盖）", done: picked, button: picked ? "改" : "选", enabled: authorized) {
                    picking = true
                }
                Spacer()
            }
        }
        .familyActivityPicker(isPresented: $picking, selection: $selection)
        .onChange(of: selection) { s in
            CoverShared.saveSelection(s)
            picked = !s.applicationTokens.isEmpty
        }
    }

    private func step(_ n: Int, _ title: String, done: Bool, button: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(done ? "✓" : "\(n)").font(Theme.round(13, weight: .medium)).foregroundColor(done ? .white : Theme.accent)
                .frame(width: 26, height: 26)
                .background(done ? Theme.accent : Theme.bg, in: Circle())
            Text(title).font(Theme.round(14)).foregroundColor(enabled ? Theme.text : Theme.muted)
            Spacer()
            if !done || n == 2 {
                Button(action: action) {
                    Text(button).font(Theme.round(12, weight: .medium)).foregroundColor(.white)
                        .padding(.horizontal, 14).frame(height: 28)
                        .background(enabled ? Theme.accent : Theme.muted.opacity(0.5), in: Capsule())
                }.buttonStyle(.plain).disabled(!enabled)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 16).padding(.bottom, 10)
    }
}
