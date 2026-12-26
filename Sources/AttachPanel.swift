import SwiftUI
import Photos

// MARK: - 「+」面板（11-24 寻定「学小鲸鱼」，克那边和 CC师 页全换）
// 点「+」在输入卡下面展开：上面一排最近的照片（勾一张就进输入框，再点或在输入框里点 × 就撤），下面拍照／相册／文件几个大格。
// 读照片要「照片」权限（第一次打开面板时问；只给了部分照片也行，列的就是那部分）。

/// 相册里最近的照片（只读）
@MainActor
final class RecentPhotos: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    static let shared = RecentPhotos()
    private var observing = false
    /// 相册一变（刚拍的、刚存的）就重读（12-18 寻：原来只在头一回开面板时读一次，刚存的图要点进相册才看得到）
    nonisolated func photoLibraryDidChange(_ change: PHChange) {
        Task { @MainActor in self.refetchSoon() }
    }
    private var pending = false
    private func refetchSoon() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.pending = false; self?.fetch() }
    }
    @Published var assets: [PHAsset] = []
    @Published var status: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    private let cache = PHCachingImageManager()

    func load() {
        if Preview.on { return }
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .authorized, .limited: fetch()
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { s in
                Task { @MainActor in
                    self.status = s
                    if s == .authorized || s == .limited { self.fetch() }
                }
            }
        default: break
        }
    }
    private func fetch() {
        if !observing { observing = true; PHPhotoLibrary.shared().register(self) }
        let o = PHFetchOptions()
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        o.fetchLimit = 60
        var a: [PHAsset] = []
        PHAsset.fetchAssets(with: .image, options: o).enumerateObjects { x, _, _ in a.append(x) }
        assets = a
    }
    func thumb(_ a: PHAsset, _ done: @escaping (UIImage?) -> Void) {
        let o = PHImageRequestOptions()
        o.deliveryMode = .opportunistic; o.resizeMode = .fast; o.isNetworkAccessAllowed = true
        cache.requestImage(for: a, targetSize: CGSize(width: 260, height: 260), contentMode: .aspectFill, options: o) { img, _ in done(img) }
    }
    /// 勾好的一张变成发出去的那份：原样文件（多为 HEIC）解出图，克那边另带原图与 Live 的视频（同选图器那条路）
    func picked(_ a: PHAsset, live: Bool) async -> PhotoPickerBridge.Picked? {
        let o = PHImageRequestOptions()
        o.isNetworkAccessAllowed = true; o.deliveryMode = .highQualityFormat; o.version = .current
        let got: (Data, String)? = await withCheckedContinuation { c in
            PHImageManager.default().requestImageDataAndOrientation(for: a, options: o) { d, uti, _, _ in
                c.resume(returning: d.map { ($0, uti ?? "") })
            }
        }
        guard let (data, uti) = got, let img = UIImage(data: data) else { return nil }
        let ext = uti.contains("heic") ? "heic" : uti.contains("png") ? "png" : "jpg"
        guard live else { return .init(image: img) }
        var video: URL? = nil
        if a.mediaSubtypes.contains(.photoLive), let res = LiveExtract.pick(PHAssetResource.assetResources(for: a)) {
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString).mov")
            let ro = PHAssetResourceRequestOptions(); ro.isNetworkAccessAllowed = true
            let ok: Bool = await withCheckedContinuation { c in
                PHAssetResourceManager.default().writeData(for: res, toFile: out, options: ro) { err in c.resume(returning: err == nil) }
            }
            if ok { video = out }
        }
        return .init(image: img, live: video, orig: (data, ext))
    }
}

extension Animation {
    /// 「+」面板开合、输入框里添图：0.3 秒缓出（11-27 寻：原先的弹簧开面板时输入框先冲过头再回；
    /// 11-28 寻录屏：换成「键盘弹簧」mass 3／stiffness 1000／damping 500 后开合一帧跳到位，闪）
    static let plusPanel = Animation.easeOut(duration: 0.3)
}

