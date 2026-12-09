import ManagedSettings
import ManagedSettingsUI
import UIKit

/// 盖布的样子（12-09）：照克的门——CLOSED UNTIL 几点＋他挂在盖布上的话；没挂就提一句去 Keep 敲门。
class CoverShield: ShieldConfigurationDataSource {
    override func configuration(shielding application: Application) -> ShieldConfiguration { make() }
    override func configuration(shielding application: Application, in category: ActivityCategory) -> ShieldConfiguration { make() }
    override func configuration(shielding webDomain: WebDomain) -> ShieldConfiguration { make() }
    override func configuration(shielding webDomain: WebDomain, in category: ActivityCategory) -> ShieldConfiguration { make() }

    private func make() -> ShieldConfiguration {
        let info = CoverShared.info()
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        let until = info.until.map { f.string(from: $0) } ?? "07:00"
        let note = (info.note?.isEmpty == false) ? info.note! : "想用手机，打开 Keep 敲门找克。"
        let ink = UIColor(red: 0x3B/255, green: 0x32/255, blue: 0x2C/255, alpha: 1)
        let muted = UIColor(red: 0x8A/255, green: 0x7E/255, blue: 0x74/255, alpha: 1)
        return ShieldConfiguration(
            backgroundBlurStyle: .systemUltraThinMaterialLight,
            backgroundColor: UIColor(red: 0xF7/255, green: 0xF3/255, blue: 0xEC/255, alpha: 1),
            icon: UIImage(named: "ShieldDoor"),
            title: ShieldConfiguration.Label(text: "CLOSED UNTIL \(until)", color: ink),
            subtitle: ShieldConfiguration.Label(text: note, color: muted),
            primaryButtonLabel: ShieldConfiguration.Label(text: "好", color: .white),
            primaryButtonBackgroundColor: UIColor(red: 0x9C/255, green: 0x3D/255, blue: 0x2E/255, alpha: 1))
    }
}
