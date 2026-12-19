import CoreHaptics
import Foundation
import UIKit

/// Plays 5.3 haptic patterns (`mai_an/haptics` `play`) through Core Haptics
/// (`CHHapticEngine`) with `playsHapticsOnly = true` so audio playback is
/// never interrupted or ducked. Falls back to `UIImpactFeedbackGenerator` on
/// hardware without Core Haptics support (e.g. Simulator).
final class HapticsPlayer {
  struct Step: Equatable {
    let primitive: String
    let scale: Float
    let delayMs: Int
  }

  private var engine: CHHapticEngine?
  private var started = false

  static func parseSteps(_ raw: [[Any]], strength: Double) -> [Step] {
    let clampedStrength = Float(max(0.05, min(1.0, strength)))
    var out: [Step] = []
    out.reserveCapacity(min(raw.count, 16))
    for item in raw.prefix(16) {
      guard item.count >= 3, let name = item[0] as? String else { continue }
      let rawScale = (item[1] as? NSNumber)?.floatValue ?? 1.0
      let scale = max(0.0, min(1.0, rawScale * clampedStrength))
      let delayMs = max(0, min(1000, (item[2] as? NSNumber)?.intValue ?? 0))
      out.append(Step(primitive: name, scale: scale, delayMs: delayMs))
    }
    return out
  }

  static func buildPatternComponents(
    steps: [Step]
  ) -> (events: [CHHapticEvent], curves: [CHHapticParameterCurve]) {
    var events: [CHHapticEvent] = []
    var curves: [CHHapticParameterCurve] = []
    var cursor: TimeInterval = 0

    for step in steps {
      cursor += TimeInterval(step.delayMs) / 1000.0
      let eff = max(0.05, min(1.0, step.scale))

      switch step.primitive {
      case "low_tick":
        events.append(transient(at: cursor, intensity: 0.38 * eff, sharpness: 0.20))
        cursor += 0.015

      case "tick":
        events.append(transient(at: cursor, intensity: 0.55 * eff, sharpness: 0.75))
        cursor += 0.015

      case "click":
        events.append(transient(at: cursor, intensity: 0.85 * eff, sharpness: 0.90))
        cursor += 0.020

      case "thud":
        events.append(transient(at: cursor, intensity: 1.00 * eff, sharpness: 0.15))
        cursor += 0.045

      case "quick_rise":
        let duration: TimeInterval = 0.055
        events.append(continuous(at: cursor, duration: duration, intensity: 0.85 * eff, sharpness: 0.55))
        curves.append(CHHapticParameterCurve(
          parameterID: .hapticIntensityControl,
          controlPoints: [
            CHHapticParameterCurve.ControlPoint(relativeTime: 0, value: 0.25),
            CHHapticParameterCurve.ControlPoint(relativeTime: duration, value: 1.0),
          ],
          relativeTime: cursor))
        curves.append(CHHapticParameterCurve(
          parameterID: .hapticSharpnessControl,
          controlPoints: [
            CHHapticParameterCurve.ControlPoint(relativeTime: 0, value: -0.20),
            CHHapticParameterCurve.ControlPoint(relativeTime: duration, value: 0.30),
          ],
          relativeTime: cursor))
        cursor += duration

      case "slow_rise":
        let duration: TimeInterval = 0.110
        events.append(continuous(at: cursor, duration: duration, intensity: 0.80 * eff, sharpness: 0.45))
        curves.append(CHHapticParameterCurve(
          parameterID: .hapticIntensityControl,
          controlPoints: [
            CHHapticParameterCurve.ControlPoint(relativeTime: 0, value: 0.20),
            CHHapticParameterCurve.ControlPoint(relativeTime: duration, value: 1.0),
          ],
          relativeTime: cursor))
        curves.append(CHHapticParameterCurve(
          parameterID: .hapticSharpnessControl,
          controlPoints: [
            CHHapticParameterCurve.ControlPoint(relativeTime: 0, value: -0.20),
            CHHapticParameterCurve.ControlPoint(relativeTime: duration, value: 0.25),
          ],
          relativeTime: cursor))
        cursor += duration

      case "quick_fall":
        let duration: TimeInterval = 0.050
        events.append(continuous(at: cursor, duration: duration, intensity: 0.75 * eff, sharpness: 0.45))
        curves.append(CHHapticParameterCurve(
          parameterID: .hapticIntensityControl,
          controlPoints: [
            CHHapticParameterCurve.ControlPoint(relativeTime: 0, value: 1.0),
            CHHapticParameterCurve.ControlPoint(relativeTime: duration, value: 0.15),
          ],
          relativeTime: cursor))
        curves.append(CHHapticParameterCurve(
          parameterID: .hapticSharpnessControl,
          controlPoints: [
            CHHapticParameterCurve.ControlPoint(relativeTime: 0, value: 0.20),
            CHHapticParameterCurve.ControlPoint(relativeTime: duration, value: -0.25),
          ],
          relativeTime: cursor))
        cursor += duration

      case "spin":
        let taps: [(TimeInterval, Float, Float)] = [
          (0.000, 0.55, 0.45),
          (0.030, 0.75, 0.65),
          (0.060, 0.90, 0.85),
        ]
        for (dt, intensity, sharpness) in taps {
          events.append(transient(at: cursor + dt, intensity: intensity * eff, sharpness: sharpness))
        }
        cursor += 0.085

      default:
        events.append(transient(at: cursor, intensity: 0.65 * eff, sharpness: 0.60))
        cursor += 0.020
      }
    }

    return (events, curves)
  }

