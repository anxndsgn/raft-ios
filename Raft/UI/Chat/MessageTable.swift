import Foundation

/// A GFM table in a message: a header row, a delimiter row of as many cells (`| :-- | --: |`),
/// then the rows. Cells are inline Markdown, unparsed. Every row has as many cells as the header.
struct MessageTable: Hashable, Sendable {
    enum Alignment: Hashable, Sendable { case leading, center, trailing }

    var header: [String]
    var alignments: [Alignment]
    var rows: [[String]]

    var columnCount: Int { header.count }

    /// The table whose header is `lines[index]`, and the index after its last row. Nil unless the
    /// next line is a delimiter row of the same number of cells: the lines stay text (malformed,
    /// or still being written). `maxIndent`: how far its first line may be indented.
    static func parse(_ lines: [String], at index: Int, maxIndent: Int) -> (table: MessageTable, next: Int)? {
        guard index + 1 < lines.count, hasPipe(lines[index]), hasPipe(lines[index + 1]),
              startsRow(lines[index], maxIndent: maxIndent), startsRow(lines[index + 1], maxIndent: maxIndent),
              let alignments = delimiter(lines[index + 1]) else { return nil }
        let header = cells(lines[index])
        guard header.count == alignments.count else { return nil }
        var rows: [[String]] = []
        var cursor = index + 2
        // To the first line that is no row: blank, without a pipe, or another block's start.
        while cursor < lines.count, hasPipe(lines[cursor]), startsRow(lines[cursor], maxIndent: maxIndent) {
            var row = Array(cells(lines[cursor]).prefix(header.count))
            row.append(contentsOf: repeatElement("", count: header.count - row.count))
            rows.append(row)
            cursor += 1
        }
        return (MessageTable(header: header, alignments: alignments, rows: rows), cursor)
    }

    private static func startsRow(_ line: String, maxIndent: Int) -> Bool {
        guard MessageBlocks.indentation(line) <= maxIndent else { return false }
        return line.first(where: { $0 != " " && $0 != "\t" }) != ">"
            && MessageBlocks.listItem(line) == nil
            && MessageBlocks.fence(line) == nil
            && MessageBlocks.heading(line) == nil
    }

    /// Whether `line` has a pipe that is not escaped.
    static func hasPipe(_ line: String) -> Bool {
        guard line.utf8.contains(UInt8(ascii: "|")) else { return false }
        var escaped = false
        for character in line {
            if character == "|", !escaped { return true }
            escaped = character == "\\"
        }
        return false
    }

    /// The row's cells, trimmed; the pipes at both ends are optional, `\|` is a pipe in a cell.
    static func cells(_ line: String) -> [String] {
        var result: [String] = []
        var cell = ""
        var escaped = false
        var closed = false
        for character in line.trimmingCharacters(in: .whitespaces) {
            closed = false
            if character == "|" {
                if escaped {
                    cell.removeLast()
                    cell.append("|")
                } else {
                    result.append(cell)
                    cell = ""
                    closed = true
                }
            } else {
                cell.append(character)
            }
            escaped = character == "\\"
        }
        if !closed { result.append(cell) }
        // What stands before a leading pipe.
        if result.count > 1, result[0].isEmpty { result.removeFirst() }
        return result.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// The alignments of a delimiter row; nil when `line` is not one.
    static func delimiter(_ line: String) -> [Alignment]? {
        var alignments: [Alignment] = []
        for cell in cells(line) {
            var dashes = Substring(cell)
            let leading = dashes.first == ":"
            if leading { dashes.removeFirst() }
            let trailing = dashes.last == ":"
            if trailing { dashes.removeLast() }
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            alignments.append(leading && trailing ? .center : trailing ? .trailing : .leading)
        }
        return alignments.isEmpty ? nil : alignments
    }
}
