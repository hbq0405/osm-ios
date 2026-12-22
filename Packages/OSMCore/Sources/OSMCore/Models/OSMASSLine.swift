import Foundation

/// One event of an ASS script the way FFmpeg hands it over:
/// `ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text`, with override tags in the text.
public enum OSMASSLine {
    /// The words alone, without tags and drawings. `nil` when nothing readable is left.
    public static func plainText(_ line: String) -> String? {
        let fields = line.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
        var rest = fields.count == 9 ? fields[8] : line[...]
        var text = ""
        // Between `\p1` and `\p0` the text is a list of coordinates.
        var isDrawing = false
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            if !isDrawing { text += rest[..<open] }
            for tag in rest[open...close].matches(of: #/\\p\s*(\d*)(?=[\\})])/#) {
                isDrawing = (Int(tag.output.1) ?? 0) > 0
            }
            rest = rest[rest.index(after: close)...]
        }
        if !isDrawing { text += rest }
        text = text
            .replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\h", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// PingFang is on every iPhone, but in a format only Apple's own text drawing understands. A script or line that
    /// names it gets `family` instead.
    public static func replacingPingFang(in script: String, with family: String) -> String {
        guard script.contains("PingFang") else { return script }
        let weight = #/PingFang ?(?:SC|TC|HK|MO)(?:[- ](?:Ultralight|Thin|Light|Regular|Medium|Semibold))?/#
        return script.replacing(weight, with: family)
    }
}
