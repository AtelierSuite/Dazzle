#if canImport(CoreText)
#if canImport(CoreText)
import CoreText
#endif
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(UIKit)
import UIKit

/// The system font class of the platform being drawn on.
public typealias PlatformFont = UIFont
#else
import AppKit

/// The system font class of the platform being drawn on.
public typealias PlatformFont = NSFont
#endif

/// Decoded pictures, kept so a slide is not decoded again on every redraw.
public final class ImageCache: @unchecked Sendable {
    public static let shared = ImageCache()

    /// The most decoded bytes the cache holds at once. 256 MB is about seven
    /// full-screen 4K pictures, or dozens of slide-sized ones, so a
    /// picture-heavy presentation cannot hold gigabytes of decoded pictures.
    public static let byteLimit = 256 * 1024 * 1024
    /// The largest side a picture is decoded at when the caller does not say
    /// how big it is drawn: no larger than a slide on a big display, so there
    /// is no use decoding a 50-megapixel photo at full size.
    public static let fallbackMaxPixelSize = 3_000

    private let lock = NSLock()
    private var entries: [String: (image: CGImage, cost: Int)] = [:]
    /// Cache keys, least recently used first.
    private var order: [String] = []
    private var countedCost = 0
    private var costLimit = ImageCache.byteLimit
    private let countLimit = 120
    private let memoryPressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))

    init() {
        memoryPressure.setEventHandler { [weak self] in self?.removeAll() }
        memoryPressure.resume()
    }

    /// The combined byte cost of the pictures in the cache right now.
    public var totalCost: Int {
        lock.lock()
        defer { lock.unlock() }
        return countedCost
    }

    /// The byte limit the cache keeps to, initially ``byteLimit``.
    public var totalCostLimit: Int {
        get {
            lock.lock()
            defer { lock.unlock() }
            return costLimit
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            costLimit = newValue
            evictLocked()
        }
    }

    /// The bytes a decoded picture takes: four bytes per pixel.
    private static func cost(of image: CGImage) -> Int { image.width * image.height * 4 }

    private func cached(_ key: String) -> CGImage? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key] else { return nil }
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        order.append(key)
        return entry.image
    }

    private func add(_ image: CGImage, forKey key: String) {
        let cost = Self.cost(of: image)
        lock.lock()
        defer { lock.unlock() }
        if let old = entries[key] { countedCost -= old.cost }
        entries[key] = (image, cost)
        countedCost += cost
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        order.append(key)
        evictLocked()
    }

    private func evictLocked() {
        while countedCost > costLimit || order.count > countLimit, let oldest = order.first {
            order.removeFirst()
            if let entry = entries.removeValue(forKey: oldest) { countedCost -= entry.cost }
        }
    }

    /// The decoded picture at `path`, decoded no larger than `maxPixelSize`
    /// on its larger side — pass the size it is drawn at in pixels.
    public func image(for data: Data, path: String, maxPixelSize: Int = ImageCache.fallbackMaxPixelSize) -> CGImage? {
        // Sizes round up to a power of two so a picture being resized or zoomed is not decoded every frame.
        let requested = max(64, min(maxPixelSize, ImageCache.fallbackMaxPixelSize))
        let size = min(1 << Int(log2(Double(requested - 1)).rounded(.down) + 1), ImageCache.fallbackMaxPixelSize)
        let key = "\(path)#\(data.count)#\(data.hashValue)#\(size)"
        if let cached = cached(key) { return cached }
        if ["wmf", "emf"].contains((path as NSString).pathExtension.lowercased()),
           let image = Metafile(data)?.image(size: size) {
            add(image, forKey: key)
            return image
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: size,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        add(image, forKey: key)
        return image
    }

    /// A picture in grey, or mapped from dark to light onto two colours.
    public func recolored(_ image: CGImage, key: String, isGreyscale: Bool, duotone: [RGBAColor],
                   brightness: Double = 0, contrast: Double = 0) -> CGImage? {
        var effects = ResolvedPictureEffects()
        effects.isGreyscale = isGreyscale
        effects.duotone = duotone.count == 2 ? duotone : []
        if brightness != 0 || contrast != 0 { effects.luminance = .brightnessContrast(brightness, contrast) }
        return processed(image, key: key, effects: effects)
    }

    /// A picture with its effects applied: artistic effects first, as
    /// Office applied them to the original, then the colour effects.
    public func processed(_ image: CGImage, key: String, effects: ResolvedPictureEffects) -> CGImage? {
        guard !effects.isEmpty else { return image }
        let cacheKey = "processed#\(key)#\(effects)"
        if let cached = cached(cacheKey) { return cached }
        var source = image
        #if canImport(CoreImage)
        if !effects.artistic.isEmpty, let artistic = ArtisticRenderer.apply(effects.artistic, to: image) {
            source = artistic
        }
        #endif
        let width = source.width
        let height = source.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let pixels = context.data?.bindMemory(to: UInt8.self, capacity: width * height * 4) else { return image }
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        var colored = effects
        colored.artistic = []
        if !colored.isEmpty {
            for offset in stride(from: 0, to: width * height * 4, by: 4) {
                let alpha = Double(pixels[offset + 3]) / 255
                guard alpha > 0 else { continue }
                // Channels are premultiplied; take the colour out of the alpha first.
                let (red, green, blue, newAlpha) = colored.apply((
                    Double(pixels[offset]) / 255 / alpha, Double(pixels[offset + 1]) / 255 / alpha,
                    Double(pixels[offset + 2]) / 255 / alpha, alpha
                ))
                pixels[offset] = UInt8((min(max(red, 0), 1) * newAlpha * 255).rounded())
                pixels[offset + 1] = UInt8((min(max(green, 0), 1) * newAlpha * 255).rounded())
                pixels[offset + 2] = UInt8((min(max(blue, 0), 1) * newAlpha * 255).rounded())
                pixels[offset + 3] = UInt8((min(max(newAlpha, 0), 1) * 255).rounded())
            }
        }
        guard let processed = context.makeImage() else { return image }
        add(processed, forKey: cacheKey)
        return processed
    }

    /// Drops every cached picture, e.g. when memory is tight.
    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        countedCost = 0
        entries = [:]
        order = []
    }
}

