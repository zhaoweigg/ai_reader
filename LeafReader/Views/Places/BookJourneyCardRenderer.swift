import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Draws from the public card summary alone. The preview decodes these same PNG bytes.
@MainActor
enum BookJourneyCardRenderer {
    struct Card {
        let png: Data
        let image: UIImage
        let accessibilityLabel: String
    }

    private static let size = CGSize(width: 624, height: 780)
    private static let paper = UIColor(red: 0.98, green: 0.94, blue: 0.85, alpha: 1)
    private static let ink = UIColor(red: 0.06, green: 0.23, blue: 0.23, alpha: 1)
    private static let teal = UIColor(red: 0.09, green: 0.36, blue: 0.32, alpha: 1)
    private static let pale = UIColor(red: 0.89, green: 0.86, blue: 0.78, alpha: 1)
    private static let copper = UIColor(red: 0.52, green: 0.25, blue: 0.14, alpha: 1)

    static func render(_ summary: BookJourney.CardSummary, wording: BookJourneyCardWording,
                       cities: [String]? = nil) -> Card? {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 2
        format.preferredRange = .standard
        let raster = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            context.setFillColor(paper.cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            context.setStrokeColor(ink.withAlphaComponent(0.4).cgColor)
            context.setLineWidth(1)
            context.stroke(CGRect(x: 18.5, y: 18.5, width: 587, height: 743))

            text(wording.text("title"), in: CGRect(x: 146, y: 44, width: 332, height: 27),
                 fontSize: 21, color: copper, tracking: 3)
            context.setStrokeColor(copper.cgColor)
            context.strokeLineSegments(between: [CGPoint(x: 54, y: 59), CGPoint(x: 136, y: 59),
                                                CGPoint(x: 488, y: 59), CGPoint(x: 570, y: 59)])
            let hasAuthor = summary.author != nil
            text(summary.title, in: CGRect(x: 49, y: 79, width: 526, height: hasAuthor ? 90 : 122),
                 fontSize: 65, serif: true, maxLines: 3)
            if let author = summary.author {
                text(author, in: CGRect(x: 55, y: 171, width: 514, height: 39), fontSize: 30, serif: true, maxLines: 2)
            }
            drawHorizon(context)
            let hasCities = cities?.isEmpty == false
            let lower: CGFloat = hasCities ? 0 : 22
            text(wording.days(summary.days), in: CGRect(x: 51, y: 479 + lower, width: 522, height: 50),
                 fontSize: 40, serif: true)
            drawLegend(context, wording: wording, y: 541 + lower)
            drawRow(context, summary: summary, wording: wording, y: 593 + lower)
            if hasCities, let cities {
                drawCities(cities.joined(separator: " · "))
            }
        }
        let data = NSMutableData()
        guard let bitmap = raster.cgImage,
              let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(encoder, bitmap, nil)
        guard CGImageDestinationFinalize(encoder), let png = pixelPNG(data as Data),
              let image = UIImage(data: png) else { return nil }
        return Card(png: png, image: image, accessibilityLabel: wording.accessibilityLabel(summary, cities: cities))
    }

