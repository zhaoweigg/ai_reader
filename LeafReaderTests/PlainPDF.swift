import Foundation

/// A PDF of plain text lines, for the engine and the UI tests. Not `UIGraphicsPDFRenderer`: PDFKit
/// loses the lines of a PDF that iOS drew soon after its pages are on screen, with or without Leaf,
/// and then selects parts of them only.
enum PlainPDF {
    /// Each page's lines, 40 pt from the left; `top` and `spacing` place their baselines from the top of the paper.
    static func data(_ pages: [[String]], size: CGSize = CGSize(width: 420, height: 595), fontSize: CGFloat, top: CGFloat, spacing: CGFloat) -> Data {
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>",
                       "<< /Type /Pages /Count \(pages.count) /Kids [\(pages.indices.map { "\(4 + $0 * 2) 0 R" }.joined(separator: " "))] >>",
                       "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
        for (index, lines) in pages.enumerated() {
            let content = lines.enumerated().map { "BT /F1 \(fontSize) Tf 40 \(size.height - top - CGFloat($0.offset) * spacing) Td (\($0.element)) Tj ET" }.joined(separator: "\n")
            objects += ["<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(size.width) \(size.height)] /Resources << /Font << /F1 3 0 R >> >> /Contents \(5 + index * 2) 0 R >>",
                        "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"]
        }
        var file = "%PDF-1.4\n", table = "0000000000 65535 f \n"
        for (index, object) in objects.enumerated() {
            table += String(format: "%010d 00000 n \n", file.utf8.count)
            file += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let start = file.utf8.count
        file += "xref\n0 \(objects.count + 1)\n\(table)trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
        return Data(file.utf8)
    }
}
