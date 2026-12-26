import SwiftUI

/// 别的 App「用其他应用打开 → Keep」递来的文件（12-04 寻定甲）：先传进 给CC师读/，
/// 再跳到 CC师 会话列表，点哪个会话就带进那个会话的输入框（同「+」→ 文件）。
/// 系统先把文件拷进本 App 的 Documents/Inbox，读完就删。
@MainActor
final class IncomingFiles: ObservableObject {
    static let shared = IncomingFiles()
    @Published private(set) var paths: [String] = []   // 已存进 给CC师读/、还没挑会话的
    @Published private(set) var uploading = 0
    @Published var err = ""
    /// 书（epub/mobi/azw3/fb2）不进 CC师，直接跳书架上新、自动验书（12-21 寻）；书架页打开时拿走
    @Published private(set) var books: [(name: String, data: Data)] = []
    static let bookExts: Set<String> = ["epub", "mobi", "azw3", "fb2"]
    func takeBooks() -> [(name: String, data: Data)] { let b = books; books = []; return b }

    func receive(_ url: URL) {
        guard url.isFileURL else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if scoped { url.stopAccessingSecurityScopedResource() }
        if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
        let name = url.lastPathComponent
        if Self.bookExts.contains(url.pathExtension.lowercased()), !UIDevice.isPad {   // iPad 没有书架（只开 CC师），照旧给 CC师
            guard let data else { err = "\(name) 读不出来"; return }
            books.append((name, data))
            NotificationCenter.default.post(name: .keepOpenBooks, object: nil)
            return
        }
        NotificationCenter.default.post(name: .keepOpenCCShi, object: "")
        guard let data else { err = "\(name) 读不出来"; return }
        uploading += 1
        Task {
            if let p = await CCShiAPI.fsUpload(name: name, data: data) {
                paths.append(p)
                NotificationCenter.default.post(name: .keepOpenCCShi, object: "")   // 冷启动时头一声可能没人听，传完再叫一声
            }
            else { err = "\(name) 没传上去" }
            uploading -= 1
        }
    }

    /// 会话页打开时拿走（带进输入框）
    func take() -> [String] { let p = paths; paths = []; err = ""; return p }
    func dismiss() { paths = []; err = "" }
}

/// 收到文件的提示（12-04 寻挑 D）：会话列表页底浮起一颗白胶囊——文件名＋ ×，列表本身不动
struct IncomingBanner: View {
    @ObservedObject var inc = IncomingFiles.shared
    var body: some View {
        if !inc.paths.isEmpty || inc.uploading > 0 || !inc.err.isEmpty {
            HStack(spacing: 7) {
                if inc.uploading > 0 && inc.paths.isEmpty { ProgressView().scaleEffect(0.6).frame(width: 15, height: 15) }
                else { Image("tool-scroll").renderingMode(.template).resizable().frame(width: 15, height: 15).foregroundColor(Theme.accent) }
                if !inc.paths.isEmpty {
                    Text(inc.paths.map { ($0 as NSString).lastPathComponent }.joined(separator: "、"))
                        .font(Theme.round(12.5, weight: .medium)).foregroundColor(Theme.text).lineLimit(1).truncationMode(.middle)
                }
                if !inc.err.isEmpty || inc.uploading > 0 {   // 平常只露文件名（12-04 寻：「点一个会话带过去」多余）；名字长就中间省略
                    Text(!inc.err.isEmpty ? inc.err : "loading…")
                        .font(Theme.round(12.5)).foregroundColor(inc.err.isEmpty ? Theme.muted : Theme.knockText).lineLimit(1).fixedSize()
                }
                if inc.uploading == 0 {
                    Button { withAnimation(.easeOut(duration: 0.2)) { inc.dismiss() } } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundColor(Theme.muted).frame(width: 20, height: 20)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.leading, 13).padding(.trailing, 7).frame(height: 38)
            .background(Capsule().fill(Theme.card)
                .shadow(color: Color.black.opacity(0.05), radius: 3, y: 1)
                .shadow(color: Color.black.opacity(0.10), radius: 11, y: 6))
            .padding(.horizontal, 48)   // 名字再长也不顶格，留成一颗小胶囊（寻 12-04）
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

extension IncomingFiles {
    /// 截图班 ccshiincoming：列表顶上挂一条假的
    func previewFill() { if paths.isEmpty { paths = ["给CC师读/大数据审计2026小组作业要求与评分细则（第二版）.docx"] } }   // 长名字：看中间省略和不顶格
}