/// 输入卡下面的底座（12-09 寻：键盘和面板互换时输入框先冲后落、单开合也生硬）。
/// 输入框离屏底＝键盘与面板取大的（iPad 面板叠在键盘上，两者相加）：键盘开着点「+」，面板先在键盘后面铺好，
/// 键盘落下时底座跟着长到面板高；面板开着点输入框，键盘升上来盖住面板，起完再由页面把面板收掉（keyboardDidShow，不带动画）。
/// 输入框只往一个方向走，不看两边谁先动。面板常驻在底座里、收着时裁成 0 高，单开合是整块从底边滑上滑下。
/// 键盘让位仍交给系统；键盘高＝页面被压矮了多少（见过的最高减现在的），跟键盘同一拍算，所以同一条曲线。
/// （先试过读忽略键盘区的 GeometryReader 底部安全区：截图班量尺实测读数是 0，键盘盖住了输入框。）
struct KeyboardDock<Page: View, Panel: View>: View {
    var open: Bool
    var stack = UIDevice.isPad
    @ViewBuilder var page: () -> Page
    @ViewBuilder var panel: (_ active: Bool) -> Panel
    @State private var panelH: CGFloat = 206          // 照片一排 104＋格子 76＋留白；量到真高就换
    @State private var full: CGFloat = 0              // 键盘收着时的页面高
    @State private var curH: CGFloat = 0
    @State private var kbVisible = false              // keyboardWillShow 到 keyboardDidHide 之间
    @State private var opened = false                 // 开过一次：相册读过了，之后一直 active

    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            let kb = max(0, full - h)   // 只看页高（跟键盘同一拍）；kbVisible 只管什么时候记 full（拿它进公式，键盘起时底座会先瞬间收起、输入框先掉，12-09 量尺）
            let want = open ? panelH : 0
            let dock = stack ? want : max(0, want - kb)
            VStack(spacing: 0) {
                page()
                Color.clear.frame(height: dock)
                    .overlay(alignment: .top) {
                        panel(open || opened)
                            .fixedSize(horizontal: false, vertical: true)
                            .background(GeometryReader { p in
                                Color.clear.onAppear { panelH = p.size.height }.onChange(of: p.size.height) { panelH = $0 }
                            })
                            .allowsHitTesting(open)
                    }
                    .clipped()
            }
            // 推进来的页外层挂着 .transaction { animation = nil }（切页瞬间、寻定），页里的 withAnimation 全被清掉——CC师 页面板开合一帧跳到位就是它（12-09 量尺）。
            // 这里离得更近，只给「面板开合」把曲线补回来；键盘起落那种变化 open 不变，不受影响
            .animation(.plusPanel, value: open)
            .onAppear { curH = h; full = h }
            // 键盘收着时页面高的小变化（推页、顶栏长出一行）跟着记；键盘起落那种大变化不记，收完键盘再对一次
            .onChange(of: h) { v in curH = v; if !kbVisible && abs(v - full) < 120 { full = v } }
            .onChange(of: dock) { d in if Preview.on { MotionProbe.shared.mark(String(format: "dock=%.0f h=%.0f full=%.0f kb=%.0f open=%ld", d, h, full, kb, open ? 1 : 0)) } }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in kbVisible = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in kbVisible = false; full = curH }
        .onChange(of: open) { if $0 { opened = true } }
    }
}

/// 「+」的点击区：打字时只认上半截（11-27 寻：键盘候选字就在「+」正下方，选字老按到「+」）。
/// 上沿不往外扩（再往上是输入的字，选字别又按到「+」），只左右各让一点
struct PlusHit: Shape {
    var typing: Bool
    func path(in r: CGRect) -> Path {
        Path(typing ? CGRect(x: r.minX - 6, y: r.minY, width: r.width + 12, height: r.height * 0.5) : r)
    }
}

