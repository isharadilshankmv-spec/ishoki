// Draws Ishoki's own character, a line-drawn planet with a face, in every state the app shows, and
// writes the pictures the app and its Live Activity use. The app's earlier character was another
// author's artwork under its own licence; none of it is used or traced here. Everything is drawn from
// the numbers in this file.
//
//   swiftc -O make-ishoki-art.swift -o /tmp/make-ishoki-art && /tmp/make-ishoki-art <repository root>
//
// It writes, under <repository root>:
//   docs/images/poki-app-icon.png                              the app icon, 1024 px, full bleed
//   native/ios-app/Poki/Bear/PokiBear-<state>.png              768 px on the character's black ground
//   native/ios-app/Poki/Bear/PokiBearSmall-<state>.png         192 px, the same
//   native/ios-app/Poki/Bear/PokiBearCut-<state>.png           768 px on a clear ground (five states)
//   native/ios-app/Poki/Bear/PokiBearCutSmall-<state>.png      256 px on a clear ground
//   native/ios-app/Poki/Bear/PokiBearLids-<state>.png          256 px, clear ground, the eyes left out
//   native/ios-app/Poki/ActivityBears/ActivityBear-<pose>.png  408 px on a clear ground
//   native/ios-app/Poki/LaunchArt/LaunchBear.png               1024 by 714 px on a clear ground
//   native/ios-app/Poki/LaunchArt/LaunchBackdrop(.Dark).png    402 by 874 px, the page's own ground
// and prints the table of where the eyes are (BearEyes.table in Poki/Bear/BlinkingFace.swift).
// The file names keep the earlier ones so the code that reads them is unchanged.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func grey(_ white: CGFloat, _ alpha: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [white, white, white, alpha])! }
func hex(_ value: UInt32) -> CGColor {
  CGColor(colorSpace: space, components: [CGFloat((value >> 16) & 0xff) / 255, CGFloat((value >> 8) & 0xff) / 255, CGFloat(value & 0xff) / 255, 1])!
}

enum Mood: String, CaseIterable {
  case ready, thinking
  case onYourPhone = "on-your-phone"
  case checking
  case needsYou = "needs-you"
  case yourTurn = "your-turn"
  case done, tripped, paused
  case cantReach = "cant-reach"
  case listening, speaking, hello
}

/// The states whose eyes are open, which blink (BearEyes.table).
let blinking: [Mood] = [.hello, .ready, .thinking, .onYourPhone, .checking, .needsYou, .tripped, .cantReach, .listening, .speaking]
/// The states the home page shows large on a clear ground.
let largeCutouts: [Mood] = [.cantReach, .hello, .paused, .thinking, .tripped]
/// The Live Activity's poses and the state each one draws.
let poses: [(String, Mood)] = [("checking", .checking), ("done", .done), ("needs", .needsYou), ("paused", .paused), ("phone", .onYourPhone),
                               ("ready", .ready), ("thinking", .thinking), ("tripped", .tripped), ("turn", .yourTurn)]

enum Ground {
  /// The character's own black square (the night grey asleep).
  case tile
  /// Nothing behind it. Every white line carries a black edge and the planet is a black disc, so the
  /// picture reads on a light page and on a dark one.
  case clear
}

/// One picture. Lengths are in units of the planet's radius (to the middle of its outline) from the
/// planet's centre, with y pointing down; the proportions are measured from the mark of the owner's companion app.
struct Picture {
  var mood: Mood
  var ground: Ground
  var eyes = true
  /// The app icon's own layout: the stars out toward the corners, as on the companion app's mark. Everywhere
  /// else they sit closer in, so a round frame cuts nothing.
  var icon = false
  /// The planet's centre and radius in pixels.
  var centre: CGPoint
  var radius: CGFloat

