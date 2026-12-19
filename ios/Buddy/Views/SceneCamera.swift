import ARKit
import SwiftUI

private struct ScenePreview: UIViewRepresentable {
  let camera: ARSCNView
  func makeUIView(context: Context) -> ARSCNView { camera }
  func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

struct SceneCamera: View {
  let automatic: Bool
  let finish: (UIImage?, Int?) -> Void
  @Environment(\.scenePhase) private var phase
  @State private var camera = ARSCNView(frame: .zero)
  @State private var estimate = TargetDistance()
  @State private var distance: Int?
  @State private var message = "Move slightly sideways, then hold still."
  @State private var completed = false
  @State private var available = false
  @State private var remaining = 3
  @State private var slow = false
  @State private var lastTime: TimeInterval = -1

  var body: some View {
    VStack(spacing: 16) {
      Text(distance.map { "≈\($0) cm from camera" } ?? "Finding distance…")
        .font(.title2.bold().monospacedDigit())
      ScenePreview(camera: camera)
        .overlay {
          Image(systemName: "scope").font(.system(size: 48)).foregroundStyle(
            distance == nil ? .white : .green
          ).shadow(radius: 2)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18))
      Text(message).multilineTextAlignment(.center)
      if automatic {
        Text(remaining > 0 ? "Aim for \(remaining) s" : "Auto-capture when stable").font(
          .headline)
      }
      HStack {
        Button("Cancel") { complete(nil, nil) }
        Spacer()
        Button(distance == nil ? "Skip distance" : "Take photo") {
          if let frame = camera.session.currentFrame, ProcessInfo.processInfo.systemUptime - frame.timestamp < 0.6 {
            let skip = distance == nil
            update(frame)
            if skip || distance != nil { capture(frame) }
          }
        }.buttonStyle(.borderedProminent).disabled(!available || completed)
      }
    }.padding().interactiveDismissDisabled()
      .task {
        guard await AVCaptureDevice.requestAccess(for: .video), !Task.isCancelled else {
          message = "Allow camera access in Settings."
          return
        }
        let config = ARWorldTrackingConfiguration()
        config.isAutoFocusEnabled = true
        config.planeDetection = [.horizontal, .vertical]
        camera.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        let start = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled && !completed {
          try? await Task.sleep(for: .milliseconds(120))
          guard !Task.isCancelled, !completed else { break }
          let elapsed = ProcessInfo.processInfo.systemUptime - start
          guard let frame = camera.session.currentFrame,
            ProcessInfo.processInfo.systemUptime - frame.timestamp < 0.6
          else {
            available = false
            distance = nil
            estimate = TargetDistance()
            if elapsed > 5 { message = "Camera paused. Cancel and retry." }
            continue
          }
          slow = elapsed > 7
          available = true
          update(frame)
          remaining = max(0, 3 - Int(elapsed))
          if automatic && remaining == 0 && distance != nil {
            capture(frame)
          }
        }
      }
      .onChange(of: phase) { _, next in if next == .background { complete(nil, nil) } }
      .onDisappear { camera.session.pause() }
  }

  private func update(_ frame: ARFrame) {
    guard frame.timestamp != lastTime else { return }
    lastTime = frame.timestamp
    guard case .normal = frame.camera.trackingState else {
      estimate = TargetDistance()
      distance = nil
      switch frame.camera.trackingState {
      case .limited(.excessiveMotion): message = "Slow down and hold the phone steady."
      case .limited(.insufficientFeatures): message = "Aim at a well-lit edge or printed detail."
      default: message = "Move the phone a few centimetres sideways to start tracking."
      }
      return
    }
    let view = frame.camera.transform.inverse
    let points = (frame.rawFeaturePoints?.points ?? []).map { point -> SIMD3<Float> in
      let p = view * SIMD4<Float>(point, 1)
      return SIMD3(p.x, p.y, p.z)
    }
    func hit(_ target: ARRaycastQuery.Target) -> Float? {
      let query = frame.raycastQuery(from:CGPoint(x:0.5,y:0.5),allowing:target,alignment:.any)
      guard let result = camera.session.raycast(query).first else { return nil }
      let position = view * result.worldTransform.columns.3
      return -position.z
    }
    let plane = hit(.existingPlaneGeometry)
    let candidate = plane == nil ? hit(.estimatedPlane) : nil
    distance = estimate.update(points:points,plane:plane,estimatedPlane:candidate)
    if distance != nil {
      message = "Distance locked. Hold still."
    } else if slow {
      message = "Aim at text or an edge on the same surface. Move sideways, then pause."
    } else {
      message = "Center your target. Move slightly sideways, then hold still."
    }
  }

  private func capture(_ frame: ARFrame) {
    guard phase == .active, !completed else { return }
    let orientation: UIImage.Orientation
    switch camera.window?.windowScene?.effectiveGeometry.interfaceOrientation {
    case .landscapeLeft: orientation = .down
    case .landscapeRight: orientation = .up
    case .portraitUpsideDown: orientation = .left
    default: orientation = .right
    }
    let image = CIImage(cvPixelBuffer: frame.capturedImage)
    guard let pixels = CIContext().createCGImage(image, from: image.extent) else {
      message = "Could not capture the image. Try again."
      return
    }
    complete(UIImage(cgImage: pixels, scale: 1, orientation: orientation), distance)
  }

  private func complete(_ image: UIImage?, _ cm: Int?) {
    guard !completed else { return }
    completed = true
    camera.session.pause()
    finish(image, cm)
  }
}
