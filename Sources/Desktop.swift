import AppKit
import MetalKit
import ScreenCaptureKit

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }
}

/// One still of each screen, taken just before the show's windows appear, so the session can open on the
/// desktop and melt it. Uses the Screen Recording permission the app already holds for system audio. The images
/// go straight to GPU textures and are never written anywhere.
enum DesktopGrab {
    static func capture(screens: [NSScreen], scale: CGFloat, device: MTLDevice, timeout: Double,
                        done: @escaping ([CGDirectDisplayID: MTLTexture]) -> Void) {
        guard CGPreflightScreenCaptureAccess() else { done([:]); return }
        var finished = false
        func finish(_ r: [CGDirectDisplayID: MTLTexture]) {          // main thread only
            if finished { return }
            finished = true
            done(r)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            if !finished { NSLog("SmokeMirrors: desktop capture timed out") }
            finish([:])
        }
        let wanted: [(CGDirectDisplayID, Int, Int)] = screens.compactMap { s in
            guard let id = s.displayID else { return nil }
            let k = s.backingScaleFactor * scale
            return (id, Int((s.frame.width * k).rounded()), Int((s.frame.height * k).rounded()))
        }
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, err in
            guard let content else {
                NSLog("SmokeMirrors: desktop capture unavailable: \(String(describing: err))")
                DispatchQueue.main.async { finish([:]) }
                return
            }
            let me = content.applications.filter { $0.processID == getpid() }
            let loader = MTKTextureLoader(device: device)
            let group = DispatchGroup()
            let lock = NSLock()
            var out: [CGDirectDisplayID: MTLTexture] = [:]
            for (id, w, h) in wanted {
                guard let display = content.displays.first(where: { $0.displayID == id }) else { continue }
                let cfg = SCStreamConfiguration()
                cfg.width = w
                cfg.height = h
                cfg.showsCursor = false
                let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
                group.enter()
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { img, err in
                    defer { group.leave() }
                    guard let img else { NSLog("SmokeMirrors: desktop capture failed: \(String(describing: err))"); return }
                    // .SRGB false: keep the display-encoded values (an sRGB texture would decode them twice)
                    if let tex = try? loader.newTexture(cgImage: img, options: [
                        .SRGB: false,
                        .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
                        .textureStorageMode: NSNumber(value: MTLStorageMode.private.rawValue),
                    ]) {
                        lock.lock(); out[id] = tex; lock.unlock()
                    }
                }
            }
            group.notify(queue: .main) { finish(out) }
        }
    }
}