/// Fonts by family, size and style. A font the presentation carries comes
/// first, then one the device has; families Apple platforms do not have —
/// Calibri, Cambria and the other Office and Windows faces — are drawn in the
/// closest one they do, metric-compatible where there is one so lines break
/// where they did, and any other in the kind of face its name suggests.
public final class FontResolver: @unchecked Sendable {
    public static let shared = FontResolver()

    private let cache = NSCache<NSString, CTFont>()
    /// What `substitute(for:)` found by family, empty where nothing stands in.
    private let substituteCache = NSCache<NSString, NSString>()

    public func font(family: String?, size: CGFloat, bold: Bool, italic: Bool, embedded: EmbeddedFonts = .none) -> CTFont {
        if let family, let descriptor = embedded.descriptor(family: family, bold: bold, italic: italic) {
            let key = "\(embedded.id)|\(family)|\(size)|\(bold)|\(italic)" as NSString
            if let cached = cache.object(forKey: key) { return cached }
            let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
            cache.setObject(font, forKey: key)
            return font
        }

        let key = "\(family ?? "")|\(size)|\(bold)|\(italic)" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        var (font, isWeighted, _) = base(family: family, size: size)
        var traits: CTFontSymbolicTraits = []
        // A heavy face the system does not have is closest in the bold of the substitute.
        let lowered = family?.lowercased() ?? ""
        let isHeavyFamily = lowered.contains("black") || lowered.contains("heavy")
        if bold || (isHeavyFamily && !isWeighted && (CTFontCopyFamilyName(font) as String).lowercased() != lowered) {
            traits.insert(.traitBold)
        }
        if italic { traits.insert(.traitItalic) }
        if !traits.isEmpty {
            font = CTFontCreateCopyWithSymbolicTraits(font, size, nil, traits, traits) ?? font
        }
        cache.setObject(font, forKey: key)
        return font
    }

    /// The family `family` is drawn in on this device when the presentation
    /// does not carry it, or nil when the device has it.
    public func substitute(for family: String, embedded: EmbeddedFonts = .none) -> String? {
        let family = family.trimmed
        guard !family.isEmpty, embedded.descriptor(family: family, bold: false, italic: false) == nil else { return nil }
        let key = family as NSString
        if let cached = substituteCache.object(forKey: key) { return cached.length == 0 ? nil : cached as String }
        var substitute = ""
        let resolved = base(family: family, size: 12)
        if resolved.isSubstitute {
            let name = CTFontCopyFamilyName(resolved.font) as String
            // The system font's family is hidden behind a name starting with a dot.
            substitute = name.hasPrefix(".") ? "SF Pro" : name
        }
        substituteCache.setObject(substitute as NSString, forKey: key)
        return substitute.isEmpty ? nil : substitute
    }

