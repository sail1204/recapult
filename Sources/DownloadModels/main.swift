// Run once during development: swift run DownloadModels [base|small|medium]
// Downloads WhisperKit CoreML models to ~/Library/Application Support/huggingface/…
// so the app skips the download screen on every rebuild.

import Foundation
import WhisperKit

let variants: [String: String] = [
    "base":   "openai_whisper-base",
    "small":  "openai_whisper-small",
    "medium": "openai_whisper-medium",
]

let requested: [String] = {
    let args = CommandLine.arguments.dropFirst().map { $0.lowercased() }
    return args.isEmpty ? ["small"] : args
}()

let unknown = requested.filter { variants[$0] == nil }
if !unknown.isEmpty {
    print("Unknown model(s): \(unknown.joined(separator: ", "))")
    print("Usage: swift run DownloadModels [base] [small] [medium]")
    exit(1)
}

func destinationExists(_ variant: String) -> Bool {
    guard let appSupport = FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask).first else { return false }
    let url = appSupport
        .appendingPathComponent("huggingface/models/argmaxinc/whisperkit-coreml")
        .appendingPathComponent(variant)
    return FileManager.default.fileExists(atPath: url.path())
}

for key in requested {
    let variant = variants[key]!

    if destinationExists(variant) {
        print("✓ \(variant) already on disk — skipping")
        continue
    }

    print("⬇︎  Downloading \(variant)…")

    do {
        let dest = try await WhisperKit.download(
            variant: variant,
            progressCallback: { progress in
                let pct = Int(progress.fractionCompleted * 100)
                let speedStr: String = {
                    guard let bps = progress.throughput, bps > 0 else { return "" }
                    let mbps = Double(bps) / 1_048_576
                    return mbps >= 1
                        ? String(format: "  %.1f MB/s", mbps)
                        : String(format: "  %.0f KB/s", mbps * 1024)
                }()
                let etaStr: String = {
                    guard let eta = progress.estimatedTimeRemaining, eta > 0 else { return "" }
                    return eta >= 60
                        ? String(format: "  %dm %ds left", Int(eta) / 60, Int(eta) % 60)
                        : String(format: "  %ds left", Int(eta))
                }()
                print("\r  \(pct)%\(speedStr)\(etaStr)          ", terminator: "")
                fflush(stdout)
            }
        )
        print("\n✓ Saved to \(dest.path())")
    } catch {
        print("\n✗ Failed: \(error.localizedDescription)")
        exit(1)
    }
}

print("\nDone. Rebuild and launch the app — download screens will be skipped.")
