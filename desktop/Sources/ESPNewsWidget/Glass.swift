//
//  Glass.swift — the blur behind the shell.
//
//  SwiftUI's materials blur what is inside the same window. This window is
//  transparent and sits on the wallpaper, so the blur has to come from AppKit:
//  an NSVisualEffectView that blends with whatever is behind the window.
//

import AppKit
import SwiftUI

struct GlassBackground: NSViewRepresentable {

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        // The app is an accessory at the desktop level and is never the active
        // app. The default state follows the window, which would turn the blur
        // into a flat grey here.
        view.state = .active
        // Dark whatever the system appearance is. The text on it is white.
        view.appearance = NSAppearance(named: .vibrantDark)
        // A SwiftUI clipShape does not clip a behind-window blur, because the
        // window server draws it. The mask image is the supported way to round it.
        view.maskImage = Self.mask(radius: Theme.shellRadius)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}

    /// A rounded square that stretches from its centre, so one small image
    /// masks the view at any size.
    private static func mask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
