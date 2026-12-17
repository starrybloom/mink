import os
import CoreGraphics
import SwiftUI

/// Parses SVG path data into a SwiftUI `Path`.
///
/// Supports the complete SVG path command set (`M, L, H, V, C, S, Q, T, A, Z`)
/// in both absolute and relative forms, including implicit command repetition
/// and compact number formatting such as `m5 0l11 7-11 7z`.
public enum MinkSVGPathParser {
    private static let paths = OSAllocatedUnfairLock(initialState: [String: Path]())

    public static func path(from d: String) -> Path {
        if let cached = paths.withLock({ $0[d] }) { return cached }
        var scanner = SVGScanner(d)
        var path = Path()
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastControl: CGPoint?
        var lastCommand: Character?
        var command: Character?

        parseLoop: while true {
            scanner.skipSeparators()
            if scanner.isAtEnd {
                break
            }

            if scanner.isCommandNext() {
                guard let next = scanner.consumeCommand() else { break }
                command = next
            } else if command == nil {
                break
            }

            guard let cmd = command else { break }

            switch cmd {
            case "M", "m":
                guard let x = scanner.nextNumber(), let y = scanner.nextNumber() else {
                    break parseLoop
                }
                let point = cmd == "m"
                    ? CGPoint(x: current.x + CGFloat(x), y: current.y + CGFloat(y))
                    : CGPoint(x: CGFloat(x), y: CGFloat(y))
                path.move(to: point)
                current = point
                subpathStart = point
                lastControl = nil
                lastCommand = cmd
                command = cmd == "m" ? "l" : "L"

            case "L", "l":
                guard let x = scanner.nextNumber(), let y = scanner.nextNumber() else {
                    break parseLoop
                }
                let point = cmd == "l"
                    ? CGPoint(x: current.x + CGFloat(x), y: current.y + CGFloat(y))
                    : CGPoint(x: CGFloat(x), y: CGFloat(y))
                path.addLine(to: point)
                current = point
                lastControl = nil
                lastCommand = cmd

            case "H", "h":
                guard let x = scanner.nextNumber() else { break parseLoop }
                let point = CGPoint(
                    x: cmd == "h" ? current.x + CGFloat(x) : CGFloat(x),
                    y: current.y
                )
                path.addLine(to: point)
                current = point
                lastControl = nil
                lastCommand = cmd

            case "V", "v":
                guard let y = scanner.nextNumber() else { break parseLoop }
                let point = CGPoint(
                    x: current.x,
                    y: cmd == "v" ? current.y + CGFloat(y) : CGFloat(y)
                )
                path.addLine(to: point)
                current = point
                lastControl = nil
                lastCommand = cmd

            case "C", "c":
                guard let x1 = scanner.nextNumber(),
                      let y1 = scanner.nextNumber(),
                      let x2 = scanner.nextNumber(),
                      let y2 = scanner.nextNumber(),
                      let x = scanner.nextNumber(),
                      let y = scanner.nextNumber()
                else {
                    break parseLoop
                }
                let relative = cmd == "c"
                let origin = relative ? current : .zero
                let control1 = CGPoint(x: origin.x + CGFloat(x1), y: origin.y + CGFloat(y1))
                let control2 = CGPoint(x: origin.x + CGFloat(x2), y: origin.y + CGFloat(y2))
                let point = CGPoint(x: origin.x + CGFloat(x), y: origin.y + CGFloat(y))
                path.addCurve(to: point, control1: control1, control2: control2)
                current = point
                lastControl = control2
                lastCommand = cmd

            case "S", "s":
                guard let x2 = scanner.nextNumber(),
                      let y2 = scanner.nextNumber(),
                      let x = scanner.nextNumber(),
                      let y = scanner.nextNumber()
                else {
                    break parseLoop
                }
                let relative = cmd == "s"
                let origin = relative ? current : .zero
                let control1: CGPoint
                if let previous = lastControl,
                   let last = lastCommand,
                   "CcSs".contains(last) {
                    control1 = CGPoint(
                        x: current.x * 2 - previous.x,
                        y: current.y * 2 - previous.y
                    )
                } else {
                    control1 = current
                }
                let control2 = CGPoint(x: origin.x + CGFloat(x2), y: origin.y + CGFloat(y2))
                let point = CGPoint(x: origin.x + CGFloat(x), y: origin.y + CGFloat(y))
                path.addCurve(to: point, control1: control1, control2: control2)
                current = point
                lastControl = control2
                lastCommand = cmd

            case "Q", "q":
                guard let x1 = scanner.nextNumber(),
                      let y1 = scanner.nextNumber(),
                      let x = scanner.nextNumber(),
                      let y = scanner.nextNumber()
                else {
                    break parseLoop
                }
                let origin = cmd == "q" ? current : .zero
                let control = CGPoint(x: origin.x + CGFloat(x1), y: origin.y + CGFloat(y1))
                let point = CGPoint(x: origin.x + CGFloat(x), y: origin.y + CGFloat(y))
                path.addQuadCurve(to: point, control: control)
                current = point
                lastControl = control
                lastCommand = cmd

            case "T", "t":
                guard let x = scanner.nextNumber(), let y = scanner.nextNumber() else {
                    break parseLoop
                }
                let origin = cmd == "t" ? current : .zero
                let control: CGPoint
                if let previous = lastControl,
                   let last = lastCommand,
                   "QqTt".contains(last) {
                    control = CGPoint(
                        x: current.x * 2 - previous.x,
                        y: current.y * 2 - previous.y
                    )
                } else {
                    control = current
                }
                let point = CGPoint(x: origin.x + CGFloat(x), y: origin.y + CGFloat(y))
                path.addQuadCurve(to: point, control: control)
                current = point
                lastControl = control
                lastCommand = cmd

            case "A", "a":
                guard let rx = scanner.nextNumber(),
                      let ry = scanner.nextNumber(),
                      let rotation = scanner.nextNumber(),
                      let largeArc = scanner.nextFlag(),
                      let sweep = scanner.nextFlag(),
                      let x = scanner.nextNumber(),
                      let y = scanner.nextNumber()
                else {
                    break parseLoop
                }
                let point = cmd == "a"
                    ? CGPoint(x: current.x + CGFloat(x), y: current.y + CGFloat(y))
                    : CGPoint(x: CGFloat(x), y: CGFloat(y))
                addArc(
                    to: &path,
                    from: current,
                    to: point,
                    rx: rx,
                    ry: ry,
                    xAxisRotationDegrees: rotation,
                    largeArc: largeArc,
                    sweep: sweep
                )
                current = point
                lastControl = nil
                lastCommand = cmd

            case "Z", "z":
                path.closeSubpath()
                current = subpathStart
                lastControl = nil
                lastCommand = cmd
                command = nil

            default:
                break parseLoop
            }
        }

        paths.withLock { [path] in
            if $0.count >= 512 { $0.removeAll(keepingCapacity: true) }
            $0[d] = path
        }
        return path
    }

