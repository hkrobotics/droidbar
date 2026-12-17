
import Testing
@testable import DroidbarCore

@Test func verificationCodes() {
    #expect(oneTimeCode("OTP 012345") == "012345")
    #expect(oneTimeCode("order 123456") == nil)
    #expect(oneTimeCode("code 1234 or 5678") == nil)
}

@Test func quickOpenNeedsConnection() { #expect(Snapshot.empty.quickOpenDevice == nil) }