    /// The face for `family`, whether it already has the weight the name asks
    /// for, and whether it is another family standing in.
    private func base(family: String?, size: CGFloat) -> (font: CTFont, isWeighted: Bool, isSubstitute: Bool) {
        let system = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        guard let family = family?.trimmed, !family.isEmpty else { return (system, false, false) }
        let lowered = family.lowercased()
        if let installed = Self.installed(family, size: size) {
            return (installed, false, false)
        }
        if let candidates = Self.substitutes(for: lowered) {
            let font = candidates.lazy.compactMap { $0.isEmpty ? system : Self.installed($0, size: size) }.first ?? system
            return (font, false, true)
        }
        return (Self.fallback(for: lowered, size: size), true, true)
    }

    /// The device's font of that family or full name, or nil when it has none.
    private static func installed(_ name: String, size: CGFloat) -> CTFont? {
        let candidate = CTFontCreateWithName(name as CFString, size, nil)
        let lowered = name.lowercased()
        // CoreText answers an unknown name with some other font rather than
        // nothing; only keep what came back if it is what was asked for.
        guard (CTFontCopyFamilyName(candidate) as String).lowercased() == lowered
            || (CTFontCopyFullName(candidate) as String).lowercased() == lowered else { return nil }
        return candidate
    }

    /// A face for a family the system doesn't have, going by its name: serifs in
    /// Times, fixed widths in the system's monospaced face, Japanese in
    /// Hiragino, and the rest in the system font, narrowed for a narrow
    /// family, each at the weight the name gives.
    public static func fallback(for family: String, size: CGFloat) -> CTFont {
        let weight = weight(in: family)
        func named(_ name: String) -> CTFont {
            let font = CTFontCreateWithName(name as CFString, size, nil)
            guard weight >= .semibold else { return font }
            return CTFontCreateCopyWithSymbolicTraits(font, size, nil, .traitBold, .traitBold) ?? font
        }
        switch category(of: family) {
        case .monospaced: return PlatformFont.monospacedSystemFont(ofSize: size, weight: weight) as CTFont
        case .serif: return named("Times New Roman")
        case .mincho: return named("Hiragino Mincho ProN")
        case .gothic: return named("Hiragino Sans")
        case .sansSerif:
            let narrow = ["narrow", "condensed", "compressed", "compact"].contains { family.contains($0) }
            return PlatformFont.systemFont(ofSize: size, weight: weight, width: narrow ? .condensed : .standard) as CTFont
        }
    }

    public enum Category: Equatable {
        case sansSerif, serif, monospaced, mincho, gothic
    }

    public static func category(of family: String) -> Category {
        let name = family.lowercased()
        func mentions(_ words: [String]) -> Bool { words.contains { name.contains($0) } }
        // Whole words, so Monotype Corsiva is not taken for a fixed-width face, nor Flora for Lora.
        let words = Self.words(in: family)
        func begins(_ prefixes: [String]) -> Bool { words.contains { word in prefixes.contains { word.hasPrefix($0) } } }
        let fixed = ["courier", "consol", "typewriter", "terminal", "fixed", "monaco", "menlo", "andale", "jetbrains"]
        if begins(fixed) || words.contains(where: { $0 == "code" || $0.hasPrefix("monospace") || $0.hasSuffix("mono") }) {
            return .monospaced
        }
        if mentions(["mincho", "明朝", "みんちょう"]) { return .mincho }
        if mentions(["ゴシック", "gothic"]) && name.unicodeScalars.contains(where: { $0.value > 0x2E80 }) { return .gothic }
        if begins(["sans", "grotesk", "grotesque", "gothic"]) { return .sansSerif }
        if begins(Self.serifWords) || words.contains(where: { $0.hasSuffix("serif") }) { return .serif }
        return .sansSerif
    }

    /// A family name's words, lowercased, split at spaces and punctuation and
    /// where the capitals start one, so `IBMPlexMono` gives ibm, plex and mono.
    private static func words(in family: String) -> [String] {
        var words: [String] = [], word = ""
        let letters = Array(family)
        for (index, letter) in letters.enumerated() {
            guard letter.isLetter || letter.isNumber else {
                if !word.isEmpty { words.append(word); word = "" }
                continue
            }
            let previous = index > 0 ? letters[index - 1] : nil
            let next = index + 1 < letters.count ? letters[index + 1] : nil
            let startsWord = letter.isUppercase && !word.isEmpty
                && (previous?.isLowercase == true || next?.isLowercase == true && previous?.isUppercase == true)
            if startsWord { words.append(word); word = "" }
            word.append(letter)
        }
        if !word.isEmpty { words.append(word) }
        return words.map { $0.lowercased() }
    }

