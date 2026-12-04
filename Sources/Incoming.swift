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

    func receive(_ url: URL) {
        guard url.isFileURL else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if scoped { url.stopAccessingSecurityScopedResource() }
        if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
        let name = url.lastPathComponent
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

/// 会话列表顶上那条：收到了什么、点一个会话带过去（12-04 寻：样子同输入框里的文件卡——白卡、陶土线条图标、小字）
struct IncomingBanner: View {
    @ObservedObject var inc = IncomingFiles.shared
    var body: some View {
        if !inc.paths.isEmpty || inc.uploading > 0 || !inc.err.isEmpty {
            HStack(spacing: 10) {
                ZStack {
                    if inc.uploading > 0 && inc.paths.isEmpty { ProgressView().scaleEffect(0.7) }
                    else { Image("tool-scroll").renderingMode(.template).resizable().frame(width: 18, height: 18).foregroundColor(Theme.accent) }
                }
                .frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 2) {
                    if !inc.paths.isEmpty {
                        Text(inc.paths.map { ($0 as NSString).lastPathComponent }.joined(separator: "、"))
                            .font(Theme.round(12.5, weight: .medium)).foregroundColor(Theme.text).lineLimit(1)
                    }
                    if !inc.err.isEmpty {
                        Text(inc.err).font(Theme.round(10.5)).foregroundColor(Theme.knockText).lineLimit(1)
                    } else {
                        Text(inc.uploading > 0 ? "上传中…" : "已存进 给CC师读 · 点一个会话带过去").font(Theme.round(10.5)).foregroundColor(Theme.muted).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if inc.uploading == 0 {
                    Button { inc.dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundColor(Theme.muted).frame(width: 22, height: 22)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.leading, 14).padding(.trailing, 8).frame(height: 46)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

extension IncomingFiles {
    /// 截图班 ccshiincoming：列表顶上挂一条假的
    func previewFill() { if paths.isEmpty { paths = ["给CC师读/大数据审计小组作业要求.docx"] } }
}
