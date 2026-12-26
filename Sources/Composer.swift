import SwiftUI
import UIKit

/// 主页输入框：UITextView 自己管（照网页 #input：字同她的气泡 Lora→宋体 18、line-height 1.5、min-height 1.6em、max-height 160）。
/// 行距、光标色、占位、随字增高都在手里——SwiftUI 的 TextField 调不了行距（寻验 41：行间距太近）。
struct Composer: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var placeholder = "Chat with…"       // 克在问时换成「自己说…」
    var onBigPaste: ((String) -> Void)? = nil   // CC师 页：一次粘进过 10 行或 500 字，收成一张「粘贴 · N 行」卡、不进输入框（12-25 寻）
    static let size: CGFloat = 18
    static let minH: CGFloat = 28.8      // 1.6em
    static let maxH: CGFloat = 160
    static var attrs: [NSAttributedString.Key: Any] {
        let f = Theme.uiUser(size)
        let p = NSMutableParagraphStyle()
        p.lineSpacing = max(0, size * 1.5 - max(f.lineHeight, Theme.uiUserCJK(size).lineHeight))
        return [.font: f, .foregroundColor: Theme.uiText, .paragraphStyle: p]
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView(usingTextLayoutManager: false)
        tv.backgroundColor = .clear
        // 右边留 10 给滚动条（寻验 136：字长起来出滚动条时压在字上）；条本身贴右缘
        tv.textContainerInset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 10); tv.textContainer.lineFragmentPadding = 0
        tv.verticalScrollIndicatorInsets = .zero
        tv.showsHorizontalScrollIndicator = false
        tv.typingAttributes = Self.attrs
        tv.font = Theme.uiUser(Self.size); tv.textColor = Theme.uiText
        tv.tintColor = Theme.uiScrollTint.withAlphaComponent(0.85)  // 光标赤陶，比滚动条实（寻验 43：40% 太虚；09-04：65% 还虚，再实一点）
        tv.isScrollEnabled = false
        tv.keyboardDismissMode = .interactive
        tv.delegate = context.coordinator
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let ph = UILabel()
        ph.text = placeholder; ph.font = UIDevice.current.userInterfaceIdiom == .pad ? Theme.uiUser(Self.size) : UIFont.systemFont(ofSize: Self.size)   // 占位照原样系统字（寻验 43；09-13 定：占位符不走 Cascadia）；iPad 系统字被「粗体文本」加粗，改同正文那套（11-24 寻嫌粗）
        ph.textColor = UIColor(red: 0x7E/255, green: 0x7D/255, blue: 0x77/255, alpha: 1)
        ph.tag = 9; ph.sizeToFit(); ph.frame.origin = .zero
        tv.addSubview(ph)
        context.coordinator.placeholder = ph
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        context.coordinator.parent = self
        if tv.text != text {
            tv.attributedText = NSAttributedString(string: text, attributes: Self.attrs)
            tv.typingAttributes = Self.attrs
        }
        if let ph = context.coordinator.placeholder, ph.text != placeholder { ph.text = placeholder; ph.sizeToFit() }
        context.coordinator.placeholder?.isHidden = !text.isEmpty
        if focused != tv.isFirstResponder {
            DispatchQueue.main.async { if focused { tv.becomeFirstResponder() } else { tv.resignFirstResponder() } }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView tv: UITextView, context: Context) -> CGSize? {
        let w = proposal.width ?? (UIScreen.main.bounds.width - 52)
        let h = tv.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height
        let clamped = min(Self.maxH, max(Self.minH, h))
        tv.isScrollEnabled = h > Self.maxH
        return CGSize(width: w, height: clamped)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: Composer
        weak var placeholder: UILabel?
        init(_ p: Composer) { parent = p }
        func textViewDidChange(_ tv: UITextView) {
            tv.typingAttributes = Composer.attrs
            placeholder?.isHidden = !tv.text.isEmpty
            if parent.text != tv.text { parent.text = tv.text }
        }
        func textView(_ tv: UITextView, shouldChangeTextIn range: NSRange, replacementText t: String) -> Bool {
            guard let f = parent.onBigPaste, t.count > 500 || t.filter({ $0 == "\n" }).count >= 10 else { return true }   // 键盘一次只进几个字，这么大一块只会是粘贴
            f(t); return false
        }
        func textViewDidBeginEditing(_ tv: UITextView) { if !parent.focused { parent.focused = true } }
        func textViewDidEndEditing(_ tv: UITextView) { if parent.focused { parent.focused = false } }
        /// 滚动条染赤陶 40%（同消息流那根；指示条是私有子视图、滚一下重建一次，每次都补染）
        func scrollViewDidScroll(_ sv: UIScrollView) { ScrollObserver.Coordinator.tintIndicator(sv) }
    }
}

