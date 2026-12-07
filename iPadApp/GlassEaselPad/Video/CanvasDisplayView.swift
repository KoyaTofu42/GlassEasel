// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import AVFoundation
import GlassEaselProtocol
import SwiftUI
import UIKit

/// Hardware-backed `AVSampleBufferDisplayLayer` host view for zero-copy low-latency canvas display.
struct CanvasDisplayView: UIViewRepresentable {
    let decoder: VideoDecoder
    let fitMode: StreamFitMode

    func makeUIView(context: Context) -> SampleBufferHostView {
        let view = SampleBufferHostView()
        view.backgroundColor = .black
        view.displayLayer.videoGravity = (fitMode == .aspectFill) ? .resizeAspectFill : .resizeAspect
        decoder.attach(layer: view.displayLayer)
        return view
    }

    func updateUIView(_ uiView: SampleBufferHostView, context: Context) {
        uiView.displayLayer.videoGravity = (fitMode == .aspectFill) ? .resizeAspectFill : .resizeAspect
    }
}

final class SampleBufferHostView: UIView {
    override class var layerClass: AnyClass {
        AVSampleBufferDisplayLayer.self
    }

    var displayLayer: AVSampleBufferDisplayLayer {
        // Safe because `layerClass` returns `AVSampleBufferDisplayLayer.self`.
        layer as! AVSampleBufferDisplayLayer
    }
}