    /// ImageIO can insert an EXIF chunk even when no properties were supplied. Keep only
    /// image data and the chunks needed to interpret its pixels and color, copying their CRCs.
    private static func pixelPNG(_ data: Data) -> Data? {
        let signature: Data = Data([137, 80, 78, 71, 13, 10, 26, 10])
        guard data.starts(with: signature) else { return nil }
        let pixelChunks: Set<String> = ["IHDR", "IDAT", "IEND", "PLTE", "tRNS", "sRGB", "iCCP", "gAMA", "cHRM", "cICP", "sBIT"]
        var output = signature
        var offset = signature.count
        while data.count - offset >= 12 {
            let length = data[offset..<(offset + 4)].reduce(0) { $0 * 256 + Int($1) }
            guard length <= data.count - offset - 12 else { return nil }
            let end = offset + length + 12
            let kind = String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)
            if pixelChunks.contains(kind) { output.append(contentsOf: data[offset..<end]) }
            if kind == "IEND" { return output }
            offset = end
        }
        return nil
    }

    /// An open book in layers, with the page edges meeting at the fold below the sun.
    private static func drawHorizon(_ context: CGContext) {
        let sun = CGRect(x: 222, y: 241, width: 180, height: 180)
        context.setFillColor(UIColor(red: 0.96, green: 0.66, blue: 0.31, alpha: 1).cgColor)
        context.fillEllipse(in: sun)
        context.saveGState()
        context.addEllipse(in: sun)
        context.clip()
        context.setStrokeColor(copper.withAlphaComponent(0.17).cgColor)
        for y in stride(from: 264, to: 370, by: 10) {
            context.strokeLineSegments(between: [CGPoint(x: 222, y: y), CGPoint(x: 402, y: y)])
        }
        context.restoreGState()

        let layers: [UInt32] = [0xA3C4AC, 0x78AD9E, 0x468F81, 0x286E65, 0x19534D, 0x123F3E, 0x092E30]
        for (index, color) in layers.enumerated() {
            let layer = CGFloat(index)
            let left = 77 - 13 * layer
            let shoulder = 264 + 25 * layer
            let fold = 344 + 10 * layer
            let edge = CGMutablePath()
            edge.move(to: CGPoint(x: left, y: shoulder))
            edge.addCurve(to: CGPoint(x: 312, y: fold),
                          control1: CGPoint(x: 179, y: shoulder + 8 - 4 * layer),
                          control2: CGPoint(x: 251, y: shoulder + 15 - 5 * layer))
            edge.addCurve(to: CGPoint(x: size.width - left, y: shoulder),
                          control1: CGPoint(x: 373, y: shoulder + 15 - 5 * layer),
                          control2: CGPoint(x: 445, y: shoulder + 8 - 4 * layer))
            let sheet = CGMutablePath()
            sheet.addPath(edge)
            let thickness: CGFloat = index == layers.count - 1 ? 53 : 39
            sheet.addLine(to: CGPoint(x: size.width - left, y: shoulder + thickness))
            sheet.addQuadCurve(to: CGPoint(x: 312, y: fold + 26), control: CGPoint(x: 389, y: fold + 25))
            sheet.addQuadCurve(to: CGPoint(x: left, y: shoulder + thickness), control: CGPoint(x: 235, y: fold + 25))
            sheet.closeSubpath()
            context.setFillColor(UIColor(red: CGFloat(color >> 16) / 255, green: CGFloat((color >> 8) & 255) / 255,
                                         blue: CGFloat(color & 255) / 255, alpha: 1).cgColor)
            context.addPath(sheet)
            context.fillPath()
            context.setStrokeColor(paper.cgColor)
            context.setLineWidth(2.4)
            context.addPath(edge)
            context.strokePath()
            context.saveGState()
            context.translateBy(x: 0, y: 7)
            context.setStrokeColor(paper.withAlphaComponent(0.34).cgColor)
            context.setLineWidth(0.8)
            context.addPath(edge)
            context.strokePath()
            context.restoreGState()
        }

        context.setStrokeColor(ink.cgColor)
        context.setLineWidth(2.4)
        context.setLineCap(.round)
        for (origin, span) in [(CGPoint(x: 139, y: 223), CGFloat(12)), (CGPoint(x: 184, y: 215), 8),
                               (CGPoint(x: 472, y: 242), 10)] {
            context.move(to: CGPoint(x: origin.x - span, y: origin.y - 4))
            context.addQuadCurve(to: origin, control: CGPoint(x: origin.x - 4, y: origin.y - 6))
            context.addQuadCurve(to: CGPoint(x: origin.x + span, y: origin.y - 6), control: CGPoint(x: origin.x + 4, y: origin.y - 7))
            context.strokePath()
        }
    }

    private static func drawLegend(_ context: CGContext, wording: BookJourneyCardWording, y: CGFloat) {
        let marks: [BookJourney.CardSummary.Mark] = [.read, .listened, .both, .noRecord]
        let labels = marks.map(wording.mark)
        let font = UIFont.systemFont(ofSize: 20, weight: .semibold)
        let widths = labels.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }
        let gap: CGFloat = 19
        var x = (size.width - widths.reduce(0, +) - 27 * CGFloat(marks.count) - gap * 3) / 2
        for (index, mark) in marks.enumerated() {
            swatch(context, CGRect(x: x, y: y + 4, width: 20, height: 20), mark)
            text(labels[index], in: CGRect(x: x + 27, y: y, width: widths[index] + 2, height: 28),
                 fontSize: 20, alignment: .left)
            x += 27 + widths[index] + gap
        }
    }

    private static func drawRow(_ context: CGContext, summary: BookJourney.CardSummary,
                                wording: BookJourneyCardWording, y: CGFloat) {
        let width: CGFloat = 520
        let margin = (size.width - width) / 2
        let gap: CGFloat = summary.cells.count > 16 ? 4 : 6
        let tile = (width - gap * CGFloat(summary.cells.count - 1)) / CGFloat(summary.cells.count)
        for (index, cell) in summary.cells.enumerated() {
            swatch(context, CGRect(x: margin + CGFloat(index) * (tile + gap), y: y, width: tile, height: 39), cell.mark)
        }
        let ends = wording.endpoints(summary.ends)
        let labelY = y + 47
        text(ends.first, in: CGRect(x: margin, y: labelY, width: 165, height: 29), fontSize: 22, alignment: .left)
        text(ends.last, in: CGRect(x: size.width - margin - 165, y: labelY, width: 165, height: 29),
             fontSize: 22, alignment: .right)
        if summary.isBySection {
            text(wording.text("bySection"), in: CGRect(x: 222, y: labelY, width: 180, height: 29), fontSize: 20)
        }
    }

    private static func swatch(_ context: CGContext, _ rect: CGRect, _ mark: BookJourney.CardSummary.Mark) {
        let shape = UIBezierPath(roundedRect: rect, cornerRadius: min(5, rect.width / 4)).cgPath
        context.setFillColor((mark == .noRecord ? pale : teal).cgColor)
        context.addPath(shape)
        context.fillPath()
        if mark == .noRecord {
            context.setStrokeColor(ink.withAlphaComponent(0.25).cgColor)
            context.setLineWidth(1)
            context.addPath(shape)
            context.strokePath()
        }
        guard mark == .listened || mark == .both else { return }
        context.saveGState()
        context.addPath(shape)
        context.clip()
        if mark == .both {
            context.clip(to: CGRect(x: rect.midX, y: rect.minY, width: rect.width / 2, height: rect.height))
        }
        context.setStrokeColor(paper.cgColor)
        context.setLineWidth(2.5)
        for x in stride(from: rect.minX - rect.height, through: rect.maxX, by: 6) {
            context.move(to: CGPoint(x: x, y: rect.maxY))
            context.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
        }
        context.strokePath()
        context.restoreGState()
    }

    private static func drawCities(_ names: String) {
        let bounds = CGRect(x: 52, y: 692, width: 520, height: 42)
        let maxFont = UIFont.systemFont(ofSize: 29, weight: .semibold)
        let line = names as NSString
        let width = line.size(withAttributes: [.font: maxFont]).width
        let font = maxFont.withSize(maxFont.pointSize * min(1, bounds.width / max(1, width)))
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: copper]
        let size = line.size(withAttributes: attributes)
        line.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                  withAttributes: attributes)
    }

    private static func text(_ value: String, in rect: CGRect, fontSize: CGFloat, serif: Bool = false,
                             color: UIColor? = nil, tracking: CGFloat = 0, maxLines: Int = 1,
                             alignment: NSTextAlignment = .center) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byWordWrapping
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        for size in stride(from: fontSize, through: 12, by: -1) {
            var font = UIFont.systemFont(ofSize: size, weight: serif ? .bold : .semibold)
            if serif, let descriptor = font.fontDescriptor.withDesign(.serif) { font = UIFont(descriptor: descriptor, size: size) }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: color ?? ink, .paragraphStyle: paragraph, .kern: tracking
            ]
            let string = NSAttributedString(string: value, attributes: attributes)
            let measured = string.boundingRect(with: CGSize(width: rect.width, height: .greatestFiniteMagnitude),
                                               options: [.usesLineFragmentOrigin], context: nil)
            let fits = ceil(measured.height) <= min(rect.height, ceil(font.lineHeight * CGFloat(maxLines)))
            guard fits || size == 12 else { continue }
            let height = fits ? ceil(measured.height) : rect.height
            string.draw(with: CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height),
                        options: options, context: nil)
            return
        }
    }
}
