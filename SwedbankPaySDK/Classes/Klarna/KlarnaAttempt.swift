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

import Foundation

/// What a Klarna attempt does next with a fetched session.
enum KlarnaStep: Equatable {
    /// Follow this advertised Klarna operation.
    case follow(OperationOutputModel)
    /// Hand the wallet-sdk task's ClientToken and the payer's addresses to the Klarna add-on;
    /// `accomplishAuthentication` is followed once Klarna approves.
    case handOff(accomplishAuthentication: OperationOutputModel, clientToken: String,
                 billingAddress: SwedbankPaySDK.KlarnaAddress?, shippingAddress: SwedbankPaySDK.KlarnaAddress?)
    /// End the attempt with fail-payment-attempt (technical error) and this error code.
    case fail(errorCode: String)
}

/// One native Klarna attempt (ESY-9014): how far it has come, which steps it has followed, and which step
/// it takes next.
///
/// The steps are expand-method → create-assessment → prepare-authentication → accomplish-authentication
/// (wallet-sdk task, handed to the Klarna add-on) → accomplish-authentication → create-authorization →
/// finalize-payment-attempt. Only advertised operations are followed, each once. A step whose request had an
/// uncertain result is followed once more if a fresh session advertises it again.
struct KlarnaAttempt {
    enum Phase {
        case started        // makeNativePaymentAttempt(.klarna) called, expand-method not yet followed
        case expanded       // expand-method followed
        case taskHandedOff  // wallet-sdk task handed to the Klarna add-on, waiting for its result
        case taskCompleted  // Klarna approved; following accomplish-authentication / create-authorization / finalize-payment-attempt
    }

    /// The wallet-sdk task handed to the Klarna add-on.
    struct HandOff {
        /// Results carrying another ID are from an earlier hand-off and are ignored.
        let id: UUID
        /// Kept for this attempt even if the app clears `SwedbankPayPaymentSession.klarna`.
        let authorization: SwedbankPaySDKKlarnaAuthorizing
        /// Followed once Klarna approves.
        let accomplishAuthentication: OperationOutputModel
        /// Whether the delegate was asked to show this hand-off's Klarna view.
        var viewShown = false
    }

    /// Changed only by the methods below, so `handOff` is set exactly while the phase is `.taskHandedOff`.
    private(set) var phase: Phase = .started
    private(set) var handOff: HandOff? = nil

    /// expand-method is being followed.
    mutating func expand() {
        phase = .expanded
    }

    /// The wallet-sdk task goes to the Klarna add-on.
    mutating func startHandOff(_ handOff: HandOff) {
        phase = .taskHandedOff
        self.handOff = handOff
    }

    /// Klarna approved: the hand-off is over.
    mutating func completeHandOff() {
        phase = .taskCompleted
        handOff = nil
    }

    /// Records whether the delegate was asked to show the current hand-off's Klarna view.
    mutating func setViewShown(_ shown: Bool) {
        handOff?.viewShown = shown
    }

    /// The step whose last request had an uncertain result.
    private(set) var uncertainRel: OperationRel? = nil
    private var followedRels: Set<OperationRel> = []
    private var refollowedRels: Set<OperationRel> = []

    /// A step may be followed when it hasn't been followed in this attempt, or once more when its last
    /// request had an uncertain result.
    func mayFollow(_ rel: OperationRel) -> Bool {
        if !followedRels.contains(rel) {
            return true
        }
        return uncertainRel == rel && !refollowedRels.contains(rel)
    }

    /// Whether the step has already been followed a second time.
    func hasRefollowed(_ rel: OperationRel) -> Bool {
        refollowedRels.contains(rel)
    }

    mutating func recordFollowed(_ rel: OperationRel) {
        if followedRels.contains(rel) {
            refollowedRels.insert(rel)
        }
        followedRels.insert(rel)
        if uncertainRel == rel {
            uncertainRel = nil
        }
    }

    mutating func markUncertain(_ rel: OperationRel?) {
        uncertainRel = rel
    }