  static let outline: CGFloat = 0.147
  static let ringWidth: CGFloat = 0.121
  static let ringA: CGFloat = 1.722
  static let ringB: CGFloat = 0.517
  static let ringTilt: CGFloat = -19.7 * .pi / 180
  /// The black edge round a white line on a clear ground, and the gap the ring cuts in the outline.
  static let edge: CGFloat = 0.075
  static let eyeWidth: CGFloat = 0.199
  static let eyeHeight: CGFloat = 0.587
  static let eyeAcross: CGFloat = 0.281
  static let eyeUp: CGFloat = -0.138
  /// Where the larger star sits, and in its place the state's own sign; and the smaller star.
  var sign: CGPoint { icon ? CGPoint(x: 1.359, y: -1.285) : CGPoint(x: 1.0, y: -1.33) }
  var smallStar: CGPoint { icon ? CGPoint(x: -1.363, y: 1.298) : CGPoint(x: -1.12, y: 1.16) }

  /// White; a quiet grey asleep. Opaque, so lines that overlap do not show where they meet.
  var ink: CGColor { grey(mood == .paused ? 0.64 : 1) }
  var black: CGColor { ground == .tile && mood == .paused ? hex(0x1C1C1E) : grey(0) }

  func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: centre.x + x * radius, y: centre.y + y * radius) }
  func length(_ value: CGFloat) -> CGFloat { value * radius }

  /// Each eye's box in pixels, for the table of eyes.
  var eyeBoxes: [CGRect] {
    Self.eyeShapes(mood).map { eye in
      let c = point(eye.centre.x, eye.centre.y)
      let w = max(length(eye.size.width) * 1.5, length(0.30)), h = max(length(eye.size.height) * 1.36, length(0.30))
      return CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
    }
  }

  enum EyeKind { case pill, round, cross, smile, shut, dot }
  struct Eye { var kind: EyeKind; var centre: CGPoint; var size: CGSize }

  static func eyeShapes(_ mood: Mood) -> [Eye] {
    func pair(_ kind: EyeKind, dx: CGFloat = 0, dy: CGFloat = 0, width: CGFloat = eyeWidth, height: CGFloat = eyeHeight, right: CGFloat? = nil) -> [Eye] {
      [Eye(kind: kind, centre: CGPoint(x: -eyeAcross + dx, y: eyeUp + dy), size: CGSize(width: width, height: height)),
       Eye(kind: kind, centre: CGPoint(x: eyeAcross + dx, y: eyeUp + dy + (right.map { (height - $0) / 2 } ?? 0)), size: CGSize(width: width, height: right ?? height))]
    }
    switch mood {
    case .ready, .yourTurn, .listening, .speaking: return pair(.pill)
    case .hello: return pair(.pill, dy: -0.05)
    case .thinking: return pair(.pill, dx: 0.08, dy: -0.13, height: 0.5)
    case .onYourPhone: return pair(.pill, dy: 0.13, height: 0.44)
    case .checking: return pair(.pill, dx: 0.05, right: 0.32)
    case .needsYou: return pair(.round, width: 0.36, height: 0.36)
    case .done: return pair(.smile, dy: 0.06, width: 0.34, height: 0.2)
    case .tripped: return pair(.cross, dy: 0.03, width: 0.3, height: 0.3)
    case .paused: return pair(.shut, dy: 0.1, width: 0.3, height: 0.1)
    case .cantReach: return pair(.dot, dy: 0.02, width: 0.2, height: 0.2)
    }
  }

  func draw(in c: CGContext) {
    let r = radius
    let outer = r * (1 + Self.outline / 2)
    c.setLineCap(.round)
    c.setLineJoin(.round)

    if ground == .clear {
      c.setFillColor(black)
      c.fillEllipse(in: CGRect(x: centre.x - outer - length(Self.edge), y: centre.y - outer - length(Self.edge),
                                width: 2 * (outer + length(Self.edge)), height: 2 * (outer + length(Self.edge))))
    }

    // The ring's far half, behind the planet: drawn everywhere but under the planet.
    c.saveGState()
    let keepOut = outer + length(Self.edge)
    c.addRect(CGRect(x: -4096, y: -4096, width: 16384, height: 16384))
    c.addEllipse(in: CGRect(x: centre.x - keepOut, y: centre.y - keepOut, width: 2 * keepOut, height: 2 * keepOut))
    c.clip(using: .evenOdd)
    ring(c, from: .pi - 0.08, to: 2 * .pi + 0.08, edged: ground == .clear)
    c.restoreGState()

    // The planet's outline.
    c.setStrokeColor(ink)
    c.setLineWidth(length(Self.outline))
    c.strokeEllipse(in: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))

    // The ring's near half, in front: its black edge cuts the outline where they cross.
    ring(c, from: 0, to: .pi, edged: true)

    if eyes { for eye in Self.eyeShapes(mood) { draw(eye, in: c) } }
    mouth(c)
    sign(c)
    if !hasSign { star(c, at: point(sign.x, sign.y), size: length(0.216)) }
    star(c, at: point(smallStar.x, smallStar.y), size: length(0.117))
  }

  /// Part of the ring, as an arc of its tilted ellipse: 0 to pi is the half nearer the viewer.
  private func ring(_ c: CGContext, from: CGFloat, to: CGFloat, edged: Bool) {
    let path = CGMutablePath()
    let steps = 96
    for i in 0...steps {
      let t = from + (to - from) * CGFloat(i) / CGFloat(steps)
      let x = Self.ringA * cos(t), y = Self.ringB * sin(t)
      let p = point(x * cos(Self.ringTilt) - y * sin(Self.ringTilt), x * sin(Self.ringTilt) + y * cos(Self.ringTilt))
      if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
    }
    c.saveGState()
    c.setLineCap(.butt)
    // Out of reach: the ring is broken into pieces.
    let dashes: [CGFloat] = mood == .cantReach ? [length(0.34), length(0.3)] : []
    if edged {
      c.setStrokeColor(black)
      c.setLineWidth(length(Self.ringWidth + 2 * Self.edge))
      c.setLineDash(phase: 0, lengths: [])
      c.addPath(path)
      c.strokePath()
    }
    c.setStrokeColor(ink)
    c.setLineWidth(length(Self.ringWidth))
    c.setLineDash(phase: length(0.1), lengths: dashes)
    if !dashes.isEmpty { c.setLineCap(.round) }
    c.addPath(path)
    c.strokePath()
    c.restoreGState()
  }

  private func draw(_ eye: Eye, in c: CGContext) {
    let centre = point(eye.centre.x, eye.centre.y)
    let w = length(eye.size.width), h = length(eye.size.height)
    c.setFillColor(ink)
    c.setStrokeColor(ink)
    switch eye.kind {
    case .pill, .round, .dot:
      let box = CGRect(x: centre.x - w / 2, y: centre.y - h / 2, width: w, height: h)
      c.addPath(CGPath(roundedRect: box, cornerWidth: min(w, h) / 2, cornerHeight: min(w, h) / 2, transform: nil))
      c.fillPath()
    case .cross:
      c.setLineWidth(length(0.12))
      for sign in [CGFloat(1), -1] {
        c.move(to: CGPoint(x: centre.x - w / 2, y: centre.y - sign * h / 2))
        c.addLine(to: CGPoint(x: centre.x + w / 2, y: centre.y + sign * h / 2))
      }
      c.strokePath()
    case .smile:
      // A closed, happy eye: an arch.
      c.setLineWidth(length(0.125))
      c.move(to: CGPoint(x: centre.x - w / 2, y: centre.y + h / 2))
      c.addQuadCurve(to: CGPoint(x: centre.x + w / 2, y: centre.y + h / 2), control: CGPoint(x: centre.x, y: centre.y - h * 1.35))
      c.strokePath()
    case .shut:
      // Asleep: a short line, a little bowed.
      c.setLineWidth(length(0.11))
      c.move(to: CGPoint(x: centre.x - w / 2, y: centre.y))
      c.addQuadCurve(to: CGPoint(x: centre.x + w / 2, y: centre.y), control: CGPoint(x: centre.x, y: centre.y + h * 1.3))
      c.strokePath()
    }
  }

  private func mouth(_ c: CGContext) {
    c.setStrokeColor(ink)
    c.setFillColor(ink)
    c.setLineWidth(length(0.095))
    switch mood {
    case .hello:
      c.move(to: point(-0.2, 0.24))
      c.addQuadCurve(to: point(0.2, 0.24), control: point(0, 0.47))
      c.strokePath()
    case .speaking:
      c.fillEllipse(in: CGRect(x: centre.x - length(0.125), y: centre.y + length(0.2), width: length(0.25), height: length(0.21)))
    case .tripped:
      c.move(to: point(-0.24, 0.33))
      c.addLine(to: point(-0.12, 0.25)); c.addLine(to: point(0, 0.33)); c.addLine(to: point(0.12, 0.25)); c.addLine(to: point(0.24, 0.33))
      c.strokePath()
    case .cantReach:
      c.move(to: point(-0.16, 0.33))
      c.addQuadCurve(to: point(0.16, 0.33), control: point(0, 0.18))
      c.strokePath()
    default: break
    }
  }

  var hasSign: Bool {
    switch mood {
    case .ready, .hello, .tripped, .cantReach: false
    default: true
    }
  }

  /// The state's sign beside the planet. On a clear ground it is drawn twice: wider in black, then in white.
  private func sign(_ c: CGContext) {
    guard hasSign else { return }
    let passes: [(CGColor, CGFloat)] = ground == .clear ? [(black, length(2 * Self.edge)), (ink, 0)] : [(ink, 0)]
    let o = sign
    for (colour, extra) in passes {
      c.setStrokeColor(colour)
      c.setFillColor(colour)
      func stroke(_ width: CGFloat, _ build: () -> Void) { c.setLineWidth(length(width) + extra); build(); c.strokePath() }
      func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
        let p = point(o.x + x, o.y + y), rr = length(radius) + extra / 2
        c.fillEllipse(in: CGRect(x: p.x - rr, y: p.y - rr, width: 2 * rr, height: 2 * rr))
      }
      switch mood {
      case .thinking:
        dot(-0.3, 0.06, 0.09); dot(0, -0.04, 0.105); dot(0.32, -0.14, 0.12)
      case .onYourPhone:
        // A small phone.
        let p = point(o.x - 0.19, o.y - 0.31)
        stroke(0.085) { c.addPath(CGPath(roundedRect: CGRect(x: p.x, y: p.y, width: length(0.38), height: length(0.62)), cornerWidth: length(0.1), cornerHeight: length(0.1), transform: nil)) }
        stroke(0.07) { c.move(to: point(o.x - 0.05, o.y + 0.18)); c.addLine(to: point(o.x + 0.05, o.y + 0.18)) }
      case .checking:
        // A magnifying glass.
        let p = point(o.x - 0.06, o.y - 0.06)
        stroke(0.09) { c.addEllipse(in: CGRect(x: p.x - length(0.18), y: p.y - length(0.18), width: length(0.36), height: length(0.36))) }
        stroke(0.1) { c.move(to: point(o.x + 0.09, o.y + 0.09)); c.addLine(to: point(o.x + 0.27, o.y + 0.27)) }
      case .needsYou:
        stroke(0.13) { c.move(to: point(o.x, o.y - 0.25)); c.addLine(to: point(o.x, o.y + 0.03)) }
        dot(0, 0.28, 0.075)
      case .yourTurn:
        // A spot to tap.
        dot(0, 0, 0.085)
        stroke(0.075) { let p = point(o.x, o.y); c.addEllipse(in: CGRect(x: p.x - length(0.24), y: p.y - length(0.24), width: length(0.48), height: length(0.48))) }
      case .done:
        stroke(0.115) { c.move(to: point(o.x - 0.24, o.y + 0.02)); c.addLine(to: point(o.x - 0.07, o.y + 0.19)); c.addLine(to: point(o.x + 0.26, o.y - 0.18)) }
      case .paused:
        for (x, y, s) in [(CGFloat(-0.16), CGFloat(0.12), CGFloat(0.13)), (0.17, -0.14, 0.1)] {
          stroke(0.07) {
            c.move(to: point(o.x + x - s, o.y + y - s)); c.addLine(to: point(o.x + x + s, o.y + y - s))
            c.addLine(to: point(o.x + x - s, o.y + y + s)); c.addLine(to: point(o.x + x + s, o.y + y + s))
          }
        }
      case .listening, .speaking:
        // Sound, spreading up and to the right.
        let origin = point(o.x - 0.36, o.y + 0.3)
        for (i, rr) in [CGFloat(0.2), 0.4, 0.6].enumerated() where mood == .listening || i < 2 {
          stroke(0.085) { c.addArc(center: origin, radius: length(rr), startAngle: -80 * .pi / 180, endAngle: -10 * .pi / 180, clockwise: false) }
        }
      default: break
      }
    }
  }

  /// A four-pointed star, its sides drawn in toward the middle.
  private func star(_ c: CGContext, at p: CGPoint, size s: CGFloat) {
    let path = CGMutablePath()
    let tips = [CGPoint(x: p.x, y: p.y - s), CGPoint(x: p.x + s, y: p.y), CGPoint(x: p.x, y: p.y + s), CGPoint(x: p.x - s, y: p.y)]
    path.move(to: tips[3])
    for tip in tips { path.addQuadCurve(to: tip, control: CGPoint(x: p.x + (path.currentPoint.x + tip.x - 2 * p.x) * 0.09, y: p.y + (path.currentPoint.y + tip.y - 2 * p.y) * 0.09)) }
    path.closeSubpath()
    if ground == .clear {
      c.setStrokeColor(black)
      c.setLineWidth(length(2 * Self.edge))
      c.addPath(path)
      c.strokePath()
    }
    c.setFillColor(ink)
    c.addPath(path)
    c.fillPath()
  }
}

