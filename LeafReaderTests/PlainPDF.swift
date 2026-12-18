import Foundation

/// A PDF of plain text lines, for the engine and the UI tests.
///
/// PDFKit loses the lines of some pages soon after they are on the screen: of a contents page, and of
/// lines that are all alike. It keeps those of ordinary paragraphs, so the books to follow are such.
enum PlainPDF {
    /// One piece of text: where it begins from the left and how far its baseline is from the top of the paper.
    struct Line {
        var text: String, x: CGFloat = 40, y: CGFloat, size: CGFloat
    }
    /// Each page's lines, 40 pt from the left; `top` and `spacing` place their baselines from the top of the paper.
    static func data(_ pages: [[String]], size: CGSize = CGSize(width: 420, height: 595), fontSize: CGFloat, top: CGFloat, spacing: CGFloat, font: String = "Helvetica") -> Data {
        data(pages.map { $0.enumerated().map { Line(text: $0.element, y: top + CGFloat($0.offset) * spacing, size: fontSize) } }, size: size, font: font)
    }
    static func data(_ pages: [[Line]], size: CGSize = CGSize(width: 420, height: 595), font: String = "Helvetica", info: String = "") -> Data {
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>",
                       "<< /Type /Pages /Count \(pages.count) /Kids [\(pages.indices.map { "\(4 + $0 * 2) 0 R" }.joined(separator: " "))] >>",
                       "<< /Type /Font /Subtype /Type1 /BaseFont /\(font) >>"]
        for (index, lines) in pages.enumerated() {
            let content = lines.map { "BT /F1 \($0.size) Tf \($0.x) \(size.height - $0.y) Td (\($0.text)) Tj ET" }.joined(separator: "\n")
            objects += ["<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(size.width) \(size.height)] /Resources << /Font << /F1 3 0 R >> >> /Contents \(5 + index * 2) 0 R >>",
                        "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"]
        }
        if !info.isEmpty { objects.append("<< \(info) >>") }
        var file = "%PDF-1.4\n", table = "0000000000 65535 f \n"
        for (index, object) in objects.enumerated() {
            table += String(format: "%010d 00000 n \n", file.utf8.count)
            file += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let start = file.utf8.count
        file += "xref\n0 \(objects.count + 1)\n\(table)trailer\n<< /Size \(objects.count + 1) /Root 1 0 R\(info.isEmpty ? "" : " /Info \(objects.count) 0 R") >>\nstartxref\n\(start)\n%%EOF\n"
        return Data(file.utf8)
    }

    /// The lines of a page of ordinary sentences, each a little longer than `width` letters and different from the others.
    static func prose(page: Int, lines count: Int, width: Int) -> [String] {
        var lines: [String] = [], next = page * 17
        while lines.count < count {
            var line = ""
            while line.count < width { line += (line.isEmpty ? "" : " ") + words[next % words.count]; next += 1 }
            lines.append(line)
        }
        return lines
    }
    private static let words = """
        The tide went out before the sun was up and left the long sand bare as far as the old pier. Two boats lay on their sides. \
        A dog ran after the gulls while the first of the fishermen came down with his lamp still lit, looked at the sky for a sign of rain, \
        and found none. By noon the harbor was loud again. Children carried buckets over the rocks, and somebody sold warm bread from a cart near the wall. \
        My grandmother used to say that a town by the water never sleeps, it only listens. I believed her for years. Then one winter the ferry stopped, \
        the shops closed early, and we learned how quiet a street can be when nobody is waiting for anything. In spring the paint came out, \
        blue for the doors and white for the boats, and every ladder on the hill was lent twice before breakfast.
        """.split(separator: " ").map(String.init)
}
