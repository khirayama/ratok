import AppKit
import SwiftUI
import UsageCore

/// Decoded images are reused: the menu bar label is rebuilt on every refresh, and decoding the
/// PNG from disk each time is wasted work that also makes the label flicker on slower Macs.
private enum MarkImageCache {
    static var images: [Provider: NSImage] = [:]
}

extension Provider {
    private static var resourceBundle: Bundle {
        // Signed apps keep resources under Contents/Resources; swift run uses Bundle.module.
        if let url = Bundle.main.resourceURL?.appendingPathComponent("Ratok_Ratok.bundle"),
           let bundle = Bundle(url: url) { return bundle }
        return .module
    }
    var assetName: String {
        switch self {
        case .claude: "claude-mark"
        case .codex: "codex-mark"
        case .openCodeGo: "opencode-mark"
        case .antigravity: "antigravity-mark"
        }
    }
    var markImage: NSImage {
        if let cached = MarkImageCache.images[self] { return cached }
        guard let url = Self.resourceBundle.url(forResource: assetName, withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return NSImage(size: .zero) }
        image.isTemplate = true
        MarkImageCache.images[self] = image
        return image
    }
    /// Kept short: the menu bar has little room on Macs with a notch.
    var menuBarName: String {
        switch self {
        case .claude: "CC"
        case .codex: "GPT"
        case .openCodeGo: "Go"
        case .antigravity: "AGY"
        }
    }
}

struct MenuBarLabel: View {
    let store: UsageStore
    private var providers: [Provider] { store.menuBarProviders }

    var body: some View {
        let help = providers.isEmpty
            ? "Ratok"
            : providers.map { store.menuHelp(for: $0) }.joined(separator: store.language == .japanese ? "、" : ", ")
        Image(nsImage: image)
            .accessibilityLabel(help)
            .help(help)
    }

    private struct Entry: Identifiable, Equatable {
        let provider: Provider
        let showsName: Bool
        let values: [String]
        var id: Provider { provider }
    }

    private struct RenderKey: Equatable {
        var entries: [Entry]
        var scale: CGFloat
    }

    // The label is rebuilt on every observed change, including several times a second while a
    // long scan streams progress. Rendering is expensive, so identical content reuses the image.
    private static var cachedKey: RenderKey?
    private static var cachedImage: NSImage?

    var image: NSImage {
        // Read the store here, not inside the rendered view: ImageRenderer evaluates its content
        // outside this body, so reads there are not observed and settings changes would be missed.
        let entries = providers.map { provider in
            Entry(provider: provider, showsName: store.showsMenuBarName(for: provider),
                  values: store.menuBarValues(for: provider))
        }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let key = RenderKey(entries: entries, scale: scale)
        if let cachedImage = Self.cachedImage, Self.cachedKey == key { return cachedImage }
        let content = HStack(spacing: 4) {
            if entries.isEmpty {
                Text("Ratok")
            } else {
                ForEach(entries) { entry in
                    HStack(spacing: 2) {
                        Image(nsImage: entry.provider.markImage).renderingMode(.template)
                            .resizable().scaledToFit().frame(width: 12, height: 12)
                        if entry.showsName {
                            Text(entry.provider.menuBarName)
                        }
                        if !entry.values.isEmpty {
                            Text(entry.values.joined(separator: " ")).monospacedDigit()
                        }
                    }
                }
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.black)
        .fixedSize()
        .frame(height: 18)
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        guard let cgImage = renderer.cgImage else { return NSImage(size: .zero) }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: CGFloat(cgImage.width) / renderer.scale,
                                                        height: CGFloat(cgImage.height) / renderer.scale))
        image.isTemplate = true
        Self.cachedKey = key
        Self.cachedImage = image
        return image
    }
}
