import AppKit
import Foundation
import FastyUI

// Renders Fasty's UI gallery (every screen and state, light and dark) or the app icon set.
//
//   swift run fasty-gallery [output-dir]          → PNGs and index.html (default build/gallery)
//   swift run fasty-gallery --iconset <dir>       → AppIcon.iconset for iconutil
//   swift run fasty-gallery --install <dir>       → the picture behind the install window
MainActor.assumeIsolated {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let args = Array(CommandLine.arguments.dropFirst())
    do {
        if args.first == "--placement-check" {
            // Where the island sits on this Mac's screens, without showing it.
            let model = AppModel(settings: AppSettings())
            for line in IslandController.placementReport(model: model) { print(line) }
        } else if args.first == "--stage", args.count >= 2 {
            // Only what is drawn on the screen, to judge its look quickly.
            try FastyGallery.renderStage(to: URL(fileURLWithPath: args[1]))
        } else if args.first == "--install", args.count >= 2 {
            try FastyGallery.renderInstall(to: URL(fileURLWithPath: args[1]))
        } else if args.first == "--iconset", args.count >= 2 {
            try FastyGallery.renderIconSet(to: URL(fileURLWithPath: args[1]))
            print("wrote \(args[1])")
        } else {
            let dir = URL(fileURLWithPath: args.first ?? "build/gallery")
            let shots = try FastyGallery.renderAll(to: dir)
            print("wrote \(shots.count) images and index.html to \(dir.path)")
        }
    } catch {
        FileHandle.standardError.write(Data("fasty-gallery: \(error)\n".utf8))
        exit(1)
    }
}
