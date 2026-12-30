import AppKit
import SwiftUI
import RecapultUI

@main
@MainActor
struct OnboardingSnapshot {
    static func main() throws {
        let outputDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: "preview-output")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let steps: [OnboardingStep] = [.welcome, .whisperDownload, .aiDownload, .landing]

        for step in steps {
            let appModel = AppModel(machineProfile: MachineProfile(memoryGB: 16, freeDiskGB: 128))
            if step == .landing {
                appModel.selectedAssistantModelID = appModel.recommendedAssistantModel?.id
            }
            let view = OnboardingView(appModel: appModel, previewStep: step)
                .frame(width: 1280, height: 820)

            let renderer = ImageRenderer(content: view)
            renderer.scale = 2

            guard let image = renderer.nsImage,
                  let tiffData = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiffData),
                  let pngData = bitmap.representation(using: .png, properties: [:]) else {
                throw SnapshotError.renderFailed(step)
            }

            let fileURL = outputDir.appending(path: "\(step.title.lowercased().replacingOccurrences(of: " ", with: "-")).png")
            try pngData.write(to: fileURL)
            print(fileURL.path())
        }

        // Main screens. These need a real window: scroll views and text editors
        // come out blank with ImageRenderer.
        _ = NSApplication.shared
        for tab in DemoTab.allCases {
            let appModel = AppModel(machineProfile: MachineProfile(memoryGB: 16, freeDiskGB: 128))
            appModel.selectedAssistantModelID = appModel.recommendedAssistantModel?.id
            let size = NSRect(x: 0, y: 0, width: 1280, height: 820)
            let host = NSHostingView(rootView: OnboardingView(appModel: appModel, demoTab: tab))
            host.frame = size
            let window = NSWindow(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .aqua)
            window.contentView = host
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                throw SnapshotError.renderFailed(.landing)
            }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let pngData = bitmap.representation(using: .png, properties: [:]) else {
                throw SnapshotError.renderFailed(.landing)
            }
            let fileURL = outputDir.appending(path: "\(tab.rawValue).png")
            try pngData.write(to: fileURL)
            print(fileURL.path())
        }
    }
}

enum SnapshotError: Error {
    case renderFailed(OnboardingStep)
}
