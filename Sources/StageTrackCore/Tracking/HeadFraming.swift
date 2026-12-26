import Foundation

/// Turns Vision face and body rectangles into one head-sized box per person.
/// Face wins when it sits on a body. Otherwise the box is the upper slice of
/// the body, never the chest center that 0.2 was steering toward.
public enum HeadFraming {
    public static let image = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// Hair above the face and a little chin below it. The result is the head,
    /// which is what the camera should keep in frame.
    public static func headBox(fromFace face: CGRect) -> CGRect {
        let padX = face.width * 0.22
        let padTop = face.height * 0.42
        let padBottom = face.height * 0.16
        return fitted(CGRect(x: face.minX - padX, y: face.minY - padTop,
                             width: face.width + padX * 2,
                             height: face.height + padTop + padBottom))
    }

    /// Top of an upper-body or full-body rectangle. Upper-body heads are about
    /// the top third; a full figure's head is about the top sixth.
    public static func headBox(fromBody body: CGRect, upperBody: Bool) -> CGRect {
        let fraction = upperBody ? 0.36 : 0.18
        let widthScale = upperBody ? 0.48 : 0.34
        let height = max(0.02, body.height * fraction)
        let width = max(0.02, body.width * widthScale)
        return fitted(CGRect(x: body.midX - width / 2, y: body.minY, width: width, height: height))
    }

    /// One person per body, using that body's face when the face center lies
    /// inside it. Faces with no body still count, so a tight face detection
    /// is enough to steer.
    public static func assemble(faces: [Person], bodies: [Person], upperBody: Bool) -> [Person] {
        let faces = faces.filter(\.isUsableDetection)
        var used = Set<Int>()
        var people: [Person] = []
        people.reserveCapacity(bodies.count + faces.count)
        for body in bodies where body.isUsableDetection {
            let match = faces.enumerated().filter { index, face in
                !used.contains(index) && body.box.insetBy(dx: -0.01, dy: -0.01).contains(face.center)
            }.min { lhs, rhs in
                lhs.element.box.minY < rhs.element.box.minY
            }
            if let match {
                used.insert(match.offset)
                people.append(Person(box: headBox(fromFace: match.element.box),
                                     confidence: match.element.confidence, anchor: .face))
            } else {
                people.append(Person(box: headBox(fromBody: body.box, upperBody: upperBody),
                                     confidence: body.confidence, anchor: .body))
            }
        }
        for (index, face) in faces.enumerated() where !used.contains(index) {
            people.append(Person(box: headBox(fromFace: face.box),
                                 confidence: face.confidence, anchor: .face))
        }
        return people
    }

    /// Keep a usable box inside the image. A face clipped by the frame edge
    /// still produces a target instead of an empty intersection.
    public static func fitted(_ rect: CGRect) -> CGRect {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite else { return .zero }
        let box = rect.intersection(image)
        guard box.width > 0.008, box.height > 0.008 else {
            let side = 0.04
            let x = min(1 - side, max(0, rect.midX - side / 2))
            let y = min(1 - side, max(0, rect.midY - side / 2))
            return CGRect(x: x, y: y, width: side, height: side)
        }
        return box
    }
}