  func play(rawSteps: [[Any]], strength: Double) -> Bool {
    let steps = Self.parseSteps(rawSteps, strength: strength)
    guard !steps.isEmpty else { return false }

    if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
      if playCoreHaptics(steps: steps) {
        return true
      }
    }
    Self.playFallback(steps: steps)
    return true
  }

  private func ensureEngine() throws -> CHHapticEngine {
    if let engine {
      if !started {
        try engine.start()
        started = true
      }
      return engine
    }
    let created = try CHHapticEngine()
    created.playsHapticsOnly = true
    created.isAutoShutdownEnabled = true
    created.stoppedHandler = { [weak self] _ in
      DispatchQueue.main.async { self?.started = false }
    }
    created.resetHandler = { [weak self] in
      DispatchQueue.main.async { self?.started = false }
    }
    try created.start()
    engine = created
    started = true
    return created
  }

  private func playCoreHaptics(steps: [Step]) -> Bool {
    let (events, curves) = Self.buildPatternComponents(steps: steps)
    guard !events.isEmpty else { return false }
    guard let pattern = try? CHHapticPattern(events: events, parameterCurves: curves) else {
      return false
    }
    for attempt in 0..<2 {
      do {
        let eng = try ensureEngine()
        let player = try eng.makePlayer(with: pattern)
        try player.start(atTime: CHHapticTimeImmediate)
        return true
      } catch {
        started = false
        if attempt == 0 {
          engine = nil
        }
      }
    }
    return false
  }

  private static func transient(at time: TimeInterval, intensity: Float, sharpness: Float) -> CHHapticEvent {
    CHHapticEvent(
      eventType: .hapticTransient,
      parameters: [
        CHHapticEventParameter(parameterID: .hapticIntensity, value: max(0.05, min(1.0, intensity))),
        CHHapticEventParameter(parameterID: .hapticSharpness, value: max(0.0, min(1.0, sharpness))),
      ],
      relativeTime: time)
  }

  private static func continuous(
    at time: TimeInterval, duration: TimeInterval, intensity: Float, sharpness: Float
  ) -> CHHapticEvent {
    CHHapticEvent(
      eventType: .hapticContinuous,
      parameters: [
        CHHapticEventParameter(parameterID: .hapticIntensity, value: max(0.05, min(1.0, intensity))),
        CHHapticEventParameter(parameterID: .hapticSharpness, value: max(0.0, min(1.0, sharpness))),
      ],
      relativeTime: time,
      duration: duration)
  }

  private static func playFallback(steps: [Step]) {
    var offsetMs = 0
    for step in steps {
      offsetMs = min(1500, offsetMs + step.delayMs)
      let (style, weight): (UIImpactFeedbackGenerator.FeedbackStyle, Float) = {
        switch step.primitive {
        case "low_tick": return (.soft, 0.75)
        case "tick": return (.light, 0.65)
        case "click": return (.rigid, 0.85)
        case "thud": return (.heavy, 1.0)
        case "quick_rise", "slow_rise": return (.medium, 0.8)
        case "quick_fall": return (.soft, 0.85)
        case "spin": return (.medium, 0.9)
        default: return (.light, 0.75)
        }
      }()
      let intensity = CGFloat(max(0.15, min(1.0, step.scale * weight)))
      let fire = {
        let gen = UIImpactFeedbackGenerator(style: style)
        gen.prepare()
        gen.impactOccurred(intensity: intensity)
      }
      if offsetMs == 0 {
        DispatchQueue.main.async(execute: fire)
      } else {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(offsetMs), execute: fire)
      }
    }
  }
}
