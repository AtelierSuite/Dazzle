import Foundation
import ImageIO
import Vision
import XCTest

struct Stage {
    let arguments: [String]
    let english: String
    let japanese: String
    var actions: [Action]

    init(_ english: String, _ japanese: String, _ arguments: [String] = [], _ actions: [Action] = []) {
        self.arguments = arguments
        self.english = english
        self.japanese = japanese
        self.actions = actions
    }
}

enum Action {
    case tap(String, String)
    case wait(String, String)
    case press(Double, Double)
    case hold(String, String)
}

final class AppStoreScreenshots: XCTestCase {
    let environment = ProcessInfo.processInfo.environment
    var language = "en"
    var device = "iPhone"
    var directory: URL!
    var command: URL!
    var identifier: String {
        let target = "com.tsubuzaki.AtelierScreenshots.Dazzle"
        return device == "Watch" ? target + ".watchkitapp" : target
    }

    var stages: [String: Stage] {
        if device == "Watch" {
            return [
                "01-remote": Stage("2 of 6", "2 / 6", ["-AtelierSlide", "01-remote"]),
                "02-chart": Stage("3 of 6", "3 / 6", ["-AtelierSlide", "02-chart"]),
                "03-start": Stage("Present", "発表", ["-AtelierSlide", "03-start"])
            ]
        }
        let title = localized("Festival Proposal", "合同祭のご提案")
        func stage(_ slide: Int, _ panel: String, _ english: String, _ japanese: String) -> Stage {
            Stage(english, japanese, ["-ScreenshotDocument", title + ".pptx", "-ScreenshotSlide", String(slide),
                           "-ScreenshotPanel", panel])
        }
        let deck = stage(1, "none", title, title)
        let format = stage(2, "format", "Format", "書式")
        let chart = stage(3, "chart", "Chart", "グラフ")
        let effects = stage(4, "animations", "Animations", "アニメーション")
        return [
            "01-deck": deck,
            (device == "iPad" ? "03-format" : "02-format"): format,
            (device == "iPad" ? "02-chart" : "03-chart"): chart,
            "04-animations": effects,
            "05-notes": stage(2, "notes", "Speaker Notes", "発表者ノート"),
            "06-theme": stage(6, "theme", "Theme", "テーマ"),
            "07-comments": stage(5, "comments", "lanterns", "提灯"),
            "08-export": stage(1, "export", "Export", "書き出す")
        ]
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let path = environment["SCREENSHOT_DIR"], !path.isEmpty else { throw XCTSkip("Run capture.sh") }
        directory = URL(fileURLWithPath: path)
        device = try XCTUnwrap(environment["DEVICE"])
        let executable = watchFromHost ? "/usr/bin/xcrun" : try XCTUnwrap(environment["AGENT_DEVICE"])
        command = URL(fileURLWithPath: executable)
        language = try XCTUnwrap(environment["SCREENSHOT_LANGUAGE"])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func localized(_ english: String, _ japanese: String) -> String { language == "ja" ? japanese : english }

    @discardableResult
    func drive(_ arguments: [String]) throws -> String {
        let task = Process()
        task.executableURL = command
        task.arguments = arguments
        let output = Pipe()
        task.standardOutput = output
        task.standardError = output
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let message = try XCTUnwrap(String(data: data, encoding: .utf8))
        guard task.terminationStatus == 0 else {
            throw NSError(domain: "AppStoreScreenshots", code: Int(task.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
        return message
    }

    func testScreens() throws {
        let plan = try XCTUnwrap(environment["SCREENSHOT_IDS"]).split(separator: ",").map(String.init)
        let only = Set((environment["ONLY"] ?? "").split(separator: ",").map(String.init))
        XCTAssertEqual(Set(plan), Set(stages.keys))
        XCTAssertTrue(plan.count == (device == "Watch" ? 3 : 8))
        XCTAssertTrue(only.isSubset(of: Set(plan)))
        guard only.isSubset(of: Set(plan)), Set(plan) == Set(stages.keys),
              plan.count == (device == "Watch" ? 3 : 8) else { return }
        var first = device != "Watch"
        for name in plan where only.isEmpty || only.contains(name) {
            print("Staging \(device)/\(language)/\(name)")
            let stage = try XCTUnwrap(stages[name])
            var args = ["-AppleLanguages", "(\(language))", "-AppleLocale", localized("en_US", "ja_JP"),
                        "-ScreenshotMode", "YES", "-HidesAllTips", "YES", "-ScreenshotAppearance", "light"]
            args += stage.arguments
            if device == "Watch" {
                args += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXS"]
                if watchFromHost {
                    try captureWatch(name, arguments: args, anchor: localized(stage.english, stage.japanese))
                    continue
                }
            }
            let launch = ["open", identifier, "--relaunch", "--no-snapshot"] + args.flatMap { ["--launch-args", $0] }
            if first {
                try drive(launch)
                try drive(["wait", "stable", "500", "30000"])
                try drive(["home"])
                first = false
            }
            try capture(name) {
                try drive(launch)
                for action in stage.actions { try perform(action) }
                let anchor = localized(stage.english, stage.japanese)
                try waitForLabel(anchor)
                try drive(["wait", "stable", "500", "30000"])
                let tree = try waitForLabel(anchor)
                XCTAssertTrue(tree.contains(identifier), "Unexpected foreground app for \(name)")
                XCTAssertTrue(tree.localizedCaseInsensitiveContains(anchor), "Expected \(anchor) in \(name)")
                XCTAssertFalse(tree.contains("Permission Alert"))
                if let audit = environment["SCREENSHOT_HIERARCHY"] {
                    let folder = URL(fileURLWithPath: audit).appendingPathComponent("\(device)/\(language)")
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try tree.write(to: folder.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
                }
            }
        }
    }

    @discardableResult
    func waitForLabel(_ label: String) throws -> String {
        let deadline = Date().addingTimeInterval(25)
        var tree = ""
        repeat {
            tree = try drive(["snapshot", "-i"])
            if tree.contains(identifier) && tree.localizedCaseInsensitiveContains(label) { return tree }
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        } while Date() < deadline
        throw NSError(domain: "AppStoreScreenshots", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Missing \(label) in \(identifier)\n\(tree.prefix(1800))"
        ])
    }

    func element(_ label: String) throws -> String {
        let tree = try waitForLabel(label)
        let matches = tree.split(separator: "\n").filter { line in
            line.split(separator: "\"", omittingEmptySubsequences: false).dropFirst().first.map(String.init) == label
        }
        let target = try XCTUnwrap(matches.first(where: { $0.contains("[button]") }) ?? matches.first {
            !$0.contains("[application]") && !$0.hasPrefix("@e1 ")
        }, "No control for \(label)")
        return String(try XCTUnwrap(target.split(separator: " ").first))
    }

    func tap(_ label: String) throws {
        let ref = try element(label)
        do {
            try drive(["press", ref, "--settle"])
        } catch {
            let message = error.localizedDescription
            guard message.contains("Not dispatched"), message.contains("covered by another visible element"),
                  message.contains("\"\(label)\"") else { throw error }
            let json = try drive(["snapshot", "-i", "--json"])
            let result = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
            let data = result?["data"] as? [String: Any]
            let nodes = data?["nodes"] as? [[String: Any]]
            let controls = nodes?.filter {
                $0["hittable"] as? Bool == true && $0["label"] as? String == label &&
                    ["cell", "button"].contains($0["kind"] as? String ?? "")
            }
            guard controls?.count == 1, let frame = controls?.first?["rect"] as? [String: Double],
                  let horizontal = frame["x"], let vertical = frame["y"],
                  let width = frame["width"], let height = frame["height"] else { throw error }
            try drive(["press", String(Int(horizontal + width / 2)), String(Int(vertical + height / 2)), "--settle"])
        }
    }

    func perform(_ action: Action) throws {
        switch action {
        case .wait(let english, let japanese):
            try waitForLabel(localized(english, japanese))
        case .tap(let english, let japanese):
            let label = localized(english, japanese)
            try tap(label)
        case .press(let horizontal, let vertical):
            try drive(["press", String(horizontal), String(vertical), "--settle"])
        case .hold(let english, let japanese):
            let label = localized(english, japanese)
            try drive(["longpress", try element(label), "--settle"])
        }
    }

    enum StatusBar {
        case clear, returnLink, hardwareOverlay
    }

    func statusBar(_ data: Data) throws -> StatusBar {
        guard device == "iPhone" else { return .clear }
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let width = image.width
        let height = image.height * 55 / 1000
        let strip = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: 0, width: width, height: height)))
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        bitmap.draw(strip, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
        let stride = bitmap.bytesPerRow
        var corner = [UInt8]()
        for sampleRow in (image.height * 39 / 1000)..<height {
            let row = UnsafeBufferPointer(start: pixels.advanced(by: sampleRow * stride), count: width)
            corner.append(contentsOf: row[(width * 11 / 1000)..<(width * 135 / 1000)])
        }
        let background = Int(try XCTUnwrap(corner.sorted().dropFirst(corner.count / 2).first))
        if corner.lazy.filter({ abs(Int($0) - background) > 76 }).count > corner.count / 50 {
            return .returnLink
        }
        let island = pixels.advanced(by: image.height * 31 / 1000 * stride)
        func black(_ percent: Int) -> Bool { island[width * percent / 100] < 8 }
        if !black(32) && !black(68) && [40, 46, 50, 58, 61].allSatisfy(black) {
            return .hardwareOverlay
        }
        return .clear
    }

    func capture(_ name: String, stageScene: () throws -> Void) throws {
        try stageScene()
        var reopened = false
        for attempt in 1...6 {
            let pending = directory.appendingPathComponent(".\(name)-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: pending) }
            var options = ["screenshot", pending.path, "--pixel-density", device == "iPhone" ? "3" : "2"]
            if device != "Watch" { options.append("--normalize-status-bar") }
            try drive(options)
            let data = try Data(contentsOf: pending)
            switch try statusBar(data) {
            case .clear:
                break
            case .returnLink:
                guard !reopened, attempt < 6 else { return XCTFail("Previous app still visible on \(name)") }
                print("Reopening \(name) to clear the previous app link")
                try drive(["home"])
                try stageScene()
                reopened = true
                continue
            case .hardwareOverlay:
                guard attempt < 6 else { return XCTFail("Simulator kept drawing its hardware overlay on \(name)") }
                print("Waiting for the simulator overlay to clear on \(name)")
                try drive(["wait", "stable", "500", "30000"])
                let stage = try XCTUnwrap(stages[name])
                let tree = try waitForLabel(localized(stage.english, stage.japanese))
                guard tree.contains(identifier) else { return XCTFail("Unexpected foreground app for \(name)") }
                continue
            }
            XCTAssertGreaterThan(data.count, device == "Watch" ? 2000 : 10000)
            if device == "Watch" {
                try writeWatch(watchImage(data), named: name)
            } else {
                try data.write(to: directory.appendingPathComponent("\(name).png"), options: .atomic)
            }
            return
        }
    }
}

private extension AppStoreScreenshots {
    var watchFromHost: Bool {
        device == "Watch" && environment["WATCH_SCREENSHOT_SOURCE"] == "simctl"
    }

    func watchImage(_ data: Data) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let size = (image.width, image.height)
        guard size == (416, 496) || size == (422, 514) else {
            throw NSError(domain: "WatchCapture", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Unexpected Watch size \(size)"
            ])
        }
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let pixels = try XCTUnwrap(CGContext(
            data: nil, width: size.0, height: size.1, bitsPerComponent: 8, bytesPerRow: size.0 * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let bounds = CGRect(x: 0, y: 0, width: size.0, height: size.1)
        pixels.setFillColor(CGColor(gray: 0, alpha: 1))
        pixels.fill(bounds)
        pixels.draw(image, in: bounds)
        return try XCTUnwrap(pixels.makeImage())
    }

    func writeWatch(_ image: CGImage, named name: String) throws {
        let data = NSMutableData()
        let file = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(file, image, nil)
        guard CGImageDestinationFinalize(file) else { throw CocoaError(.fileWriteUnknown) }
        try (data as Data).write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
    }

    func captureWatch(_ name: String, arguments: [String], anchor: String) throws {
        guard watchFromHost, identifier.hasSuffix(".watchkitapp") else { throw CocoaError(.executableRuntimeMismatch) }
        let udid = try XCTUnwrap(environment["UDID"])
        let path = try drive(["simctl", "get_app_container", udid, identifier, "app"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let bundle = try XCTUnwrap(Bundle(path: path))
        guard bundle.bundleIdentifier == identifier,
              bundle.object(forInfoDictionaryKey: "AtelierScreenshotBuild") as? Bool == true,
              bundle.object(forInfoDictionaryKey: "WKWatchOnly") as? Bool == true,
              bundle.object(forInfoDictionaryKey: "CFBundleSupportedPlatforms") as? [String] == ["WatchSimulator"]
        else { throw CocoaError(.executableRuntimeMismatch) }
        try drive(["simctl", "launch", "--terminate-running-process", udid, identifier] + arguments)
        let pending = directory.appendingPathComponent(".\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: pending) }
        let start = ProcessInfo.processInfo.systemUptime
        var previous: Data?
        func canonical(_ text: String) -> String {
            text.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        while ProcessInfo.processInfo.systemUptime - start < 30 {
            try drive(["simctl", "io", udid, "screenshot", "--mask=ignored", pending.path])
            let frame = try Data(contentsOf: pending)
            if frame == previous, ProcessInfo.processInfo.systemUptime - start >= 1 {
                let image = try watchImage(frame)
                let request = VNRecognizeTextRequest()
                request.recognitionLanguages = language == "ja" ? ["ja-JP", "en-US"] : ["en-US"]
                request.usesLanguageCorrection = false
                try VNImageRequestHandler(cgImage: image).perform([request])
                let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                let matches = lines.map(canonical).contains { $0 == canonical(anchor) }
                if matches {
                    try writeWatch(image, named: name)
                    if let audit = environment["SCREENSHOT_HIERARCHY"] {
                        let folder = URL(fileURLWithPath: audit).appendingPathComponent("Watch/\(language)")
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try lines.joined(separator: "\n").write(
                            to: folder.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8
                        )
                    }
                    print("Verified Watch/\(language)/\(name) · \(anchor)")
                    return
                }
            }
            previous = frame
            Thread.sleep(forTimeInterval: 0.35)
        }
        XCTFail("No stable Watch display showing \(anchor) for \(name)")
    }
}

let suite = XCTestSuite(forTestCaseClass: AppStoreScreenshots.self)
suite.run()
guard let result = suite.testRun,
      result.executionCount == 1, result.hasSucceeded, result.skipCount == 0 else { exit(1) }
