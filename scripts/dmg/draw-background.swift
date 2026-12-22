// Draws the background of the installer window: a tray of clear glass
// and, between the two icons, the ribbon of the app icon. It folds and ends in the
// cursor tip, pointing at the Applications folder.
//
// Only needed when the drawing changes. From the root of the repository:
//   swiftc -O scripts/dmg/draw-background.swift -o /tmp/draw && /tmp/draw /tmp/1x.png /tmp/2x.png
//   tiffutil -cathidpicheck /tmp/1x.png /tmp/2x.png -out Resources/DiskImage/background.tiff
//
// Coordinates are points, origin at the top left, the same ones make-ds-store.py uses.
import CoreGraphics
import Foundation
import ImageIO

typealias RGB = SIMD3<Float>
typealias Point = SIMD2<Float>

// The window shows 660 x 420. The rest is spare, so a taller title bar never uncovers white.
let width = 660, height = 460
let middle: Float = 330, iconY: Float = 194
let appCenter = Point(170, iconY), folderCenter = Point(490, iconY)

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    print("usage: draw <1x.png> <2x.png>")
    exit(2)
}

// MARK: Math

let scale = 4  // Samples per point; averaged down to 2x and 1x.
let W = width * scale, H = height * scale

func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = min(max((x - a) / (b - a), 0), 1)
    return t * t * (3 - 2 * t)
}
func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
func mix(_ a: RGB, _ b: RGB, _ t: Float) -> RGB { a + (b - a) * t }
func dot(_ a: Point, _ b: Point) -> Float { (a * b).sum() }
func length(_ a: Point) -> Float { dot(a, a).squareRoot() }
func gauss(_ x: Float, _ sigma: Float) -> Float { exp(-x * x / (2 * sigma * sigma)) }
func luminance(_ c: RGB) -> Float { (c * RGB(0.2126, 0.7152, 0.0722)).sum() }

