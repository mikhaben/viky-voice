import Foundation

enum WelcomeStep: String, CaseIterable, Sendable {
    case hello
    case microphone
    case firstWords
    case typing
    case rewrite
    case more
    case look

    var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

enum WelcomeRewrite: String, CaseIterable, Sendable {
    case asSaid = "As I said it"
    case email = "Email"
    case toDoList = "To-do list"
    case spanish = "Spanish"
}

enum WelcomeScene: String, CaseIterable, Sendable {
    case meetings = "take notes in meetings"
    case agents = "talk to your coding agents"
    case offline = "work without internet"
}

struct SpokenWord: Equatable, Sendable {
    let text: String
    var isFiller = false
}

struct HeardWords: Equatable, Sendable {
    let text: String
    let seconds: Double

    var count: Int { text.split(whereSeparator: \.isWhitespace).count }
}

struct WelcomeScript: Equatable, Sendable {
    static let typingWordsPerMinute = 40.0
    static let rewriteSource =
        "tell Omar the mockups are ready and we show them Thursday at ten and ask him to book the room"

    let firstName: String?

    init(fullName: String = NSFullUserName()) {
        let first = fullName.split(separator: " ").first.map(String.init) ?? ""
        firstName = first.contains(where: \.isLetter) && first.count <= 14 ? first : nil
    }

    func words(for step: WelcomeStep) -> [SpokenWord] {
        switch step {
        case .firstWords:
            Self.words("hi Viky *um \(firstName.map { "I’m \($0)" } ?? "it’s me") and I write *uh far too many emails")
        case .typing:
            Self.words("running ten minutes late grab us a table by the window")
        case .hello, .microphone, .rewrite, .more, .look:
            []
        }
    }

    func text(for rewrite: WelcomeRewrite) -> String {
        switch rewrite {
        case .asSaid:
            "Tell Omar the mockups are ready and we show them Thursday at ten. And ask him to book the room."
        case .email:
            "Hi Omar,\nThe mockups are ready. We’re showing them on Thursday at ten. Could you book the room?\nThanks,\n\(firstName ?? "Nina")"
        case .toDoList:
            "☐ Tell Omar the mockups are ready\n☐ Book the room for Thursday at ten"
        case .spanish:
            "Dile a Omar que los bocetos están listos y que los enseñamos el jueves a las diez. Y pídele que reserve la sala."
        }
    }

    static func speed(of heard: HeardWords) -> String {
        let words = "\(heard.count) \(heard.count == 1 ? "word" : "words")"
        let typing = Int((Double(heard.count) / typingWordsPerMinute * 60).rounded())
        let speaking = max(1, Int(heard.seconds.rounded()))
        guard typing > speaking else { return "\(words), and you didn’t touch the keyboard." }
        let unit = speaking == 1 ? "second" : "seconds"
        return "\(words) in \(speaking) \(unit). Typing them takes most people \(typing)."
    }

    private static func words(_ line: String) -> [SpokenWord] {
        line.split(separator: " ").map {
            $0.hasPrefix("*") ? SpokenWord(text: String($0.dropFirst()), isFiller: true) : SpokenWord(text: String($0))
        }
    }
}
