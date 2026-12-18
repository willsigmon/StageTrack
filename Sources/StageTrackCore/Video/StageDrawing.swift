import CoreGraphics
import Foundation

/// Original vector scenery, in 960 × 540 viewfinder units. The illustration
/// extends well past the visible frame to accommodate a moving mock camera.
struct StageDrawing {
    let c: CGContext
    private let rgb = CGColorSpaceCreateDeviceRGB()

    init(_ context: CGContext) { c = context }

    private func color(_ value: Int, _ alpha: Double = 1) -> CGColor {
        CGColor(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
                blue: Double(value & 255) / 255, alpha: alpha)
    }

    private func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ paint: CGColor) {
        c.setFillColor(paint)
        c.fill(CGRect(x: x, y: y, width: w, height: h))
    }

    private func ellipse(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ paint: CGColor) {
        c.setFillColor(paint)
        c.fillEllipse(in: CGRect(x: x, y: y, width: w, height: h))
    }

    private func path(_ points: [(Double, Double)]) -> CGPath {
        let p = CGMutablePath()
        p.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
        return p
    }

    private func shape(_ points: [(Double, Double)], _ paint: CGColor) {
        c.addPath(path(points))
        c.setFillColor(paint)
        c.fillPath()
    }

    private func line(_ points: [(Double, Double)], _ width: Double, _ paint: CGColor) {
        c.setLineWidth(width)
        c.setStrokeColor(paint)
        c.addPath(path(points))
        c.strokePath()
    }

    private func gradient(_ colors: [CGColor]) -> CGGradient {
        // All stops are in the same device RGB space and every ramp has at least two stops.
        CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: nil)!
    }

    private func vertical(_ y: Double, _ end: Double, _ colors: [CGColor]) {
        c.drawLinearGradient(gradient(colors), start: CGPoint(x: 0, y: y), end: CGPoint(x: 0, y: end),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private func glow(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ tint: Int, _ alpha: Double) {
        c.saveGState()
        c.translateBy(x: x, y: y)
        c.scaleBy(x: rx, y: ry)
        c.drawRadialGradient(gradient([color(tint, alpha), color(tint, alpha * 0.32), color(tint, 0)]),
                             startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
        c.restoreGState()
    }

    func backdrop() {
        vertical(0, 390, [color(0x081422), color(0x103044), color(0x257383), color(0x0D374A)])
        glow(480, 260, 390, 240, 0x85CFCC, 0.85)
        // Ribbed cyclorama, light spilling between the folds.
        for i in -66...66 {
            let x = Double(i) * 16 + 480
            let light = 0.24 + 0.10 * sin(Double(i) * 0.84)
            rect(x, -200, 3, 600, color(0x031020, light))
            rect(x + 3, -200, 5, 600, color(0x091522, light * 0.45))
            rect(x + 12, -200, 2, 600, color(0xB2FFFA, light * 0.22))
        }
        for side in [1.0, -1.0] {
            c.saveGState()
            c.translateBy(x: 480, y: 0)
            c.scaleBy(x: side, y: 1)
            shape([(255, -10), (585, -10), (585, 394), (324, 394)], color(0x071626, 0.76))
            for i in 0..<8 {
                let x = 269 + Double(i) * 34
                let top = 185 - Double(i) * 24
                let bottom = 389 - Double(i) * 2
                glow(x, 300, 46, 180, 0xFF7732, 0.23)
                rect(x - 6, top - 3, 12, bottom - top + 6, color(0x0C131B))
                rect(x - 3, top, 6, bottom - top, color(0xFB853B))
                rect(x - 1.6, top, 3.2, bottom - top, color(0xFFDB93))
                for y in stride(from: top + 50, to: bottom, by: 52) {
                    rect(x - 4, y, 8, 2, color(0x0B1522, 0.80))
                }
            }
            c.restoreGState()
        }
        vertical(-10, 164, [color(0x01060E, 0.95), color(0x020912, 0.58), color(0x02111C, 0)])
        // Haze cones, practical lamps and a backlit row of footlights.
        for (x, end, radius) in [(126.0, 343.0, 136.0), (345, 283, 105), (615, 677, 105), (834, 617, 136)] {
            c.saveGState()
            c.addPath(path([(x - 9, 33), (x + 9, 33), (end + radius, 401), (end - radius, 401)]))
            c.clip()
            vertical(33, 410, [color(0xCAFAFF, 0.32), color(0x90E1EF, 0.11), color(0x80B9FF, 0.015)])
            c.restoreGState()
            glow(x, 37, 82, 60, 0xA9E9FF, 0.60)
            rect(x - 14, 13, 28, 21, color(0x0D1A26))
            ellipse(x - 12, 28, 24, 9, color(0xE0FFFF))
            glow(x, 33, 32, 23, 0xD1FFFF, 0.92)
        }
        rect(-576, 386, 2112, 18, color(0x081621))
        for i in 0..<11 {
            let x = 80 + Double(i) * 80
            rect(x - 12, 379, 24, 10, color(0x07111E))
            rect(x - 9, 380, 18, 3, color(0x9DE4E6))
            glow(x, 369, 41, 122, 0x73F6FF, 0.4)
        }
        c.saveGState()
        c.clip(to: CGRect(x: -576, y: 397, width: 2112, height: 450))
        vertical(397, 511, [color(0x174257), color(0x17354A), color(0x081321)])
        glow(480, 434, 390, 48, 0x90D7D3, 0.78)
        for x in [66.0, 132, 208, 752, 828, 894] {
            glow(x, 402, 35, 84, 0xFF9B53, 0.50)
        }
        for i in -24...24 {
            line([(480 + Double(i) * 37, 397), (480 + Double(i) * 142, 554)], 0.8, color(0x041221, 0.35))
        }
        for y in [402.0, 410, 422, 441, 470, 507] {
            rect(-576, y, 2112, 1, color(0x081828, 0.34))
        }
        c.restoreGState()
        lectern()
        for x in [53.0, 800] {
            shape([(x, 455), (x + 23, 425), (x + 92, 425), (x + 105, 455)], color(0x0B1622))
            shape([(x + 5, 452), (x + 24, 428), (x + 87, 428), (x + 76, 452)], color(0x162432))
            rect(x, 454, 105, 6, color(0x050B11))
            line([(x + 23, 425), (x + 91, 425)], 1, color(0xECC194, 0.65))
        }
        rect(-576, 481, 2112, 2, color(0xA3D2D0, 0.65))
        rect(-576, 483, 2112, 360, color(0x050B13))
        for i in -6...15 {
            let x = Double(i) * 90 + 15 * sin(Double(i) * 2)
            let y = 493 + 12 * cos(Double(i) * 3.4)
            ellipse(x, y, 57, 78, color(0x03060C))
            ellipse(x, y, 57, 67, color(0x182838, 0.5))
            ellipse(x + 1, y + 3, 56, 72, color(0x04080E))
            ellipse(x - 34, y + 53, 125, 79, color(0x04080E))
        }
    }

    private func lectern() {
        let edge = color(0x9FD5DD, 0.55)
        shape([(156, 294), (238, 294), (221, 425), (173, 425)], color(0x172B36, 0.78))
        line([(156, 294), (173, 425), (221, 425), (238, 294)], 2, edge)
        line([(189, 294), (189, 265), (198, 254), (211, 252)], 2.5, color(0x071421))
        ellipse(207, 249, 13, 6, color(0x05101A))
        rect(145, 290, 105, 8, color(0x14222D))
        rect(145, 290, 105, 1.6, color(0xD0ECDA))
        rect(155, 425, 85, 5, color(0x0B1D28))
    }

    func speaker(stride: Double, time: Double) {
        let jacket = color(0x091522)
        let ink = color(0x050C15)
        let edge = color(0x89BDC5, 0.7)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        glow(1, 4, 88, 9, 0x020712, 0.80)
        for side in [-1.0, 1.0] {
            let hip = side * 10
            let knee = side * 14 + stride * side * 12
            let ankle = side * 16 + stride * side * 26
            let foot = max(0, stride * side) * 4
            let leg = [(hip, -126.0), (knee, -65.0), (ankle, -9.0 - foot)]
            line(leg, 20, ink)
            line([(hip + 8, -122), (knee + 7, -64), (ankle + 7, -13 - foot)], 2, color(0x1C303B))
            shape([(ankle - 10, -14 - foot), (ankle + 8, -15 - foot), (ankle + 22, -6 - foot),
                   (ankle + 22, -foot), (ankle - 10, -foot)], ink)
        }
        rect(-9, -222, 22, 25, ink)
        ellipse(-20, -262, 43, 50, color(0x101821))
        ellipse(-22, -264, 43, 35, ink)
        shape([(13, -255), (22, -247), (23, -239), (28, -232), (23, -230), (21, -217),
               (13, -214), (4, -216)], color(0x281F21))
        line([(21, -247), (22, -240), (27, -232), (23, -230), (21, -218), (14, -215)],
             1.5, color(0xFAB67F, 0.83))
        line([(-19, -240), (-21, -248), (-16, -258), (-8, -262)], 1.8, edge)
        shape([(-9, -212), (-32, -201), (-24, -158), (-30, -117), (13, -112),
               (28, -118), (23, -154), (28, -197), (10, -209)], jacket)
        shape([(10, -209), (18, -200), (16, -162), (-1, -206)], color(0xAEC8C7, 0.64))
        line([(-11, -211), (-31, -201), (-27, -181)], 2, edge)
        line([(-4, -208), (7, -199), (4, -194), (17, -165)], 2, color(0x31414A))
        let gesture = sin(time * 1.9) * 8
        line([(22, -192), (35, -164), (50, -174 + gesture)], 16, ink)
        line([(48, -174 + gesture), (58, -183 + gesture)], 8, color(0x764C37))
        line([(32, -219), (44, -193)], 6, ink)
        ellipse(26, -226, 12, 13, color(0x18242C))
        line([(27, -220), (36, -224)], 1.4, color(0xCFDDC9))
        line([(38, -198), (39, -209)], 12, color(0x764C37))
        line([(-25, -190), (-13, -160), (34, -197)], 22, jacket)
        line([(-34, -194), (-30, -181), (-17, -151), (-9, -151), (37, -188)], 2, edge)
        line([(28, -201), (38, -190)], 4, color(0x90ACA9))
    }
}