    /// Words naming serif families, or common ones by name.
    private static let serifWords = [
        "serif", "times", "georgia", "garamond", "baskerville", "caslon", "bodoni", "didot", "minion", "playfair",
        "merriweather", "lora", "antiqua", "slab", "palatino", "charter", "crimson", "schoolbook", "goudy",
        "perpetua", "rockwell", "bookman", "clarendon", "cochin", "hoefler", "iowan", "literata", "spectral",
        "cormorant", "cardo", "sabon", "janson", "plantin", "utopia", "tiempos", "domine", "alegreya",
    ]

    /// The weight words in a family name such as `Open Sans Semibold` give.
    public static func weight(in family: String) -> PlatformFont.Weight {
        let name = family.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
        let weights: [(String, PlatformFont.Weight)] = [
            ("hairline", .ultraLight), ("ultralight", .ultraLight), ("extralight", .ultraLight), ("thin", .thin),
            ("semibold", .semibold), ("demibold", .semibold), ("extrabold", .heavy), ("ultrabold", .heavy),
            ("light", .light), ("medium", .medium), ("heavy", .heavy), ("black", .black), ("bold", .bold),
        ]
        return weights.first { name.contains($0.0) }?.1 ?? .regular
    }

    /// The families to draw `family` in, best first, when the device lacks
    /// it: the longest matching prefix wins, so Arial Nova is not taken for Arial.
    static func substitutes(for family: String) -> [String]? {
        let name = family.lowercased()
        if let exact = exactSubstitutes[name] { return exact }
        return prefixSubstitutes.filter { name.hasPrefix($0.key) }.max { $0.key.count < $1.key.count }?.value
    }

    /// Office and Windows typefaces, and the families iOS and macOS have to
    /// stand in for them, best first: metric-compatible ones (Carlito for
    /// Calibri, Caladea for Cambria) where the device has them, then the
    /// nearest in look. An empty name means the system font. Each covers its
    /// family's weights and widths too, such as Calibri Light or Segoe UI.
    private static let prefixSubstitutes: [String: [String]] = [
        "calibri": ["Carlito", ""], "cambria": ["Caladea", "Georgia"],
        "aptos": [""], "segoe": [""], "arial nova": [""], "tahoma": [""], "candara": [""],
        "corbel": [""], "franklin gothic": [""], "century gothic": ["Avenir Next"], "gill sans mt": ["Gill Sans"],
        "constantia": ["Georgia"], "book antiqua": ["Palatino"], "garamond": ["Baskerville"],
        "consolas": ["Menlo"], "lucida console": ["Menlo"], "courier": ["Courier New", "Courier"],
        "meiryo": ["Hiragino Sans"], "yu gothic": ["Hiragino Sans"], "ms gothic": ["Hiragino Sans"],
        "ms pgothic": ["Hiragino Sans"], "ms ui gothic": ["Hiragino Sans"], "游ゴシック": ["Hiragino Sans"],
        "メイリオ": ["Hiragino Sans"], "ｍｓ ゴシック": ["Hiragino Sans"], "ｍｓ ｐゴシック": ["Hiragino Sans"],
        "ms mincho": ["Hiragino Mincho ProN"], "ms pmincho": ["Hiragino Mincho ProN"],
        "yu mincho": ["Hiragino Mincho ProN"], "游明朝": ["Hiragino Mincho ProN"],
        "ｍｓ 明朝": ["Hiragino Mincho ProN"], "ｍｓ ｐ明朝": ["Hiragino Mincho ProN"],
        "microsoft yahei": ["PingFang SC", ""], "microsoft jhenghei": ["PingFang TC", ""],
        "malgun gothic": ["Apple SD Gothic Neo"],
    ]

    /// Families matched by their whole name, whose longer names are other
    /// faces: Arial Narrow is not drawn in Arial's width.
    private static let exactSubstitutes: [String: [String]] = [
        "arial": ["Helvetica"], "helvetica": ["Arial"],
        "liberation sans": ["Arial", "Helvetica"], "arimo": ["Arial", "Helvetica"],
        "liberation serif": ["Times New Roman"], "tinos": ["Times New Roman"],
        "liberation mono": ["Courier New"], "cousine": ["Courier New"],
        "carlito": ["Calibri", ""], "caladea": ["Cambria", "Georgia"],
    ]
}
#endif