    private static func addArc(
        to path: inout Path,
        from start: CGPoint,
        to end: CGPoint,
        rx initialRX: Double,
        ry initialRY: Double,
        xAxisRotationDegrees: Double,
        largeArc: Bool,
        sweep: Bool
    ) {
        var rx = abs(initialRX)
        var ry = abs(initialRY)

        if rx == 0 || ry == 0 {
            path.addLine(to: end)
            return
        }
        if start == end {
            return
        }

        let phi = xAxisRotationDegrees * .pi / 180
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)

        let dx2 = (Double(start.x) - Double(end.x)) / 2
        let dy2 = (Double(start.y) - Double(end.y)) / 2
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1 {
            let scale = sqrt(lambda)
            rx *= scale
            ry *= scale
        }

        let rx2 = rx * rx
        let ry2 = ry * ry
        let x1p2 = x1p * x1p
        let y1p2 = y1p * y1p
        let numerator = max(0, rx2 * ry2 - rx2 * y1p2 - ry2 * x1p2)
        let denominator = rx2 * y1p2 + ry2 * x1p2
        let sign = largeArc != sweep ? 1.0 : -1.0
        let coefficient = sign * (denominator == 0 ? 0 : sqrt(numerator / denominator))

        let cxp = coefficient * (rx * y1p / ry)
        let cyp = coefficient * (-ry * x1p / rx)
        let midX = (Double(start.x) + Double(end.x)) / 2
        let midY = (Double(start.y) + Double(end.y)) / 2
        let cx = cosPhi * cxp - sinPhi * cyp + midX
        let cy = sinPhi * cxp + cosPhi * cyp + midY

