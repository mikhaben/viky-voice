import Foundation
import SwiftParser
import SwiftSyntax

struct ImportDeclaration: Encodable {
    let module: String
    let line: Int
}

struct LifecycleCall: Encodable {
    let name: String
    let line: Int
}

struct ForbiddenUICall: Encodable {
    let symbol: String
    let line: Int
}

struct SourceFacts: Encodable {
    let imports: [ImportDeclaration]
    let suppressions: [Int]
    let lifecycleCalls: [LifecycleCall]
    let forbiddenUICalls: [ForbiddenUICall]
}

final class SourceCollector: SyntaxVisitor {
    private static let blockedDirectCalls: Set<String> = [
        "AXIsProcessTrusted",
        "AXIsProcessTrustedWithOptions",
        "CGPreflightPostEventAccess",
        "AVAudioPlayer",
        "AVAudioFile",
        "AVSpeechSynthesizer",
    ]
    private static let blockedTypeBases: Set<String> = [
        "Keychain",
        "SMAppService",
        "AVCaptureDevice",
        "MicrophoneCatalog",
        "AVSpeechSynthesisVoice",
    ]
    private static let blockedMembersByBase: [String: Set<String>] = [
        "LoginItem": ["state", "setEnabled", "request", "isInstalled", "installHint"],
        "SystemSounds": ["available"],
        "AppDataLocations": ["all", "size", "removeAllDataDetailed"],
        "FileManager": ["default"],
        "TTSCatalog": ["kokoroVoices", "localVoices", "systemVoices", "defaultLocalVoice"],
        "ClonedVoiceStore": ["clonedVoiceURL"],
    ]

    let locations: SourceLocationConverter
    var imports: [ImportDeclaration] = []
    var lifecycleCalls: [LifecycleCall] = []
    var forbiddenUICalls: [ForbiddenUICall] = []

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

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        if let member = node.calledExpression.as(MemberAccessExprSyntax.self) {
            let name = member.declName.baseName.text
            if name == "onAppear" || name == "task" {
                lifecycleCalls.append(
                    LifecycleCall(
                        name: name,
                        line: locations.location(for: member.declName.positionAfterSkippingLeadingTrivia).line
                    )
                )
            }
        } else if let ref = node.calledExpression.as(DeclReferenceExprSyntax.self) {
            let name = ref.baseName.text
            if name == "onAppear" || name == "task" {
                lifecycleCalls.append(
                    LifecycleCall(
                        name: name,
                        line: locations.location(for: ref.positionAfterSkippingLeadingTrivia).line
                    )
                )
            }
            if Self.blockedDirectCalls.contains(name) {
                forbiddenUICalls.append(
                    ForbiddenUICall(
                        symbol: name,
                        line: locations.location(for: ref.positionAfterSkippingLeadingTrivia).line
                    )
                )
            }
        }
        return .visitChildren
    }

    override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        if let base = node.base?.as(DeclReferenceExprSyntax.self)?.baseName.text {
            let member = node.declName.baseName.text
            if Self.blockedTypeBases.contains(base)
                || (Self.blockedMembersByBase[base]?.contains(member) == true)
            {
                forbiddenUICalls.append(
                    ForbiddenUICall(
                        symbol: "\(base).\(member)",
                        line: locations.location(for: node.positionAfterSkippingLeadingTrivia).line
                    )
                )
            }
        }
        return .visitChildren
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
    let collector = SourceCollector(locations: locations)
    collector.walk(tree)
    var suppressions: [Int] = []
    for token in tree.tokens(viewMode: .sourceAccurate) {
        suppressions += suppressionLines(in: token.leadingTrivia, from: token.position, locations: locations)
        suppressions += suppressionLines(
            in: token.trailingTrivia, from: token.endPositionBeforeTrailingTrivia, locations: locations)
    }
    facts[path] = SourceFacts(
        imports: collector.imports,
        suppressions: suppressions,
        lifecycleCalls: collector.lifecycleCalls,
        forbiddenUICalls: collector.forbiddenUICalls
    )
}
FileHandle.standardOutput.write(try JSONEncoder().encode(facts))