func linear(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
func encoded(_ v: Float) -> Float { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
func hex(_ value: UInt32) -> RGB {
    RGB(linear(Float(value >> 16 & 255) / 255), linear(Float(value >> 8 & 255) / 255), linear(Float(value & 255) / 255))
}
func ramp(_ stops: [(Float, RGB)], _ t: Float) -> RGB {
    guard t > stops[0].0 else { return stops[0].1 }
    for (a, b) in zip(stops, stops.dropFirst()) where t <= b.0 { return mix(a.1, b.1, smooth(a.0, b.0, t)) }
    return stops[stops.count - 1].1
}

/// Mixes as the eye sees it, so light colors do not turn gray or jump on the way.
func blend(_ a: RGB, _ b: RGB, _ t: Float) -> RGB {
    func perceived(_ c: RGB) -> RGB { RGB(encoded(c.x), encoded(c.y), encoded(c.z)) }
    let c = mix(perceived(a), perceived(b), min(max(t, 0), 1))
    return RGB(linear(c.x), linear(c.y), linear(c.z))
}

func parallelRows(_ body: (Int) -> Void) { DispatchQueue.concurrentPerform(iterations: H, execute: body) }

final class Field<Value>: @unchecked Sendable {
    let data: UnsafeMutablePointer<Value>
    init(_ value: Value) {
        data = .allocate(capacity: W * H)
        data.initialize(repeating: value, count: W * H)
    }
    deinit { data.deallocate() }
    subscript(x: Int, y: Int) -> Value {
        get { data[min(max(y, 0), H - 1) * W + min(max(x, 0), W - 1)] }
        set { data[y * W + x] = newValue }
    }
}

/// Three box blurs, close to a Gaussian with this sigma in points.
func blurred(_ source: Field<Float>, _ sigma: Float) -> Field<Float> {
    let radius = max(1, Int((sigma * Float(scale)).rounded()))
    var current = source
    for _ in 0..<3 {
        for horizontal in [true, false] {
            let from = current, to = Field<Float>(0)
            let lines = horizontal ? H : W, count = horizontal ? W : H
            DispatchQueue.concurrentPerform(iterations: lines) { line in
                func value(_ i: Int) -> Float { horizontal ? from[i, line] : from[line, i] }
                var sum: Float = 0
                for i in -radius...radius { sum += value(i) }
                for i in 0..<count {
                    if horizontal { to[i, line] = sum / Float(2 * radius + 1) } else { to[line, i] = sum / Float(2 * radius + 1) }
                    sum += value(i + radius + 1) - value(i - radius)
                }
            }
            current = to
        }
    }
    return current
}

// MARK: Shapes

/// A strap that follows a curve. `along` runs from 0 to 1, `across` from -1 to 1.
struct Strap: Sendable {
    var points: [Point] = []
    let from: Float, to: Float  // Half the width at each end.
    init(_ curves: [(Point, Point, Point, Point)], from: Float, to: Float) {
        self.from = from
        self.to = to
        for (index, c) in curves.enumerated() {
            for step in (index == 0 ? 0 : 1)...60 {
                let t = Float(step) / 60, u = 1 - t
                let a = c.0 * (u * u * u) + c.1 * (3 * u * u * t)
                points.append(a + c.2 * (3 * u * t * t) + c.3 * (t * t * t))
            }
        }
    }
    func locate(_ p: Point) -> (distance: Float, along: Float, across: Float) {
        var best: Float = .infinity, along: Float = 0, across: Float = 0
        for i in 0..<points.count - 1 {
            let a = points[i], d = points[i + 1] - a
            let t = min(max(dot(p - a, d) / dot(d, d), 0), 1)
            let away = p - a - d * t, distance = length(away)
            if distance < best {
                best = distance
                along = (Float(i) + t) / Float(points.count - 1)
                across = (d.x * away.y - d.y * away.x) < 0 ? -distance : distance
            }
        }
        let half = mix(from, to, smooth(0, 1, along))
        return (best - half, along, across / half)
    }
}

func polygonDistance(_ p: Point, _ v: [Point]) -> Float {
    var best: Float = .infinity, inside = false
    var j = v.count - 1
    for i in v.indices {
        let e = v[j] - v[i], w = p - v[i]
        best = min(best, length(w - e * min(max(dot(w, e) / dot(e, e), 0), 1)))
        if (v[i].y > p.y) != (v[j].y > p.y), p.x < (v[j].x - v[i].x) * (p.y - v[i].y) / (v[j].y - v[i].y) + v[i].x {
            inside.toggle()
        }
        j = i
    }
    return inside ? -best : best
}
func smoothUnion(_ a: Float, _ b: Float, _ k: Float) -> Float {
    let h = max(k - abs(a - b), 0) / k
    return min(a, b) - h * h * k / 4
}

// The fold is on the axis of the window; both ends stop 22 points from the icons.
let fold = Point(middle, iconY + 28), wing = iconY - 17
let fall = (Point(271, wing), Point(300, wing), Point(318, iconY - 4), fold)
let tail = Strap([fall], from: 12, to: 13)
let rise = (fold, Point(339, iconY + 2), Point(341, wing), Point(370, wing))
let stem = Strap([rise], from: 13, to: 9)
// Longer than the straps, so the reflections cross their ends.
let tailSpine = Strap([(Point(252, wing), Point(258, wing), Point(264, wing), fall.0), fall], from: 12, to: 13)
let spine = Strap(
    [(fold + Point(-6, 14), fold + Point(-4, 9.5), fold + Point(-2, 4.7), fold), rise,
     (rise.3, Point(382, wing), Point(393, wing), Point(405, wing))], from: 13, to: 9)
let head = [Point(392.5, wing), Point(365, wing - 19), Point(372, wing), Point(365, wing + 19)]

// MARK: Glass

struct Glass: @unchecked Sendable {
    let distance = Field<Float>(0), along = Field<Float>(0), across = Field<Float>(0)
    let mask = Field<Float>(0)
    let dome: Field<Float>
    init(bevel: Float, soften: Float, _ shape: (Point) -> (Float, Float, Float)) {
        let raw = Field<Float>(0)
        let (distance, along, across, mask) = (distance, along, across, mask)
        parallelRows { y in
            for x in 0..<W {
                let p = Point(Float(x) + 0.5, Float(y) + 0.5) / Float(scale)
                let (d, s, v) = shape(p)
                distance[x, y] = d
                along[x, y] = s
                across[x, y] = v
                mask[x, y] = min(max(0.5 - d * Float(scale), 0), 1)
                let t = min(max(-d / bevel, 0), 1)
                raw[x, y] = bevel * (1 - (1 - t) * (1 - t)).squareRoot()
            }
        }
        dome = blurred(raw, soften)
    }
}

let canvas = Field<RGB>(RGB())

func shadow(_ glass: Glass, offset: Point, sigma: Float, color: RGB, strength: Float, clip: Field<Float>? = nil) {
    let soft = blurred(glass.mask, sigma)
    let dx = Int(offset.x * Float(scale)), dy = Int(offset.y * Float(scale))
    parallelRows { y in
        for x in 0..<W {
            let amount = soft[x - dx, y - dy] * strength * (clip?[x, y] ?? 1)
            if amount > 0.0005 { canvas[x, y] = mix(canvas[x, y], canvas[x, y] * color, amount) }
        }
    }
}

struct Look: @unchecked Sendable {
    var tint: [(Float, RGB)]     // Color along the strap.
    var body: Float              // 0 is clear glass, 1 is solid color.
    var refraction: Float = 16
    var gloss: Float = 1
    var edge: RGB = hex(0xF4FEFF)
    var pale: Float = 0.42          // How much the lit side whitens,
    var lit: Float = 0.55           // and its edge.
    var deep: RGB = hex(0x2A7BFF)
    var shade: RGB = hex(0x0B2BC8)  // The side turned away from the light.
}

func paint(_ glass: Glass, _ look: Look) {
    let behind = Field<RGB>(RGB())
    memcpy(behind.data, canvas.data, W * H * MemoryLayout<RGB>.stride)
    parallelRows { y in
        for x in 0..<W where glass.mask[x, y] > 0 {
            let d = -glass.distance[x, y], v = glass.across[x, y], s = glass.along[x, y]
            let slope = Point(
                glass.dome[x + 1, y] - glass.dome[x - 1, y],
                glass.dome[x, y + 1] - glass.dome[x, y - 1]) * (Float(scale) / 2)
            let steep = 1 / (1 + dot(slope, slope)).squareRoot()
            let n = -slope * steep  // Points outward, toward the edge.

            let shift = n * look.refraction * Float(scale)
            let seen = behind[x - Int(shift.x), y - Int(shift.y)]
            let tint = ramp(look.tint, s)
            var color = mix(seen * (tint * 0.75 + 0.35), tint, look.body)

            // Paler on the lit side, richer on the other.
            color = mix(color, look.edge, look.pale * (1 - smooth(-1.6, 0.1, v)))
            color = mix(color, look.deep, 0.50 * smooth(0.0, 1.5, v))

            // Light comes from the upper left; the far side goes deep, then glows at its rim.
            let light = dot(n, Point(-0.5, -0.866))
            color = mix(color, look.shade, 0.62 * smooth(0.05, 0.75, -light) * (1 - smooth(0.0, 5.0, 5 - d)))
            color = mix(color, look.edge, look.lit * smooth(0.25, 0.95, light))
            // Reflections that run with the strap, like the ones in the icon.
            let long = gauss(v + 0.46, 0.085) * smooth(0.04, 0.24, s) * (1 - smooth(0.6, 0.9, s))
            let thin = gauss(v - 0.50, 0.035) * smooth(0.2, 0.5, s) * (1 - smooth(0.6, 0.85, s))
            let haze = gauss(v + 0.30, 0.26) * 0.34 * (1 - smooth(0.7, 1, s))
            color = mix(color, RGB(repeating: 1), min(0.95, (long * 0.82 + thin * 0.55 + haze) * look.gloss))
            // Bright rim, with the caustic on the side away from the light.
            let rim = exp(-d / 0.75)
            color = mix(color, look.edge, rim * mix(0.55, 1, abs(light)))
            color = mix(color, hex(0x9BE9FF), 0.75 * gauss(d - 3.4, 1.5) * smooth(0.1, 0.7, -light))
            canvas[x, y] = mix(canvas[x, y], color, glass.mask[x, y])
        }
    }
}

// MARK: Background

func glow(_ p: Point, _ center: Point, _ rx: Float, _ ry: Float) -> Float {
    let q = (p - center) / Point(rx, ry)
    return exp(-dot(q, q))
}

parallelRows { y in
    for x in 0..<W {
        let p = Point(Float(x) + 0.5, Float(y) + 0.5) / Float(scale)
        // Everything here is the same on both sides of the axis. Finder writes the names in
        // black over a picture, so it stays pale behind them.
        var c = blend(hex(0xFBFDFF), hex(0xE9F1FF), smooth(0, 420, p.y))
        for x in [Float(70), 590] { c = blend(c, hex(0xA9CEFF), 0.62 * glow(p, Point(x, 250), 170, 150)) }
        canvas[x, y] = c
    }
}

// The tray of glass that holds the icons.
let center = Point(middle, 210), size = Point(284, 122), corner: Float = 48
let plate = Glass(bevel: 16, soften: 1.5) { p in
    let q = Point(abs(p.x - center.x), abs(p.y - center.y)) - size + corner
    let outside = Point(max(q.x, 0), max(q.y, 0))
    return (length(outside) + min(max(q.x, q.y), 0) - corner, 0, 0)
}
shadow(plate, offset: Point(0, 20), sigma: 15, color: hex(0x7FB0FF), strength: 0.66)
shadow(plate, offset: Point(0, 3), sigma: 2, color: hex(0x9CC0FF), strength: 0.45)
parallelRows { y in
    for x in 0..<W where plate.mask[x, y] > 0 {
        let p = Point(Float(x) + 0.5, Float(y) + 0.5) / Float(scale), d = -plate.distance[x, y]
        let q = (p - center) / size, low = smooth(0.1, 1, q.y), sides = smooth(0.72, 1, abs(q.x))
        // Clear in the middle; the rim bends the blue of the room into the glass.
        var c = blend(blend(hex(0xE3EFFF), canvas[x, y], 0.2), RGB(repeating: 1), 0.86)
        let tint = blend(hex(0x4FA8FF), hex(0x9A86FF), sides * (0.35 + 0.65 * low))
        c = blend(c, tint, (0.10 + 0.62 * low) * exp(-d / 9) + 0.10 * low * exp(-d / 26))
        c = blend(c, hex(0x2F6BFF), 0.55 * low * gauss(d - 2.6, 1.3))
        c = blend(c, RGB(repeating: 1), (1 - 0.15 * low) * exp(-d / 0.9))
        canvas[x, y] = mix(canvas[x, y], c, plate.mask[x, y])
    }
}

// The icons rest on the light: a soft shadow under each one.
parallelRows { y in
    for x in 0..<W {
        let p = Point(Float(x) + 0.5, Float(y) + 0.5) / Float(scale)
        for center in [appCenter, folderCenter] {
            canvas[x, y] = blend(canvas[x, y], hex(0x5E9BFF), 0.42 * glow(p, center + Point(0, 52), 70, 20))
        }
    }
}

let back = Glass(bevel: 12, soften: 0.7) { p in
    let place = tailSpine.locate(p)
    return (tail.locate(p).distance, max(place.along * 2 - 1, 0), place.across)
}
let front = Glass(bevel: 11, soften: 0.9) { p in
    let place = spine.locate(p), tip = polygonDistance(p, head) - 6
    return (smoothUnion(stem.locate(p).distance, tip, 5), place.along, place.across)
}
let whole = Glass(bevel: 1, soften: 0.3) { p in (min(tail.locate(p).distance, stem.locate(p).distance, polygonDistance(p, head) - 6), 0, 0) }

shadow(whole, offset: Point(0, 9), sigma: 5, color: hex(0x4C88FF), strength: 0.62)
paint(back, Look(
    tint: [(0, hex(0x5FD0FF)), (0.35, hex(0x2E8CFF)), (0.7, hex(0x1D4FEE)), (1, hex(0x1A25B0))],
    body: 0.90, pale: 0.10))
shadow(front, offset: Point(-4, 2), sigma: 3, color: hex(0x141F98), strength: 0.75, clip: back.mask)
paint(front, Look(
    tint: [(0, hex(0xA5F1FF)), (0.3, hex(0x62D2FF)), (0.55, hex(0x1F80FF)), (0.8, hex(0x0D4BF2)), (1, hex(0x0B38DA))],
    body: 0.95, pale: 0, lit: 0.34, deep: hex(0x1550FF), shade: hex(0x1740DE)))

// MARK: Output

func write(_ path: String, pixelsPerPoint: Int) {
    let step = scale / pixelsPerPoint, w = width * pixelsPerPoint, h = height * pixelsPerPoint
    var bytes = [UInt8](repeating: 255, count: w * h * 4)
    for y in 0..<h {
        for x in 0..<w {
            var sum = RGB()
            for j in 0..<step { for i in 0..<step { sum += canvas[x * step + i, y * step + j] } }
            sum /= Float(step * step)
            for channel in 0..<3 {
                bytes[(y * w + x) * 4 + channel] = UInt8((encoded(min(max(sum[channel], 0), 1)) * 255).rounded())
            }
        }
    }
    let context = CGContext(
        data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let url = URL(fileURLWithPath: path) as CFURL
    let output = CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil)!
    let dpi = Double(72 * pixelsPerPoint)
    CGImageDestinationAddImage(
        output, context.makeImage()!, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
    guard CGImageDestinationFinalize(output) else { fatalError("could not write \(path)") }
}
write(arguments[1], pixelsPerPoint: 1)
write(arguments[2], pixelsPerPoint: 2)