    /// The next step for this session, or `nil` when the session advertises no Klarna step for this attempt.
    func nextStep(in model: PaymentOutputModel) -> KlarnaStep? {
        let operations = model.prioritisedOperations

        switch phase {
        case .started, .expanded:
            let klarnaOperations = model.paymentSession.methods?
                .firstMethod(withName: SwedbankPaySDK.PaymentAttemptInstrument.klarna.paymentMethod)?.operations

            if phase == .expanded, uncertainRel == .expandMethod, mayFollow(.expandMethod),
               let expandMethod = klarnaOperations?.firstOperation(withRel: .expandMethod) {
                // expand-method had an uncertain result and is advertised again
                return .follow(expandMethod)
            }
            if let createAssessment = operations.firstOperation(withRel: .createAssessment),
               mayFollow(.createAssessment) {
                return .follow(createAssessment)
            }
            if let prepareAuthentication = operations.firstOperation(withRel: .prepareAuthentication),
               mayFollow(.prepareAuthentication) {
                return .follow(prepareAuthentication)
            }
            if let accomplishAuthentication = operations.firstOperation(withRel: .accomplishAuthentication),
               let walletSdk = accomplishAuthentication.firstTask(withRel: .walletSdk) {
                // The wallet-sdk task carries the ClientToken for Klarna's view; without one the attempt can't go on
                guard let expects = walletSdk.expects,
                      let clientToken = expects.value(for: "ClientToken"), !clientToken.isEmpty else {
                    return .fail(errorCode: "KlarnaInvalidClientToken")
                }
                // When the order has payer addresses, the task also carries them for Klarna to prefill
                return .handOff(accomplishAuthentication: accomplishAuthentication, clientToken: clientToken,
                                billingAddress: SwedbankPaySDK.KlarnaAddress(expects: expects, prefix: "Billing"),
                                shippingAddress: SwedbankPaySDK.KlarnaAddress(expects: expects, prefix: "Shipping"))
            }
        case .taskHandedOff:
            // Waiting for the Klarna add-on's result
            break
        case .taskCompleted:
            if uncertainRel == .accomplishAuthentication, mayFollow(.accomplishAuthentication),
               let accomplishAuthentication = operations.firstOperation(withRel: .accomplishAuthentication) {
                // accomplish-authentication had an uncertain result and is advertised again: the server didn't take it
                return .follow(accomplishAuthentication)
            }
            if let createAuthorization = operations.firstOperation(withRel: .createAuthorization),
               mayFollow(.createAuthorization) {
                return .follow(createAuthorization)
            }
            if let finalizePaymentAttempt = operations.firstOperation(withRel: .finalizePaymentAttempt),
               mayFollow(.finalizePaymentAttempt) {
                return .follow(finalizePaymentAttempt)
            }
        }
        return nil
    }

    /// The request for a Klarna step's operation.
    ///
    /// Keep in step with `EndpointRouter.isKlarnaOperation` below: a new Klarna step goes into both.
    static func router(for rel: OperationRel) -> EndpointRouter? {
        switch rel {
        case .expandMethod:             return .expandMethod(instrument: .klarna)
        case .createAssessment:         return .createAssessment
        case .prepareAuthentication:    return .prepareAuthentication
        case .accomplishAuthentication: return .accomplishAuthentication
        case .createAuthorization:      return .createAuthorization
        case .finalizePaymentAttempt:   return .finalizePaymentAttempt
        default:                        return nil
        }
    }
}

extension EndpointRouter {
    /// Operations in the Klarna sequence. These are never replayed automatically after an
    /// uncertain result; the session is re-fetched instead (ESY-9014).
    ///
    /// The same steps as `KlarnaAttempt.router(for:)` above, except finalize-payment-attempt: the backend team
    /// confirmed (2026-12-02) that it may be called more than once and doesn't affect the transaction, so it is
    /// retried like an ordinary request.
    var isKlarnaOperation: Bool {
        switch self {
        case .expandMethod(instrument: .klarna),
             .createAssessment,
             .prepareAuthentication,
             .accomplishAuthentication,
             .createAuthorization:
            return true
        default:
            return false
        }
    }
}