func canvas(_ width: Int, _ height: Int, opaque: CGColor?) -> CGContext {
  let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: (opaque == nil ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)!
  // y down, as the design's numbers are.
  c.translateBy(x: 0, y: CGFloat(height))
  c.scaleBy(x: 1, y: -1)
  c.setShouldAntialias(true)
  c.interpolationQuality = .high
  if let opaque { c.setFillColor(opaque); c.fill(CGRect(x: 0, y: 0, width: width, height: height)) }
  return c
}

func write(_ c: CGContext, _ path: String) {
  let url = URL(fileURLWithPath: path)
  try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  guard let image = c.makeImage(), let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { fatalError("cannot write \(path)") }
  CGImageDestinationAddImage(out, image, nil)
  guard CGImageDestinationFinalize(out) else { fatalError("cannot write \(path)") }
}

/// A square picture drawn four times as large and scaled down, so thin lines stay even at 192 px.
func square(_ mood: Mood, _ ground: Ground, side: Int, radius: CGFloat, eyes: Bool = true, icon: Bool = false) -> (CGContext, Picture) {
  let over = side >= 768 ? 2 : 4
  let big = CGFloat(side * over)
  // A touch below the middle, so the sign above the planet has the same room as the star below it.
  let picture = Picture(mood: mood, ground: ground, eyes: eyes, icon: icon, centre: CGPoint(x: big / 2, y: big * (icon ? 0.5 : 0.515)), radius: radius * big)
  let large = canvas(side * over, side * over, opaque: ground == .tile ? picture.black : nil)
  picture.draw(in: large)
  let small = canvas(side, side, opaque: ground == .tile ? picture.black : nil)
  // Both canvases are flipped, so the copy is flipped back as it is drawn.
  small.saveGState()
  small.translateBy(x: 0, y: CGFloat(side)); small.scaleBy(x: 1, y: -1)
  small.draw(large.makeImage()!, in: CGRect(x: 0, y: 0, width: side, height: side))
  small.restoreGState()
  return (small, picture)
}