struct AttachPanel: View {
    var max: Int                              // 还能加几张
    var live = true                           // 克那边带 Live 视频与原图；CC师 只要静图
    var selected: [String]                    // 已经进了输入框的那几张（asset 号；输入框里点 × 删掉，这边的勾跟着消失）
    var onCamera: () -> Void
    var onAlbum: () -> Void
    var onFile: (() -> Void)? = nil           // CC师 页才有「文件」
    var onPick: (String, PhotoPickerBridge.Picked) -> Void
    var onUnpick: (String) -> Void
    var active = true                         // 底座里常驻、收着时为 false：真打开了才读相册（第一次会问权限）
    @ObservedObject private var lib = RecentPhotos.shared
    @State private var loading: Set<String> = []                                              // 勾了还在取原图的
    @State private var demo: Set<String> = Preview.screen.hasSuffix("plussel") ? ["p0", "p1"] : []   // 截图班的假勾

    var body: some View {
        VStack(spacing: 12) {
            strip
            HStack(spacing: 10) {
                tile("拍照", "att-camera", onCamera)   // Lucide 细线（11-24 寻：系统图标开了粗体文本太粗）
                tile("相册", "att-image", onAlbum)
                if let f = onFile { tile("文件", "att-clip", f) }
            }
        }
        .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 10)
        .onAppear { if active { lib.load() } }
        .onChange(of: active) { if $0 { lib.load() } }
    }

    @ViewBuilder private var strip: some View {
        if Preview.on {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(0..<9) { i in
                        cell(id: "p\(i)", asset: nil) { RoundedRectangle(cornerRadius: 0).fill(Color(hue: 0.08 + Double(i) * 0.05, saturation: 0.25, brightness: 0.85)) }
                    }
                }
            }
        } else if lib.status == .denied || lib.status == .restricted {
            Button { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } } label: {
                Text("到设置里允许 Keep 读照片，这里就能直接勾").font(Theme.round(13)).foregroundColor(Theme.muted)
                    .frame(maxWidth: .infinity).frame(height: 44)
            }.buttonStyle(.plain)
        } else if !lib.assets.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(lib.assets, id: \.localIdentifier) { a in
                        cell(id: a.localIdentifier, asset: a) { AssetThumb(asset: a) }
                    }
                }
            }
            .frame(height: 104)
        } else {
            Color.clear.frame(height: 104)   // 照片还没读出来先占住这排的高（11-27 寻：第一次打开面板读完照片再长高一截，输入框又跳一下）
        }
    }

    private func cell<C: View>(id: String, asset: PHAsset?, @ViewBuilder _ content: () -> C) -> some View {
        let on = selected.contains(id) || loading.contains(id) || demo.contains(id)
        return content()
            .frame(width: 104, height: 104)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .topTrailing) {
                ZStack {
                    Circle().fill(on ? Theme.accent : Color.black.opacity(0.28)).frame(width: 24, height: 24)
                    if on { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundColor(.white) }
                    else { Circle().stroke(Color.white.opacity(0.9), lineWidth: 1.5).frame(width: 22, height: 22) }
                }
                .padding(6)
            }
            .opacity(loading.contains(id) ? 0.6 : 1)
            .contentShape(Rectangle())
            .onTapGesture {
                if Preview.on { if demo.contains(id) { demo.remove(id) } else { demo.insert(id) }; return }
                if selected.contains(id) { onUnpick(id); return }
                guard let a = asset, !loading.contains(id), max - loading.count > 0 else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                loading.insert(id)
                Task {
                    let p = await lib.picked(a, live: live)
                    loading.remove(id)
                    if let p { onPick(id, p) }
                }
            }
    }

    private func tile(_ title: String, _ icon: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            VStack(spacing: 6) {
                Image(icon).renderingMode(.template).resizable().frame(width: 23, height: 23).foregroundColor(Theme.text)
                Text(title).font(Theme.round(14)).foregroundColor(Theme.text)
            }
            .frame(maxWidth: .infinity).frame(height: 76)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct AssetThumb: View {
    let asset: PHAsset
    @State private var img: UIImage? = nil
    var body: some View {
        ZStack {
            Theme.userBubble
            if let img { Image(uiImage: img).resizable().scaledToFill() }
        }
        .onAppear { if img == nil { RecentPhotos.shared.thumb(asset) { img = $0 } } }
    }
}
