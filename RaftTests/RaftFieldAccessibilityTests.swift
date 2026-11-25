import Testing
@testable import Raft

struct RaftFieldAccessibilityTests {
    @Test func readsTypedText() {
        #expect(RaftField.accessibilityValue(text: "chat.example.org", placeholder: "raft.example.com", masked: false) == "chat.example.org")
    }

    @Test func readsPlaceholderWhenEmpty() {
        #expect(RaftField.accessibilityValue(text: "", placeholder: "you@example.com", masked: false) == "you@example.com")
        #expect(RaftField.accessibilityValue(text: "", placeholder: "", masked: true) == "")
    }

    @Test func masksHiddenPassword() {
        #expect(RaftField.accessibilityValue(text: "s3cret", placeholder: "", masked: true) == "••••••")
        #expect(RaftField.accessibilityValue(text: "s3cret", placeholder: "", masked: false) == "s3cret")
    }
}

struct RaftFieldAccessibilityErrorTests {
    @Test func keepsTypedTextAndAddsError() {
        #expect(RaftField.accessibilityValue(text: "https://nope.invalid", placeholder: "https://raft.example.com", masked: false, error: "Couldn’t reach that address.")
            == "https://nope.invalid, Couldn’t reach that address.")
        #expect(RaftField.accessibilityValue(text: "", placeholder: "", masked: false, error: "Enter an address.") == "Enter an address.")
    }
}