        func vectorAngle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            let dot = ux * vx + uy * vy
            let lengths = sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy))
            guard lengths > 0 else { return 0 }
            var angle = acos(max(-1, min(1, dot / lengths)))
            if ux * vy - uy * vx < 0 {
                angle = -angle
            }
            return angle
        }

        let ux = (x1p - cxp) / rx
        let uy = (y1p - cyp) / ry
        let vx = (-x1p - cxp) / rx
        let vy = (-y1p - cyp) / ry

        let theta1 = vectorAngle(1, 0, ux, uy)
        var deltaTheta = vectorAngle(ux, uy, vx, vy)
        if !sweep && deltaTheta > 0 {
            deltaTheta -= 2 * .pi
        } else if sweep && deltaTheta < 0 {
            deltaTheta += 2 * .pi
        }

        let segmentCount = max(1, Int(ceil(abs(deltaTheta) / (.pi / 2))))
        let step = deltaTheta / Double(segmentCount)
        let alpha = 4.0 / 3.0 * tan(step / 4)

        func point(at theta: Double) -> CGPoint {
            let ex = rx * cos(theta)
            let ey = ry * sin(theta)
            return CGPoint(
                x: cosPhi * ex - sinPhi * ey + cx,
                y: sinPhi * ex + cosPhi * ey + cy
            )
        }

        func derivative(at theta: Double) -> CGPoint {
            let ex = -rx * sin(theta)
            let ey = ry * cos(theta)
            return CGPoint(
                x: cosPhi * ex - sinPhi * ey,
                y: sinPhi * ex + cosPhi * ey
            )
        }

        var theta = theta1
        for index in 0..<segmentCount {
            let nextTheta = theta + step
            let startPoint = point(at: theta)
            let endPoint = index == segmentCount - 1 ? end : point(at: nextTheta)
            let startDerivative = derivative(at: theta)
            let endDerivative = derivative(at: nextTheta)
            let control1 = CGPoint(
                x: startPoint.x + CGFloat(alpha) * startDerivative.x,
                y: startPoint.y + CGFloat(alpha) * startDerivative.y
            )
            let control2 = CGPoint(
                x: endPoint.x - CGFloat(alpha) * endDerivative.x,
                y: endPoint.y - CGFloat(alpha) * endDerivative.y
            )
            path.addCurve(to: endPoint, control1: control1, control2: control2)
            theta = nextTheta
        }
    }
}

private struct SVGScanner {
    private let characters: [Character]
    private var index = 0

    init(_ string: String) {
        characters = Array(string)
    }

    var isAtEnd: Bool {
        index >= characters.count
    }

    mutating func skipSeparators() {
        while index < characters.count {
            let character = characters[index]
            if character.isWhitespace || character == "," {
                index += 1
            } else {
                break
            }
        }
    }

    mutating func isCommandNext() -> Bool {
        skipSeparators()
        guard index < characters.count else { return false }
        let character = characters[index]
        return character.isLetter && character != "e" && character != "E"
    }

    mutating func consumeCommand() -> Character? {
        skipSeparators()
        guard index < characters.count else { return nil }
        let character = characters[index]
        guard character.isLetter, character != "e", character != "E" else {
            return nil
        }
        index += 1
        return character
    }

    mutating func nextNumber() -> Double? {
        skipSeparators()
        guard index < characters.count else { return nil }
        let start = index
        var hasDigits = false

        if characters[index] == "+" || characters[index] == "-" {
            index += 1
        }
        while index < characters.count, characters[index].isNumber {
            index += 1
            hasDigits = true
        }
        if index < characters.count, characters[index] == "." {
            index += 1
            while index < characters.count, characters[index].isNumber {
                index += 1
                hasDigits = true
            }
        }
        guard hasDigits else {
            index = start
            return nil
        }

        if index < characters.count,
           characters[index] == "e" || characters[index] == "E" {
            let exponentStart = index
            index += 1
            if index < characters.count,
               characters[index] == "+" || characters[index] == "-" {
                index += 1
            }
            var hasExponentDigits = false
            while index < characters.count, characters[index].isNumber {
                index += 1
                hasExponentDigits = true
            }
            if !hasExponentDigits {
                index = exponentStart
            }
        }

        return Double(String(characters[start..<index]))
    }

    mutating func nextFlag() -> Bool? {
        skipSeparators()
        guard index < characters.count else { return nil }
        let character = characters[index]
        if character == "0" {
            index += 1
            return false
        }
        if character == "1" {
            index += 1
            return true
        }
        return nil
    }
}
