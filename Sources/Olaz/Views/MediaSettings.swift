import AppKit
import SwiftUI

/// Where the media folder goes when the user has not chosen one, and what a folder means for who gets the files.
enum MediaPlace {
    /// `Zalo` in Google Drive if it is installed, else in Documents.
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
    @Environment(ZaloEngine.self) private var engine
    @State private var proposed: URL?
    @State private var problem: String?
    @State private var working = false

    @State private var suggested = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Zalo", isDirectory: true)

    private var keeper: MediaKeeper { engine.mediaKeeper }
    private var place: URL { keeper.folder ?? proposed ?? suggested }

    var body: some View {
        Section("Lưu ảnh, video và tệp") {
            Text("\(AppBrand.name) chép ảnh, video, tin thoại và tệp vào một thư mục bạn chọn, để chúng không mất khi Zalo xóa trên máy chủ. Bản chép không được mã hóa và vẫn còn khi tin nhắn bị xóa hoặc thu hồi. Trò chuyện ẩn không được lưu.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Lưu vào thư mục", isOn: Binding(get: { keeper.isOn }, set: { $0 ? turnOn() : keeper.turnOff() }))
                .disabled(engine.profile == nil || working)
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
                        .disabled(engine.profile == nil || working)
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
                Button("Mở thư mục") { if let folder = keeper.folder { NSWorkspace.shared.open(folder) } }
            }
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
        if keeper.folder == nil { proposed = url } else { use(url) }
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
