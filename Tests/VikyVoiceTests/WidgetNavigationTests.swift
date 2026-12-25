import Testing

@testable import VikyVoice

@MainActor
@Suite("Widget navigation", .serialized)
struct WidgetNavigationTests {
    @Test("the highlighted setting clears on its own, and a newer one is not cut short by the older timer")
    func highlightExpires() async {
        let manager = WindowManager.shared
        manager.highlight(.apiKey("groq"))
        #expect(manager.highlightedSetting == .apiKey("groq"))
        try? await Task.sleep(for: .milliseconds(1_500))
        manager.highlight(.apiKey("openai"))
        try? await Task.sleep(for: .milliseconds(1_500))
        #expect(manager.highlightedSetting == .apiKey("openai"))
        try? await Task.sleep(for: .milliseconds(1_500))
        #expect(manager.highlightedSetting == nil)
    }
}
