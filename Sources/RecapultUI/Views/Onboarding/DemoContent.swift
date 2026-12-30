import Foundation

/// Made-up content used to render screenshots. No real recording or model is involved.
public enum DemoTab: String, CaseIterable, Sendable {
    case transcript, summary, ask
}

/// Stands in for a configured model so the AI tabs render without downloading one.
final class DemoAssistantService: AssistantService {
    override init() {
        super.init()
        state = .idle
    }
}

enum DemoContent {
    static let transcript = """
    Okay, let's get started. The main thing today is whether the booking app ships on the fourteenth.

    Payments are working end to end in testing. The one gap is refunds: right now someone on support has to do them by hand.

    How many refunds are we expecting in the first month? Probably under twenty. Then I'm comfortable doing them by hand at launch.

    Agreed. We ship on the fourteenth without automated refunds, and Priya writes the support steps by Friday.

    Sam, where are we on the reminder emails? Built, but not tested on Outlook. I can finish that on Wednesday.

    One open question: do we show the cancellation fee before or after someone picks a time? Let's test both with five people next week.
    """

    static let summary = """
    ## TL;DR
    The booking app ships on the 14th. Refunds will be handled by hand at launch.

    ## Key Decisions
    - Ship on the 14th without automated refunds (fewer than 20 refunds expected in month one)

    ## Action Items
    - **Priya**: write the support steps for manual refunds, by Friday
    - **Sam**: test reminder emails on Outlook, Wednesday

    ## Open Questions
    - Show the cancellation fee before or after someone picks a time? To be tested with five people next week
    """

    static let question = "What is still blocking the launch?"

    static let answer = """
    Nothing was called a blocker. Two tasks are still open before the 14th:

    - Priya's support steps for manual refunds (due Friday)
    - Sam's Outlook test of the reminder emails (Wednesday)
    """

    static var recordings: [RecordingItem] {
        func item(_ title: String, _ date: String, _ duration: String, _ color: String, _ text: String, _ summary: String = "") -> RecordingItem {
            var recording = RecordingItem(id: UUID(), title: title, date: date, duration: duration,
                                          preview: text, colorName: color, isActive: false,
                                          startDate: nil, createdAt: Date(), summary: summary)
            recording.lastSummarizedTranscript = summary.isEmpty ? "" : text
            return recording
        }
        return [
            item("Booking app launch check-in", "Today, 10:00", "18 min", "blue", transcript, summary),
            item("Design review: onboarding", "Yesterday, 15:30", "32 min", "purple", "The second screen asks for too much at once."),
            item("Weekly planning", "Monday, 09:15", "24 min", "green", "Three things for this week."),
        ]
    }
}
