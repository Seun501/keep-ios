import Foundation

/// 预览模式（打包机模拟器截图用）：KEEP_PREVIEW=1 → 不登录、不联网，正史用包里的假对话（我编的文字，不碰克的正文）。
/// KEEP_SCREEN=chat|drawer|board 决定截哪一页。
enum Preview {
    static var on: Bool { ProcessInfo.processInfo.environment["KEEP_PREVIEW"] == "1" }
    static var screen: String { ProcessInfo.processInfo.environment["KEEP_SCREEN"] ?? "chat" }
    static func json(_ name: String) -> Data? {
        guard let u = Bundle.main.url(forResource: name, withExtension: "json") else { return nil }
        return try? Data(contentsOf: u)
    }
}

#if canImport(UIKit)
import UIKit
import SwiftUI

/// 截图班录动画的量尺（12-09，只在 *motion 预览页起）：每一帧记输入框在屏上「正画着」的位置（逐层取 presentation，
/// 不是动画终点）和键盘起落通知，22 秒后写进 App 的 Documents/motion.txt，打包机取回来给我看曲线单不单调。
@MainActor
final class MotionProbe: NSObject {
    static let shared = MotionProbe()
    private var link: CADisplayLink?
    private var t0: CFTimeInterval = 0
    private var rows: [String] = []
    private var lastY: CGFloat = -1

    weak var anchor: UIView?   // 输入卡背景里的锚点（ProbeAnchor）；SwiftUI 输入框底下不一定是 UITextView，直接盯它
    func start() {
        guard link == nil else { return }
        t0 = CACurrentMediaTime()
        for (n, name) in [(UIResponder.keyboardWillShowNotification, "kb-will-show"), (UIResponder.keyboardDidShowNotification, "kb-did-show"),
                          (UIResponder.keyboardWillHideNotification, "kb-will-hide"), (UIResponder.keyboardDidHideNotification, "kb-did-hide")] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] note in
                let f = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
                let d = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? -1
                Task { @MainActor in self?.mark(String(format: "%@ endY=%.0f h=%.0f dur=%.2f", name, f.minY, f.height, d)) }
            }
        }
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        DispatchQueue.main.asyncAfter(deadline: .now() + 22) { [weak self] in self?.dump() }
    }
    func mark(_ s: String) { rows.append(String(format: "%.3f # ", CACurrentMediaTime() - t0) + s) }

    private var lastTick: CFTimeInterval = 0
    @objc private func tick(_ l: CADisplayLink) {
        if lastTick > 0, l.timestamp - lastTick > 0.034 { rows.append(String(format: "%.3f gap=%.0fms", CACurrentMediaTime() - t0, (l.timestamp - lastTick) * 1000)) }   // 掉帧：主线程被卡住
        lastTick = l.timestamp
        let tv = anchor
        guard let tv else { return }
        var y: CGFloat = 0
        var l: CALayer? = tv.layer
        while let x = l {   // 逐层加 presentation 的位置（父层在动时也算进去），减去父层 bounds 原点（滚动偏移）
            y += (x.presentation() ?? x).frame.minY
            if let s = x.superlayer { y -= (s.presentation() ?? s).bounds.minY }
            l = x.superlayer
        }
        if abs(y - lastY) >= 0.5 { rows.append(String(format: "%.3f y=%.1f", CACurrentMediaTime() - t0, y)); lastY = y }
    }
    /// 输入框：可编辑的 UITextView／UITextField 里最靠下的那个
    static func input(in v: UIView) -> UIView? {
        var best: UIView?
        var bestY = -CGFloat.infinity
        func walk(_ x: UIView) {
            let ok = (x as? UITextView)?.isEditable == true || x is UITextField
            if ok { let y = x.convert(x.bounds, to: nil).maxY; if y > bestY { bestY = y; best = x } }
            x.subviews.forEach(walk)
        }
        walk(v)
        return best
    }
    private func dump() {
        link?.invalidate(); link = nil
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("motion.txt")
        try? rows.joined(separator: "\n").write(to: u, atomically: true, encoding: .utf8)
        NSLog("[motion] wrote %d rows", rows.count)
    }
}

/// 量尺锚点：挂在输入卡背景里，只在预览模式出现
struct ProbeAnchor: UIViewRepresentable {
    var screen: String   // 只认自己那页（CC师 页压在克那页上，两张输入卡都挂着锚点）
    func makeUIView(context: Context) -> UIView {
        let v = UIView(); v.isUserInteractionEnabled = false
        if Preview.screen == screen { MotionProbe.shared.anchor = v }
        return v
    }
    func updateUIView(_ v: UIView, context: Context) {}
}
#endif
