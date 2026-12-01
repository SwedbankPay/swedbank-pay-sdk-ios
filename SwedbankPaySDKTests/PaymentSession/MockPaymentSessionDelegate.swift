import Foundation
import UIKit
import XCTest
@testable import SwedbankPaySDK

/// Records payment session delegate callbacks. Callbacks may arrive on any thread.
final class MockPaymentSessionDelegate: SwedbankPaySDKPaymentSessionDelegate {
    private let lock = NSLock()
    private var _events: [String] = []
    private var expectations: [String: XCTestExpectation] = [:]

    private(set) var fetchedInstruments: [SwedbankPaySDK.AvailableInstrument]?
    private(set) var lastSdkProblem: SwedbankPaySDK.PaymentSessionProblem?
    /// Klarna show/dismiss callbacks that arrived off the main thread.
    private(set) var offMainKlarnaCallbacks = 0

    var events: [String] {
        lock.lock(); defer { lock.unlock() }
        return _events
    }

    /// Expectation fulfilled the first time `event` is recorded ("fetched", "complete",
    /// "canceled", "sessionProblem", "sdkProblem:<rawValue>").
    func expect(_ event: String) -> XCTestExpectation {
        lock.lock(); defer { lock.unlock() }
        let expectation = XCTestExpectation(description: event)
        if _events.contains(event) {
            expectation.fulfill()
        } else {
            expectations[event] = expectation
        }
        return expectation
    }

    private func record(_ event: String) {
        lock.lock()
        _events.append(event)
        let expectation = expectations.removeValue(forKey: event)
        lock.unlock()
        expectation?.fulfill()
    }

    func paymentSessionComplete() { record("complete") }
    func paymentSessionCanceled() { record("canceled") }

    func paymentSessionFetched(availableInstruments: [SwedbankPaySDK.AvailableInstrument]) {
        lock.lock(); fetchedInstruments = availableInstruments; lock.unlock()
        record("fetched")
    }

    func sessionProblemOccurred(problem: SwedbankPaySDK.ProblemDetails) { record("sessionProblem") }

    func sdkProblemOccurred(problem: SwedbankPaySDK.PaymentSessionProblem) {
        lock.lock(); lastSdkProblem = problem; lock.unlock()
        record("sdkProblem:\(problem.rawValue)")
    }

    func show3DSecureViewController(viewController: UIViewController) { record("show3DS") }
    func dismiss3DSecureViewController() { record("dismiss3DS") }
    func showKlarnaViewController(viewController: UIViewController) { recordKlarna("showKlarna") }
    func dismissKlarnaViewController() { recordKlarna("dismissKlarna") }

    private func recordKlarna(_ event: String) {
        if !Thread.isMainThread {
            lock.lock(); offMainKlarnaCallbacks += 1; lock.unlock()
        }
        record(event)
    }

    func showSwedbankPaySDKController(viewController: SwedbankPaySDKController) { record("showSDKController") }
}
