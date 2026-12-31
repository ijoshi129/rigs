import SwiftUI
import UIKit

// MARK: - 6. Genie

/// Draws a full-screen picture into a small target, or out of it, through a
/// Metal distortion shader (`Genie.metal`): the mesh really bends.
struct GenieEffect: ViewModifier, @preconcurrency Animatable {
    /// 0 is the flat panel, 1 is gone into the target.
    var progress: Double
    /// Where it goes, in the panel's own coordinates.
    let target: CGRect
    /// The panel's size, in points.
    let size: CGSize

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content
            .distortionEffect(
                ShaderLibrary.genie(
                    .float2(size),
                    .float3(target.midX, target.midY, max(24, min(target.width, 140))),
                    .float(progress)
                ),
                maxSampleOffset: size,
                isEnabled: progress > 0.0005
            )
            .opacity(progress > 0.9 ? max(0, (1 - progress) / 0.1) : 1)
    }
}

/// Stills for the genie to bend. Neither direction puts a shader on live
/// controls: the shader only draws views SwiftUI renders itself, and a
/// picture leaves the real screen free to take touches.
@MainActor
enum WindowSnapshot {
    private static var window: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow ?? scenes.first?.keyWindow
    }

    /// The whole window as it is on screen now.
    static func take() -> UIImage? {
        guard let window else { return nil }
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
    }

    /// A view that is not on screen yet, drawn at full-screen size inside the safe area.
    static func render(_ view: some View) -> UIImage? {
        guard let window else { return nil }
        let insets = window.safeAreaInsets
        let renderer = ImageRenderer(content: view
            .padding(.top, insets.top).padding(.bottom, insets.bottom)
            .frame(width: window.bounds.width, height: window.bounds.height)
            .background(Theme.background)
            .environment(\.colorScheme, .dark))
        renderer.scale = window.screen.scale
        return renderer.uiImage
    }
}

/// A picture of a panel, drawn out of its row (`opening`) or into it.
struct GenieGhost: View {
    let image: UIImage
    let target: CGRect
    var opening = false
    let onDone: () -> Void
    @State private var progress: Double

    init(image: UIImage, target: CGRect, opening: Bool = false, onDone: @escaping () -> Void) {
        self.image = image
        self.target = target
        self.opening = opening
        self.onDone = onDone
        _progress = State(initialValue: opening ? 1 : 0)
    }

    var body: some View {
        GeometryReader { geo in
            Image(uiImage: image)
                .resizable()
                // A rim, so the bending sheet reads against the dark screen behind it.
                .overlay(Rectangle().strokeBorder(Theme.controlBorder, lineWidth: 2))
                .modifier(GenieEffect(progress: progress, target: target, size: geo.size))
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            withAnimation(opening ? .easeOut(duration: Motion.genieDuration) : .easeIn(duration: Motion.genieDuration)) {
                progress = opening ? 0 : 1
            } completion: { onDone() }
        }
    }
}
