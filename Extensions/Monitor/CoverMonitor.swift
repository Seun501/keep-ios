import DeviceActivity
import ManagedSettings

/// 到点盖／揭（盖布，12-09）：每晚时段开始盖、结束揭；克开的那段到点（reshield 开始）再盖。
/// 这里不联网——时段由 App 照网关登记，克开门时 App 在前台揭掉并登记 reshield。
class CoverMonitor: DeviceActivityMonitor {
    override func intervalDidStart(for activity: DeviceActivityName) {
        super.intervalDidStart(for: activity)
        if activity == CoverShared.night || activity == CoverShared.reshield { CoverShared.shield() }
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        if activity == CoverShared.night { CoverShared.unshield() }
    }
}