guard CommandLine.arguments.count == 2 else { FileHandle.standardError.write("usage: make-ishoki-art <repository root>\n".data(using: .utf8)!); exit(2) }
let root = CommandLine.arguments[1]
let app = "\(root)/native/ios-app/Poki"

/// The planet's radius as a share of the picture's side. On the icon the ring nearly reaches the
/// edges; in the app's own pictures everything stays inside the circle a round frame leaves.
let iconRadius: CGFloat = 0.262, tileRadius: CGFloat = 0.236, clearRadius: CGFloat = 0.236

// The icon: the greeting face, larger than on the companion app's mark and smiling, so the two apps can be told apart.
write(square(.hello, .tile, side: 1024, radius: iconRadius, icon: true).0, "\(root)/docs/images/poki-app-icon.png")
for mood in Mood.allCases {
  write(square(mood, .tile, side: 768, radius: tileRadius).0, "\(app)/Bear/PokiBear-\(mood.rawValue).png")
  write(square(mood, .tile, side: 192, radius: tileRadius).0, "\(app)/Bear/PokiBearSmall-\(mood.rawValue).png")
  write(square(mood, .clear, side: 256, radius: clearRadius).0, "\(app)/Bear/PokiBearCutSmall-\(mood.rawValue).png")
}
for mood in largeCutouts { write(square(mood, .clear, side: 768, radius: clearRadius).0, "\(app)/Bear/PokiBearCut-\(mood.rawValue).png") }
print("    static let table: [PokiMood: [CGRect]] = [")
for mood in blinking {
  let (lids, picture) = square(mood, .clear, side: 256, radius: clearRadius, eyes: false)
  write(lids, "\(app)/Bear/PokiBearLids-\(mood.rawValue).png")
  let side = CGFloat(256 * 4)
  let boxes = picture.eyeBoxes.map { String(format: "CGRect(x: %.4f, y: %.4f, width: %.4f, height: %.4f)", $0.minX / side, $0.minY / side, $0.width / side, $0.height / side) }
  let name = mood.rawValue.split(separator: "-").enumerated().map { $0.offset == 0 ? String($0.element) : $0.element.prefix(1).uppercased() + $0.element.dropFirst() }.joined()
  print("        .\(name): [\(boxes.joined(separator: ", "))],")
}
print("    ]")
for (pose, mood) in poses { write(square(mood, .clear, side: 408, radius: clearRadius).0, "\(app)/ActivityBears/ActivityBear-\(pose).png") }

// The launch screen: the planet rising over the bottom edge, which cuts its lowest part.
do {
  let c = canvas(1024, 714, opaque: nil)
  Picture(mood: .ready, ground: .clear, centre: CGPoint(x: 512, y: 480), radius: 262).draw(in: c)
  write(c, "\(app)/LaunchArt/LaunchBear.png")
}
// The home page's light at rest (HomeBackdrop's `home` mesh, the middle of each row), from the page's
// own ground at the top to a soft grey along the bottom edge, in light and in dark.
for (name, stops) in [("LaunchBackdrop", [0xFCFCFC, 0xFCFCFC, 0xF7F7F7, 0xECECEC, 0xDADADA] as [UInt32]),
                      ("LaunchBackdropDark", [0x141414, 0x141414, 0x171717, 0x202020, 0x2D2D2D])] {
  let c = canvas(402, 874, opaque: hex(stops[0]))
  let gradient = CGGradient(colorsSpace: space, colors: stops.map { hex($0) } as CFArray, locations: [0, 0.425, 0.575, 0.78, 1])!
  c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: 874), options: [])
  write(c, "\(app)/LaunchArt/\(name).png")
}
