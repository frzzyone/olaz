import AppKit
import SwiftUI

/// Where the media folder goes when the user has not chosen one, and what a folder means for who gets the files.
enum MediaPlace {
    /// `Zalo` in Google Drive or else Nextcloud if it is installed, else in Documents.
    static func suggested(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let fm = FileManager.default
        let clouds = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
        for drive in ((try? fm.contentsOfDirectory(atPath: clouds.path)) ?? []).sorted() where drive.hasPrefix("GoogleDrive-") {
            let root = clouds.appendingPathComponent(drive, isDirectory: true)
            // "My Drive" is localized, and is the one that can be written to.
            for name in ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).sorted() where !name.hasPrefix(".") {
                let url = root.appendingPathComponent(name, isDirectory: true)
                var isDirectory: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue, access(url.path, W_OK) == 0 {
                    return url.appendingPathComponent("Zalo", isDirectory: true)
                }
            }
        }
        for drive in ((try? fm.contentsOfDirectory(atPath: clouds.path)) ?? []).sorted() where drive.hasPrefix("Nextcloud-") {
            let root = clouds.appendingPathComponent(drive, isDirectory: true)
            if access(root.path, W_OK) == 0 { return root.appendingPathComponent("Zalo", isDirectory: true) }
        }
        return home.appendingPathComponent("Documents/Zalo", isDirectory: true)
    }

    /// The service that gets the files put into `url`, if it is one's folder.
    static func cloud(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let path = url.standardizedFileURL.path, clouds = home.path + "/Library/CloudStorage/"
        if path.hasPrefix(clouds) {
            let name = path.dropFirst(clouds.count).prefix { $0 != "/" && $0 != "-" }
            return name == "GoogleDrive" ? "Google Drive" : String(name)
        }
        if path.hasPrefix(home.path + "/Library/Mobile Documents/") { return "iCloud Drive" }
        let parent = url.deletingLastPathComponent()
        if (try? parent.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true { return "iCloud Drive" }
        return nil
    }
}

/// Settings ▸ Lưu trữ: keeping media in a folder of the user's (`MediaKeeper`).
struct MediaSettings: View {
    private struct Left: Equatable { var kept: Int; var copying: Bool; var on: Bool }

    @Environment(ZaloEngine.self) private var engine
    @State private var proposed: URL?
    @State private var problem: String?
    @State private var working = false
    @State private var rescuedLeft = 0
    /// A folder to copy everything to, once the user agrees.
    @State private var newPlace: URL?

    @State private var suggested = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Zalo", isDirectory: true)

    private var keeper: MediaKeeper { engine.mediaKeeper }
    private var place: URL { keeper.folder ?? proposed ?? suggested }

