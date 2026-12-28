import AppKit
import SwiftUI

// Renders crisp @1x and @2x DMG window backgrounds so Finder draws DeskVeil.app,
// Applications, and Help 安装帮助.html directly over clean bilingual guidance.
@MainActor
func renderBackgrounds(to output: URL) throws {
    let community = ProcessInfo.processInfo.environment["DESKVEIL_NOTARIZE"] != "1"
    let bg = Color(red: 0.968, green: 0.972, blue: 0.980)
    let card = Color.white
    let cardBorder = Color.black.opacity(0.08)
    let fg = Color(red: 0.11, green: 0.12, blue: 0.15)
    let muted = Color(red: 0.38, green: 0.41, blue: 0.47)
    let accent = Color(red: 0.04, green: 0.46, blue: 0.96)
    let danger = Color(red: 0.78, green: 0.16, blue: 0.16)

    for scale in [1, 2] {
        let view = ZStack {
            bg

            // Top drag instruction
            VStack(spacing: 6) {
                Text(verbatim: "Drag DeskVeil to Applications")
                    .font(.system(size: 20, weight: .semibold))
                Text(verbatim: "将 DeskVeil 拖入「应用程序」")
                    .font(.system(size: 13.5))
                    .foregroundStyle(muted)
            }
            .position(x: 320, y: 48)

            // Center arrow between DeskVeil.app (160, 146) and Applications (480, 146)
            Path { path in
                path.move(to: CGPoint(x: 282, y: 146))
                path.addLine(to: CGPoint(x: 358, y: 146))
                path.move(to: CGPoint(x: 341, y: 129))
                path.addLine(to: CGPoint(x: 358, y: 146))
                path.addLine(to: CGPoint(x: 341, y: 163))
            }
            .stroke(accent, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))

            // Menu bar location hint
            VStack(spacing: 5) {
                HStack(spacing: 5) {
                    Text(verbatim: "Open DeskVeil from Applications. Look for")
                    Image(systemName: "eye.slash")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(fg)
                    Text(verbatim: "in the menu bar.")
                }
                Text(verbatim: "从「应用程序」打开 DeskVeil，在屏幕顶部菜单栏找到划掉的眼睛图标。")
                    .foregroundStyle(muted)
            }
            .font(.system(size: 13))
            .position(x: 320, y: 261)

            // Bottom Help card (Finder places "Help 安装帮助.html" icon at x: 110, y: 384)
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(card)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(cardBorder, lineWidth: 1)
                )
                .frame(width: 588, height: 152)
                .position(x: 320, y: 384)

            VStack(alignment: .leading, spacing: 7) {
                Text(verbatim: "First launch help   ·   首次打开帮助")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(fg)
                Text(verbatim: community
                     ? "Community build (not notarized by Apple). Open the guide on the left for SHA-256 & Open Anyway steps."
                     : "Open the guide on the left for setup, shortcut (⌃⌥L / Esc), and Accessibility steps.")
                Text(verbatim: community
                     ? "社区版未经 Apple 公证。打开左侧帮助查看 SHA-256 与「仍要打开」。"
                     : "双击左侧文档查看快捷键（⌃⌥L / Esc）与辅助功能设置说明。")
                Text(verbatim: "Stop if damaged or harmful.   若提示损坏或有害，请立即停止安装。")
                    .foregroundStyle(danger)
            }
            .font(.system(size: 12))
            .foregroundStyle(muted)
            .frame(width: 400, alignment: .leading)
            .position(x: 398, y: 384)
        }
        .frame(width: 640, height: 544)
        .foregroundStyle(fg)
        .environment(\.colorScheme, .light)

        let renderer = ImageRenderer(content: view)
        renderer.scale = CGFloat(scale)
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw NSError(domain: "DeskVeilDMG", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to render DMG background"])
        }
        try data.write(to: output.appendingPathComponent(scale == 1 ? "background.png" : "background@2x.png"))
    }
}

guard CommandLine.arguments.count >= 2 else {
    fputs("usage: swift packaging/dmg/Background.swift <output-dir>\n", stderr)
    exit(2)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
try MainActor.assumeIsolated {
    try renderBackgrounds(to: outputDir)
}
