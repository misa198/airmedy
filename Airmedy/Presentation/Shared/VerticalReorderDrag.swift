import CoreGraphics

struct VerticalReorderDrag {
    let ids: [String]
    let source: Int
    let stride: CGFloat
    var translation: CGFloat

    var offset: CGFloat {
        min(max(translation, -CGFloat(source) * stride), CGFloat(ids.count - 1 - source) * stride)
    }

    var destination: Int { source + Int((offset / stride).rounded()) }

    func neighborOffset(at index: Int) -> CGFloat {
        if index > source, index <= destination { return -stride }
        if index < source, index >= destination { return stride }
        return 0
    }
}
