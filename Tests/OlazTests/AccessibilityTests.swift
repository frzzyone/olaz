import Testing
import SwiftUI
@testable import Olaz

/// SwiftUI builds no accessibility tree without an assistive client, so the controls are checked in the source.
@Suite struct AccessibilityTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/Olaz")

    private func sources() throws -> [(name: String, lines: [String])] {
        try ["Views", "Shell", "App"].flatMap { folder in
            let dir = Self.root.appendingPathComponent(folder)
            return try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".swift") }.map {
                ($0, try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8).components(separatedBy: "\n"))
            }
        }
    }

    /// A button that shows nothing but a symbol says what it does (`.help` alone is only a hint).
    @Test func iconOnlyButtonsHaveALabel() throws {
        var checked = 0
        for (name, lines) in try sources() {
            for (i, line) in lines.enumerated() where line.contains("label: { Image(systemName:") {
                checked += 1
                #expect(lines[i..<min(i + 4, lines.count)].contains { $0.contains(".accessibilityLabel(") }, "\(name):\(i + 1)")
            }
        }
        #expect(checked >= 5)
    }

    /// The same with the symbol on the line after `label: {`, and for menus: a label before the next control.
    @Test func iconOnlyLabelsOnTheirOwnLineHaveALabel() throws {
        var checked = 0
        for (name, lines) in try sources() {
            for (i, line) in lines.enumerated() where line.hasSuffix("label: {") && i + 1 < lines.count
                && lines[i + 1].trimmingCharacters(in: .whitespaces).hasPrefix("Image(systemName:") {
                checked += 1
                let rest = lines[(i + 2)..<min(i + 16, lines.count)]
                let end = rest.firstIndex { line in ["Button", "Menu", "Toggle"].contains { line.trimmingCharacters(in: .whitespaces).hasPrefix($0) } } ?? rest.endIndex
                #expect(rest[..<end].contains { $0.contains(".accessibilityLabel(") }, "\(name):\(i + 1)")
            }
        }
        #expect(checked >= 4)
    }

    /// A click target that is not a button must also open from the keyboard and for VoiceOver (`opensOnActivate`). The rest only
    /// focus a field, close a backdrop, or have a button beside them that does the same.
    @Test func clickTargetsAreReachableFromTheKeyboard() throws {
        let others = [".onTapGesture { focused = true }", ".onTapGesture {}", ".onTapGesture(perform: close)", ".onTapGesture { playback.togglePlay() }",
                      ".onTapGesture(perform: action)"]
        for (name, lines) in try sources() {
            for (i, line) in lines.enumerated() where line.contains(".onTapGesture") {
                #expect(others.contains { line.contains($0) }, "\(name):\(i + 1)")
            }
        }
        let bubble = try #require(try sources().first { $0.name == "MessageBubble.swift" }).lines.joined(separator: "\n")
        #expect(bubble.contains(".opensOnActivate(") && bubble.contains(".focusable(interactions: .activate)")
                && bubble.contains(".onKeyPress(keys: [.return, .space]") && bubble.contains(".accessibilityAction { action() }"))
    }
}