/// 单行输入（留言板回复等）：纯 UITextField——iOS 26 的 SwiftUI TextField 自带一圈玻璃发白晕，寻验 43 那圈「阴影边」就是它
struct PlainField: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var placeholder = ""
    var font = Theme.uiSys(15)
    var align: NSTextAlignment = .natural          // 拨盘打字要居中（寻验 09-04）
    var returnKey: UIReturnKeyType = .send
    var keyboard: UIKeyboardType = .default
    var textColor: UIColor = Theme.uiText          // 定色纸上的输入行传定色墨（锁信口令，夜间模式）
    var selectAllOnFocus = false                   // 搜索框（寻 09-15）：搜过再点进来＝旧词整个选中，直接打新词；点字尾空白处就取消选中接着打
    var secure = false                             // 口令页（09-15）：打点不显字
    var placeholderFont: UIFont? = nil             // 口令页：占位符同正文字体（默认仍是系统字，寻 09-13）
    var onSubmit: () -> Void = {}
    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField()
        tf.font = font; tf.textColor = textColor
        tf.backgroundColor = .clear; tf.borderStyle = .none
        tf.textAlignment = align; tf.keyboardType = keyboard
        tf.isSecureTextEntry = secure
        if secure { tf.textContentType = .password }
        tf.tintColor = Theme.uiScrollTint.withAlphaComponent(0.85)
        // 占位符维持系统字，不走 Cascadia（寻 09-13）
        tf.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: UIColor(red: 0x7E/255, green: 0x7D/255, blue: 0x77/255, alpha: 1), .font: placeholderFont ?? UIFont.systemFont(ofSize: font.pointSize)])
        tf.returnKeyType = returnKey
        tf.delegate = context.coordinator
        tf.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        tf.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return tf
    }
    func updateUIView(_ tf: UITextField, context: Context) {
        context.coordinator.parent = self
        if tf.text != text { tf.text = text }
        if focused != tf.isFirstResponder {
            DispatchQueue.main.async { if focused { tf.becomeFirstResponder() } else { tf.resignFirstResponder() } }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: PlainField
        init(_ p: PlainField) { parent = p }
        @objc func changed(_ tf: UITextField) { if parent.text != tf.text ?? "" { parent.text = tf.text ?? "" } }
        func textFieldDidBeginEditing(_ tf: UITextField) {
            if !parent.focused { parent.focused = true }
            if parent.selectAllOnFocus, !(tf.text ?? "").isEmpty {
                // 系统把光标落到点的位置是在这之后，所以下一拍再选（用 range 不用 selectAll(nil)：后者会弹复制菜单）
                DispatchQueue.main.async { tf.selectedTextRange = tf.textRange(from: tf.beginningOfDocument, to: tf.endOfDocument) }
            }
        }
        func textFieldDidEndEditing(_ tf: UITextField) { if parent.focused { parent.focused = false } }
        func textFieldShouldReturn(_ tf: UITextField) -> Bool { parent.onSubmit(); return false }
    }
}
