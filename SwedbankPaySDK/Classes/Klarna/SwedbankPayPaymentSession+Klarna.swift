//
// Copyright 2026 Swedbank AB
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import UIKit

/// The native Klarna attempt (ESY-9014). The session calls in from a few hooks; `KlarnaAttempt` decides the
/// next step, this extension carries it out: it follows Klarna operations, hands the wallet-sdk task to the
/// `SwedbankPaySDKKlarna` add-on, shows and dismisses its view, and ends the attempt.
extension SwedbankPaySDK.SwedbankPayPaymentSession {
    /// Ends an ongoing Klarna attempt so it can't drive the session any further. A handed-off Klarna
    /// view is cancelled; with `failHandedOffAttempt` the attempt is also failed as UserCancelled.
    ///
    /// - returns: `true` when fail-payment-attempt was sent; its response then drives the session.
    @discardableResult
    func retireKlarnaAttempt(failHandedOffAttempt: Bool) -> Bool {
        guard let attempt = klarnaAttempt else {
            return false
        }

        if attempt.phase == .taskHandedOff {
            dismissKlarnaViewIfShown()
            let authorization = attempt.handOff?.authorization
            DispatchQueue.main.async {
                authorization?.cancel()
            }

            if failHandedOffAttempt {
                failKlarnaAttempt(problemType: .userCancelled, errorCode: nil)
                return true
            }
        }

        if instrument == .klarna {
            instrument = nil
        }
        klarnaAttempt = nil
        return false
    }

    func performKlarnaStep(_ step: KlarnaStep) {
        switch step {
        case .follow(let operation):
            followKlarnaStep(operation)
        case .handOff(let accomplishAuthentication, let clientToken, let billingAddress, let shippingAddress):
            let request = SwedbankPaySDK.KlarnaAuthorizationRequest(clientToken: clientToken,
                                                                    returnURL: orderInfo?.paymentUrl,
                                                                    billingAddress: billingAddress,
                                                                    shippingAddress: shippingAddress)
            startKlarnaAuthorization(accomplishAuthenticationOperation: accomplishAuthentication, request: request)
        case .fail(let errorCode):
            failKlarnaAttempt(problemType: .technicalError, errorCode: errorCode)
        }
    }

    /// Follows the Klarna method's expand-method, the attempt's first step.
    func startKlarnaExpand(_ expandMethod: OperationOutputModel) {
        klarnaAttempt?.expand()
        instrument = nil // the rest of the attempt is driven by klarnaAttempt, not by the instrument
        followKlarnaStep(expandMethod)
    }

    /// The session reported a problem: the server ended the attempt, unless Klarna's view is up (its result ends it).
    func retireKlarnaAttemptOnSessionProblem() {
        if klarnaAttempt?.phase != .taskHandedOff {
            retireKlarnaAttempt(failHandedOffAttempt: false)
        }
    }

    /// `abortPaymentSession()` while Klarna's view is up: after preparation the attempt is failed as cancelled,
    /// not aborted (ESY-9014).
    ///
    /// - returns: `true` when there was a Klarna hand-off to abort.
    func abortKlarnaHandOff() -> Bool {
        guard klarnaAttempt?.phase == .taskHandedOff else {
            return false
        }
        retireKlarnaAttempt(failHandedOffAttempt: true)

        BeaconService.shared.log(type: .sdkMethodInvoked(name: "abortPaymentSession",
                                                         succeeded: true,
                                                         values: ["instrument": SwedbankPaySDK.PaymentAttemptInstrument.klarna.paymentMethod]))
        return true
    }

    /// The payment URL opened while Klarna's view is up: Klarna returns to the app on it, and the Klarna result,
    /// not a re-fetch, drives the session from here.
    ///
    /// - returns: `true` when the URL was handled.
    func handleKlarnaCallbackUrl(_ url: URL) -> Bool {
        guard klarnaAttempt?.phase == .taskHandedOff else {
            return false
        }
        BeaconService.shared.log(type: .clientAppCallback(values: ["callbackUrl": url.absoluteString]))
        return true
    }

    /// Whether a failed request is a Klarna step with an uncertain result. Such a step is never replayed blindly:
    /// the session is re-fetched and the step is followed once more only if it's advertised again.
    func isUncertainKlarnaResult(router: EndpointRouter?, operation: OperationOutputModel, originalOperation: OperationOutputModel?) -> Bool {
        guard router?.isKlarnaOperation == true, originalOperation == nil else {
            return false
        }
        return !(operation.rel.map { klarnaAttempt?.hasRefollowed($0) ?? false } ?? false)
    }

    /// The problem for a Klarna step that failed for good, or `nil` when `router` isn't a Klarna step. The attempt
    /// ends here; retrying re-fetches the session instead of replaying the request.
    func klarnaRequestFailedProblem(error: Error, router: EndpointRouter?) -> SwedbankPaySDK.PaymentSessionProblem? {
        guard router?.isKlarnaOperation == true, let sessionURL = initialSessionURL else {
            return nil
        }
        retireKlarnaAttempt(failHandedOffAttempt: false)
        return .paymentSessionAPIRequestFailed(error: error, retry: {
            self.makeRequest(router: .getPayment, operation: self.sessionOperation(for: sessionURL))
        })
    }