    var body: some View {
        Section("Lưu ảnh, video và tệp") {
            Text("\(AppBrand.name) chép ảnh, video, tin thoại và tệp vào một thư mục bạn chọn, để chúng không mất khi Zalo xóa trên máy chủ. Bản chép không được mã hóa và vẫn còn khi tin nhắn bị xóa hoặc thu hồi. Trò chuyện ẩn không được lưu.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Lưu vào thư mục", isOn: Binding(get: { keeper.isOn }, set: { $0 ? turnOn() : keeper.turnOff() }))
                .disabled(engine.profile == nil || working || keeper.copying != nil)
                // A cloud app may take its time to list its folder.
                .task { suggested = await Task.detached { MediaPlace.suggested() }.value }
            if engine.profile == nil {
                Text("Đăng nhập để bật.").font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("Thư mục") {
                HStack {
                    Text(Self.short(place))
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button("Chọn…") { choose() }
                        .disabled(engine.profile == nil || working || keeper.copying != nil)
                        .accessibilityLabel("Chọn thư mục lưu")
                }
            }
            if let cloud = MediaPlace.cloud(place) {
                Label("\(cloud) sẽ nhận các tệp trong thư mục này.", systemImage: "cloud").font(.caption).foregroundStyle(.secondary)
            }
            if let text = problem ?? Self.text(keeper.status) {
                Label(text, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: Left(kept: keeper.counts.kept, copying: keeper.copying != nil, on: keeper.isOn)) {
            if keeper.copying == nil { rescuedLeft = keeper.rescuedLeft() }
        }
        .confirmationDialog("Chép \(keeper.counts.kept) tệp sang thư mục mới?", isPresented: Binding(get: { newPlace != nil }, set: { if !$0 { newPlace = nil } }), presenting: newPlace) { url in
            Button("Chép và chuyển sang") { Task { await keeper.change(to: url) } }
            Button("Hủy", role: .cancel) {}
        } message: { url in
            Text([Self.short(url), MediaPlace.cloud(url).map { "\($0) sẽ nhận các tệp này, kể cả của trò chuyện đã ẩn sau khi lưu." }, "Thư mục cũ được giữ nguyên."].compactMap { $0 }.joined(separator: "\n"))
        }
        if keeper.folder != nil {
            Section("Đã lưu") {
                LabeledContent("Đã lưu", value: "\(keeper.counts.kept)")
                LabeledContent("Đang chờ", value: "\(keeper.counts.waiting)")
                if keeper.counts.expired > 0 { LabeledContent("Đã hết hạn trên Zalo", value: "\(keeper.counts.expired)") }
                if keeper.counts.failed > 0 {
                    LabeledContent("Không lưu được") {
                        HStack {
                            Text("\(keeper.counts.failed)")
                            Button("Thử lại") { keeper.retryFailed() }.accessibilityLabel("Thử lại các mục không lưu được")
                        }
                    }
                }
                copyStatus
                Button("Mở thư mục") { if let folder = keeper.folder { NSWorkspace.shared.open(folder) } }
            }
        }
    }

    @ViewBuilder private var copyStatus: some View {
        if let copy = keeper.copying {
            HStack {
                ProgressView(value: Double(copy.done + copy.failed), total: Double(max(copy.total, 1))) {
                    Text("Đang chép \(copy.done)/\(copy.total)").font(.callout)
                }
                Button("Dừng") { keeper.cancelCopy() }.accessibilityLabel("Dừng chép")
            }
        } else {
            if rescuedLeft > 0 {
                LabeledContent("Tệp đã cứu từ điện thoại") {
                    Button("Chép \(rescuedLeft) tệp vào thư mục") { Task { await keeper.bringIn() } }
                }
                Text("Các tệp gốc được giữ nguyên.").font(.caption).foregroundStyle(.secondary)
            }
            if let copy = keeper.lastCopy, copy.failed > 0 || copy.unlinked > 0 {
                Text([copy.failed > 0 ? "\(copy.failed) tệp không chép được." : nil,
                      copy.unlinked > 0 ? "\(copy.unlinked) tệp không thuộc tin nhắn nào nên vẫn ở chỗ cũ." : nil].compactMap { $0 }.joined(separator: " "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let text = Self.text(keeper.copyProblem) {
                Label(text, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func text(_ problem: MediaKeeper.CopyProblem?) -> String? {
        switch problem {
        case nil: nil
        case .missing: text(.paused(.folderMissing))
        case .notOurs: "Đây không phải thư mục lưu của tài khoản này, hoặc nằm trong thư mục đang dùng."
        case .notEmpty: "Thư mục đã có tệp khác. Hãy chọn một thư mục trống."
        case .noSpace: "Không đủ dung lượng: sau khi chép, ổ đĩa phải còn ít nhất 5 GB."
        case .refused: text(.paused(.refused))
        case .incomplete: "Có tệp chưa chép được (có thể chỉ còn trên đám mây), nên thư mục cũ vẫn được dùng. Bạn có thể thử lại."
        }
    }

    private static func short(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

    static func text(_ status: MediaKeeper.Status) -> String? {
        guard case .paused(let reason) = status else { return nil }
        switch reason {
        case .folderMissing: return "Không tìm thấy thư mục. Việc lưu sẽ tiếp tục khi thư mục xuất hiện lại. Nếu bạn đã chuyển nó, hãy chọn vị trí mới."
        case .otherFolder: return "Thư mục này không phải thư mục lưu của tài khoản."
        case .refused: return "macOS không cho ghi vào thư mục. Hãy cho phép trong Cài đặt hệ thống ▸ Quyền riêng tư & Bảo mật ▸ Tệp và thư mục."
        case .noSpace: return "Ổ đĩa còn dưới 5 GB. Việc lưu sẽ tiếp tục khi có thêm dung lượng."
        case .hiddenUnknown: return "Đang chờ danh sách trò chuyện ẩn từ Zalo."
        case .unreadable: return "Không đọc được danh sách tin nhắn của Zalo, nên chưa lưu được mục mới."
        case .noDownloader: return "Chưa tìm thấy trình tải của Zalo, nên chưa tải được các mục còn thiếu. Các mục đã có trên máy vẫn được lưu."
        case .damaged: return "Danh sách các mục đã lưu bị hỏng. Các tệp trong thư mục không bị ảnh hưởng."
        }
    }

    private func turnOn() { use(place) }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Chọn"
        panel.message = "Chọn một thư mục trống, hoặc thư mục lưu đã có của tài khoản này."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        problem = nil
        // Before the first use the choice waits for the switch, which is where the user agrees.
        if keeper.folder == nil { proposed = url; return }
        working = true
        Task {
            defer { working = false }
            // The folder itself, moved in Finder, is only switched to; another one gets a copy of everything.
            let same = await keeper.isSameFolder(url)
            if keeper.counts.kept == 0 || same { use(url) } else { newPlace = url }
        }
    }

    private func use(_ url: URL) {
        working = true
        problem = nil
        Task {
            defer { working = false }
            do { try await keeper.turnOn(folder: url); proposed = nil } catch {
                problem = switch error as? MediaFolder.Failure {
                case .notEmpty: "Thư mục đã có tệp khác. Hãy chọn một thư mục trống."
                case .notOurs: "Đây không phải thư mục lưu đang dùng của tài khoản này."
                case .refused: Self.text(.paused(.refused))
                case .missing: "Không tìm thấy nơi chứa thư mục này."
                case .noSpace: Self.text(.paused(.noSpace))
                default: "Không dùng được thư mục này."
                }
            }
        }
    }
}
