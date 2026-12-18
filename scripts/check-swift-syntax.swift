import Foundation
import SwiftParser
import SwiftSyntax

struct ImportDeclaration: Encodable {
    let module: String
    let line: Int
}

struct SourceFacts: Encodable {
    let imports: [ImportDeclaration]
    let suppressions: [Int]
}

final class ImportCollector: SyntaxVisitor {
    let locations: SourceLocationConverter
    var imports: [ImportDeclaration] = []

    init(locations: SourceLocationConverter) {
        self.locations = locations
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: ImportDeclSyntax) -> SyntaxVisitorContinueKind {
        if let name = node.path.first?.name {
            imports.append(
                ImportDeclaration(
                    module: name.text.trimmingCharacters(in: CharacterSet(charactersIn: "`")),
                    line: locations.location(for: node.importKeyword.positionAfterSkippingLeadingTrivia).line))
        }
        return .skipChildren
    }
}

let suppression = #/^\s*(?:swiftlint:\s*disable|swift-format-ignore(?:-file)?)(?=\s|:|$)/#

func suppressionLines(
    in trivia: Trivia, from start: AbsolutePosition, locations: SourceLocationConverter
) -> [Int] {
    var position = start
    var lines: [Int] = []
    for piece in trivia {
        switch piece {
        case .lineComment(let comment), .blockComment(let comment),
            .docLineComment(let comment), .docBlockComment(let comment):
            let body = comment.trimmingCharacters(in: CharacterSet(charactersIn: "/*"))
            if body.prefixMatch(of: suppression) != nil {
                lines.append(locations.location(for: position).line)
            }
        default:
            break
        }
        position += piece.sourceLength
    }
    return lines
}

let paths = try JSONDecoder().decode([String].self, from: FileHandle.standardInput.readDataToEndOfFile())
var facts: [String: SourceFacts] = [:]
for path in paths {
    let source = try String(contentsOfFile: path, encoding: .utf8)
    let tree = Parser.parse(source: source)
    let locations = SourceLocationConverter(fileName: path, tree: tree)
    let collector = ImportCollector(locations: locations)
    collector.walk(tree)
    var suppressions: [Int] = []
    for token in tree.tokens(viewMode: .sourceAccurate) {
        suppressions += suppressionLines(in: token.leadingTrivia, from: token.position, locations: locations)
        suppressions += suppressionLines(
            in: token.trailingTrivia, from: token.endPositionBeforeTrailingTrivia, locations: locations)
    }
    facts[path] = SourceFacts(imports: collector.imports, suppressions: suppressions)
}
FileHandle.standardOutput.write(try JSONEncoder().encode(facts))