    /// Follows a Klarna step's operation and records it in the attempt.
    private func followKlarnaStep(_ operation: OperationOutputModel) {
        guard let rel = operation.rel, let router = KlarnaAttempt.router(for: rel) else {
            // KlarnaAttempt.nextStep chose an operation KlarnaAttempt.router(for:) has no request for: a programming
            // error. End the attempt instead of leaving the payer waiting.
            assertionFailure("No request for Klarna step \(String(describing: operation.rel))")
            failKlarnaAttempt(problemType: .technicalError, errorCode: "KlarnaUnknownStep")
            return
        }
        klarnaAttempt?.recordFollowed(rel)
        makeRequest(router: router, operation: operation)
    }

    /// Reports a failed or cancelled Klarna attempt with the advertised fail-payment-attempt
    /// (after preparation, failure is used instead of abort) and clears the attempt.
    private func failKlarnaAttempt(problemType: FailPaymentAttemptProblemType, errorCode: String?) {
        let failPaymentAttempt = ongoingModel.flatMap { model in
            model.paymentSession.methods?
                .firstMethod(withName: SwedbankPaySDK.PaymentAttemptInstrument.klarna.paymentMethod)?
                .operations?.firstOperation(withRel: .failPaymentAttempt)
            ?? model.operations?.firstOperation(withRel: .failPaymentAttempt)
            ?? model.paymentSession.allMethodOperations.firstOperation(withRel: .failPaymentAttempt)
        }

        instrument = nil
        klarnaAttempt = nil

        if let failPaymentAttempt {
            makeRequest(router: .failPaymentAttempt(problemType: problemType, errorCode: errorCode), operation: failPaymentAttempt)
        } else {
            // Nowhere legal to report the failure: abort is not allowed after preparation
            DispatchQueue.main.async {
                self.delegate?.sdkProblemOccurred(problem: .paymentSessionEndStateReached)

                BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                                   succeeded: self.delegate != nil,
                                                                   values: ["problem": SwedbankPaySDK.PaymentSessionProblem.paymentSessionEndStateReached.rawValue]))
            }
        }
    }

    private func startKlarnaAuthorization(accomplishAuthenticationOperation: OperationOutputModel,
                                          request: SwedbankPaySDK.KlarnaAuthorizationRequest) {
        guard let authorization = klarna else {
            // The app removed the Klarna add-on after starting the attempt
            failKlarnaAttempt(problemType: .technicalError, errorCode: "KlarnaNotAvailable")
            return
        }
        let handOffID = UUID()

        klarnaAttempt?.startHandOff(KlarnaAttempt.HandOff(id: handOffID,
                                                          authorization: authorization,
                                                          accomplishAuthentication: accomplishAuthenticationOperation))
        instrument = nil // the rest of the attempt is driven by klarnaAttempt

        DispatchQueue.main.async { [weak self] in
            authorization.authorize(request, show: { viewController in
                self?.showKlarnaView(viewController, handOffID: handOffID)
            }, completion: { result in
                self?.klarnaAuthorizationFinished(result, handOffID: handOffID)
            })
        }
    }

    /// The current hand-off, if `handOffID` identifies it.
    private func currentKlarnaHandOff(_ handOffID: UUID) -> KlarnaAttempt.HandOff? {
        guard let handOff = klarnaAttempt?.handOff, handOff.id == handOffID else {
            return nil
        }
        return handOff
    }

    /// Asks the delegate to show the add-on's Klarna view, once per hand-off and only while it's current.
    private func showKlarnaView(_ viewController: UIViewController, handOffID: UUID) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.showKlarnaView(viewController, handOffID: handOffID) }
            return
        }
        guard let handOff = currentKlarnaHandOff(handOffID), !handOff.viewShown else {
            return
        }

        klarnaAttempt?.setViewShown(true)
        delegate?.showKlarnaViewController(viewController: viewController)

        BeaconService.shared.log(type: .sdkCallbackInvoked(name: "showKlarnaViewController",
                                                           succeeded: delegate != nil,
                                                           values: nil))
    }

    /// Asks the delegate to dismiss the Klarna view, if it was asked to show it for this hand-off.
    private func dismissKlarnaViewIfShown() {
        guard klarnaAttempt?.handOff?.viewShown == true else {
            return
        }
        klarnaAttempt?.setViewShown(false)

        DispatchQueue.main.async {
            self.delegate?.dismissKlarnaViewController()

            BeaconService.shared.log(type: .sdkCallbackInvoked(name: "dismissKlarnaViewController",
                                                               succeeded: self.delegate != nil,
                                                               values: nil))
        }
    }

    private func klarnaAuthorizationFinished(_ result: SwedbankPaySDK.KlarnaAuthorizationResult, handOffID: UUID) {
        guard Thread.isMainThread else {
            // The add-on should deliver on main; hop there so a result is handled the same way from any thread
            DispatchQueue.main.async { self.klarnaAuthorizationFinished(result, handOffID: handOffID) }
            return
        }
        // Act on the first result of the current hand-off only; duplicate or stale callbacks are ignored
        guard let handOff = currentKlarnaHandOff(handOffID) else {
            return
        }

        dismissKlarnaViewIfShown()

        switch result {
        case .approved:
            // wallet-sdk task completed: follow the parent accomplish-authentication, bodyless
            klarnaAttempt?.completeHandOff()
            followKlarnaStep(handOff.accomplishAuthentication)
        case .cancelled:
            failKlarnaAttempt(problemType: .userCancelled, errorCode: nil)
        case .failed(let errorCode):
            failKlarnaAttempt(problemType: .technicalError, errorCode: errorCode)
        }
    }
}
