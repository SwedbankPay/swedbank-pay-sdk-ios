//
// Copyright 2024 Swedbank AB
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
import UIKit
import WebKit
import PassKit

/// Swedbank Pay SDK protocol, conform to this to get the result of the payment process
public protocol SwedbankPaySDKPaymentSessionDelegate: AnyObject {
    /// Called whenever the payment has been completed.
    func paymentSessionComplete()

    /// Called whenever the payment has been canceled for any reason.
    func paymentSessionCanceled()

    /// Called when an list of available instruments is known.
    ///
    /// - parameter availableInstruments: List of different instruments that is available to be used for the payment session.
    func paymentSessionFetched(availableInstruments: [SwedbankPaySDK.AvailableInstrument])

    /// Called if there is a session problem with performing the payment.
    ///
    /// - parameter problem: The problem that caused the failure
    func sessionProblemOccurred(problem: SwedbankPaySDK.ProblemDetails)

    /// Called if there is a SDK problem with performing the payment.
    ///
    /// - parameter problem: The problem that caused the failure
    func sdkProblemOccurred(problem: SwedbankPaySDK.PaymentSessionProblem)

    /// Called when a 3D secure view needs to be presented.
    ///
    /// - parameter viewController: The UIViewController with 3D secure web view.
    func show3DSecureViewController(viewController: UIViewController)

    /// Called whenever the 3D secure view can be dismissed.
    func dismiss3DSecureViewController()

    func showSwedbankPaySDKController(viewController: SwedbankPaySDKController)

    /// Called when the Klarna view needs to be presented, during a native Klarna attempt.
    ///
    /// Required when `SwedbankPayPaymentSession.klarna` is set (the `SwedbankPaySDKKlarna` add-on): without
    /// it the payer never sees Klarna. Present the view controller modally, full screen.
    ///
    /// - parameter viewController: The UIViewController with Klarna's view.
    func showKlarnaViewController(viewController: UIViewController)

    /// Called when the Klarna view can be dismissed: the Klarna step has ended or the attempt was retired.
    func dismissKlarnaViewController()
}

public extension SwedbankPaySDKPaymentSessionDelegate {
    /// Default: does nothing. Implement it when using the `SwedbankPaySDKKlarna` add-on.
    func showKlarnaViewController(viewController: UIViewController) {}

    /// Default: does nothing. Implement it when using the `SwedbankPaySDKKlarna` add-on.
    func dismissKlarnaViewController() {}
}

public extension SwedbankPaySDK {
    enum SwedbankPayPaymentSessionSDKControllerMode {
        case menu(restrictedToInstruments: [SwedbankPaySDK.AvailableInstrument]?)
        case instrumentMode(instrument: SwedbankPaySDK.AvailableInstrument)
    }
    
    enum SwedbankPayPaymentSessionState {
        case complete
        case undefined
    }
    
    /// Object that handles payment sessions
    class SwedbankPayPaymentSession: CallbackUrlDelegate {
        /// Order information that provides `PaymentSession` with callback URLs.
        public var orderInfo: SwedbankPaySDK.ViewPaymentOrderInfo?

        /// A delegate to receive callbacks as the native payment changes.
        public weak var delegate: SwedbankPaySDKPaymentSessionDelegate?
        
        /// Styling for the payment menu
        ///
        /// Styling the payment menu requires a separate agreement with Swedbank Pay.
        public var paymentMenuStyle: [String: Any]?

        private var initialSessionURL: URL? = nil
        private var ongoingModel: PaymentOutputModel? = nil
        private var sessionIsOngoing: Bool = false
        private var paymentViewSessionIsOngoing: Bool = false
        private var instrument: SwedbankPaySDK.PaymentAttemptInstrument? = nil
        private var sdkControllerMode: SwedbankPaySDK.SwedbankPayPaymentSessionSDKControllerMode? = nil
        private var hasShownAvailableInstruments: Bool = false
        private var merchantIdentifier: String? = nil

        private var hasLaunchClientAppURLs: [URL] = []
        private var hasShownProblemDetails: [ProblemDetails] = []
        private var scaMethodRequestDataPerformed: [(name: String, value: String)] = []
        private var scaRedirectDataPerformed: [(name: String, value: String)] = []
        private var notificationUrl: String? = nil
        private var applePayAuthorization: SwedbankPayAuthorization?

        /// Runs the Klarna step, provided by the optional `SwedbankPaySDKKlarna` add-on.
        ///
        /// Set it before fetching the session. When it's `nil`, Klarna is not reported as an available
        /// instrument and `makeNativePaymentAttempt(instrument: .klarna)` is an
        /// `internalInconsistencyError`.
        public var klarna: SwedbankPaySDKKlarnaAuthorizing?

        /// Progress of an ongoing Klarna attempt (ESY-9014). `nil` when no Klarna attempt is ongoing.
        enum KlarnaAttemptState {
            case started        // makeNativePaymentAttempt(.klarna) called, expand-method not yet followed
            case expanded       // expand-method followed
            case taskHandedOff  // wallet-sdk task handed to the Klarna handler, waiting for its result
            case taskCompleted  // handler approved; following accomplish-authentication / create-authorization / finalize-payment-attempt
        }
        private var klarnaAttempt: KlarnaAttemptState? = nil
        private var klarnaAuthorization: SwedbankPaySDKKlarnaAuthorizing? = nil
        /// Identifies the current hand-off; results carrying another ID are from an earlier attempt.
        private var klarnaHandOffID: UUID? = nil
        private var klarnaAccomplishAuthentication: OperationOutputModel? = nil
        /// Whether the delegate was asked to show the current hand-off's Klarna view.
        private var klarnaViewShown = false
        /// Klarna steps followed in this attempt, steps followed a second time, and the step whose
        /// last request had an uncertain result (it may be followed once more if re-advertised).
        private var klarnaFollowedRels: Set<OperationRel> = []
        private var klarnaRefollowedRels: Set<OperationRel> = []
        private var klarnaUncertainRel: OperationRel? = nil

        private var webViewService = SCAWebViewService()
        private lazy var webViewController = SwedbankPaySCAWebViewController()

        private var automaticConfiguration: Bool = true

        public init(manualOrderInfo orderInfo: SwedbankPaySDK.ViewPaymentOrderInfo? = nil) {
            if let orderInfo {
                self.orderInfo = orderInfo
                self.automaticConfiguration = false
            }

            SwedbankPaySDK.addCallbackUrlDelegate(self)
        }

        deinit {
            SwedbankPaySDK.removeCallbackUrlDelegate(self)
        }

        /// Starts a new native payment session.
        ///
        /// Calling this when a payment is already started will throw out the old payment.
        ///
        /// - parameter with sessionURL: Session URL needed to start the native payment session
        public func fetchPaymentSession(sessionURL: URL) {
            sessionIsOngoing = true
            initialSessionURL = sessionURL
            paymentViewSessionIsOngoing = false
            instrument = nil
            sdkControllerMode = nil
            merchantIdentifier = nil
            ongoingModel = nil
            hasLaunchClientAppURLs = []
            hasShownProblemDetails = []
            scaMethodRequestDataPerformed = []
            scaRedirectDataPerformed = []
            notificationUrl = nil
            hasShownAvailableInstruments = false
            retireKlarnaAttempt(failHandedOffAttempt: false)

            if automaticConfiguration {
                orderInfo = nil
            }

            let model = OperationOutputModel(rel: .getPayment,
                                             href: sessionURL.absoluteString,
                                             method: "GET",
                                             next: nil,
                                             tasks: nil,
                                             expects: nil)

            makeRequest(router: .getPayment, operation: model)

            BeaconService.shared.clear()
            BeaconService.shared.log(type: .sdkMethodInvoked(name: "startPaymentSession",
                                                             succeeded: true,
                                                             values: nil))
        }

        /// Make a payment attempt with a specific instrument.
        ///
        /// There needs to be an active payment session before an payment attempt can be made.
        ///
        /// - parameter instrument: Payment attempt instrument
        public func makeNativePaymentAttempt(instrument: SwedbankPaySDK.PaymentAttemptInstrument) {
            guard let ongoingModel = ongoingModel else {
                self.delegate?.sdkProblemOccurred(problem: .internalInconsistencyError)

                BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                                   succeeded: self.delegate != nil,
                                                                   values: ["problem": SwedbankPaySDK.PaymentSessionProblem.internalInconsistencyError.rawValue]))

                return
            }

            guard instrument != .klarna || klarna != nil else {
                // Klarna needs the SwedbankPaySDKKlarna add-on set on `klarna`
                self.delegate?.sdkProblemOccurred(problem: .internalInconsistencyError)

                BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                                   succeeded: self.delegate != nil,
                                                                   values: ["problem": SwedbankPaySDK.PaymentSessionProblem.internalInconsistencyError.rawValue]))

                return
            }

            // A Klarna step that's still running is retired first; when that sends fail-payment-attempt,
            // its response drives the new attempt instead of the current (stale) session state.
            let waitForFailResponse = retireKlarnaAttempt(failHandedOffAttempt: true)

            paymentViewSessionIsOngoing = false
            self.instrument = instrument

            switch instrument {
            case .klarna:
                klarnaAttempt = .started
            case .applePay(let merchantIdentifier):
                self.merchantIdentifier = merchantIdentifier
            default:
                break
            }

            if !waitForFailResponse {
                sessionOperationHandling(paymentOutputModel: ongoingModel, culture: ongoingModel.paymentSession.culture)
            }

            switch instrument {
            case .swish(let msisdn):
                BeaconService.shared.log(type: .sdkMethodInvoked(name: "makePaymentAttempt",
                                                                 succeeded: true,
                                                                 values: ["instrument": instrument.paymentMethod,
                                                                          "msisdn": msisdn]))
            case .creditCard(let prefill):
                BeaconService.shared.log(type: .sdkMethodInvoked(name: "makePaymentAttempt",
                                                                 succeeded: true,
                                                                 values: ["instrument": instrument.paymentMethod,
                                                                          "paymentToken": prefill.paymentToken,
                                                                          "cardNumber": prefill.maskedPan,
                                                                          "cardExpiryMonth": prefill.expiryMonth,
                                                                          "cardExpiryYear": prefill.expiryYear]))
            case .applePay, .klarna:
                BeaconService.shared.log(type: .sdkMethodInvoked(name: "makePaymentAttempt",
                                                                 succeeded: true,
                                                                 values: ["instrument": instrument.paymentMethod]))
            case .newCreditCard(enabledPaymentDetailsConsentCheckbox: let enabledPaymentDetailsConsentCheckbox):
                BeaconService.shared.log(type: .sdkMethodInvoked(name: "makePaymentAttempt",
                                                                 succeeded: true,
                                                                 values: ["instrument": instrument.paymentMethod,
                                                                          "showConsentAffirmation": enabledPaymentDetailsConsentCheckbox.description]))
            }

        }

        /// Creates a SwedbankPaySDKController.
        ///
        /// There needs to be an active payment session before an payment attempt can be made.
        ///
        /// - returns:- SwedbankPaySDKController to be shown.
        public func createSwedbankPaySDKController(mode: SwedbankPayPaymentSessionSDKControllerMode) {
            guard let ongoingModel = ongoingModel else {
                self.delegate?.sdkProblemOccurred(problem: .internalInconsistencyError)

                BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                                   succeeded: self.delegate != nil,
                                                                   values: ["problem": SwedbankPaySDK.PaymentSessionProblem.internalInconsistencyError.rawValue]))

                return
            }

            let logValues: [String: String?]

            switch mode {
            case .instrumentMode(let instrument):
                logValues = [
                    "mode": "instrumentMode",
                    "instrument": instrument.paymentMethod
                ]
            case .menu(let restrictedToInstruments):
                logValues = [
                    "mode": "menu",
                    "restrictedToInstruments": restrictedToInstruments?.compactMap({ $0.paymentMethod }).joined(separator: ";")
                ]
            }

            BeaconService.shared.log(type: .sdkMethodInvoked(name: "createSwedbankPaySDKController",
                                                             succeeded: true,
                                                             values: logValues))

            let waitForFailResponse = retireKlarnaAttempt(failHandedOffAttempt: true)

            paymentViewSessionIsOngoing = false
            sdkControllerMode = mode

            if !waitForFailResponse {
                sessionOperationHandling(paymentOutputModel: ongoingModel, culture: ongoingModel.paymentSession.culture)
            }
        }
        
        private func createSwedbankPaySDKController() {
            guard let ongoingModel = ongoingModel,
                  let operation = ongoingModel.operations?.firstOperation(withRel: .viewPayment),
                  let orderInfo = orderInfo,
                  let href = operation.href,
                  let viewPaymentLink = URL(string: href) else {
                self.delegate?.sdkProblemOccurred(problem: .internalInconsistencyError)

                BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                                   succeeded: self.delegate != nil,
                                                                   values: ["problem": SwedbankPaySDK.PaymentSessionProblem.internalInconsistencyError.rawValue]))

                return
            }

            let configuration = SwedbankPayConfiguration(
                isV3: orderInfo.isV3,
                webViewBaseURL: automaticConfiguration ? ongoingModel.paymentSession.urls?.hostUrls?.first : orderInfo.webViewBaseURL,
                viewPaymentLink: viewPaymentLink,
                completeUrl: orderInfo.completeUrl,
                cancelUrl: orderInfo.cancelUrl,
                paymentUrl: orderInfo.paymentUrl)

            SwedbankPaySDKController.defaultConfiguration = configuration
            
            let viewController = SwedbankPaySDKController()
            viewController.paymentMenuStyle = paymentMenuStyle
            viewController.internalDelegate = self
            
            paymentViewSessionIsOngoing = true

            viewController.startPayment(paymentOrder: nil, userData: nil)
            delegate?.showSwedbankPaySDKController(viewController: viewController)
        }

        /// Abort an active payment session.
        ///
        /// Does nothing if there isn't an active payment session.
        public func abortPaymentSession() {
            if klarnaAttempt == .taskHandedOff {
                // The Klarna view is up: after preparation the attempt is failed as cancelled, not aborted (ESY-9014)
                retireKlarnaAttempt(failHandedOffAttempt: true)

                BeaconService.shared.log(type: .sdkMethodInvoked(name: "abortPaymentSession",
                                                                 succeeded: true,
                                                                 values: ["instrument": SwedbankPaySDK.PaymentAttemptInstrument.klarna.paymentMethod]))
                return
            }

            guard let ongoingModel = ongoingModel else {
                self.delegate?.sdkProblemOccurred(problem: .internalInconsistencyError)

                BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                                   succeeded: self.delegate != nil,
                                                                   values: ["problem": SwedbankPaySDK.PaymentSessionProblem.internalInconsistencyError.rawValue]))

                return
            }

            var succeeded = false
            if let operation = ongoingModel.operations?.firstOperation(withRel: .abortPayment) {
                makeRequest(router: .abortPayment, operation: operation)
                succeeded = true
            }

            BeaconService.shared.log(type: .sdkMethodInvoked(name: "abortPaymentSession",
                                                             succeeded: succeeded,
                                                             values: nil))
        }

        /// Whether a request may be retried automatically by the router on server errors.
        /// Recovery attempts and Klarna operations are never replayed automatically (ESY-9014: an
        /// uncertain result is resolved by re-fetching the session instead).
        static func automaticRetry(for router: EndpointRouter?, isRecovery: Bool) -> Bool {
            return !isRecovery && router?.isKlarnaOperation != true
        }

        private func makeRequest(router: EndpointRouter?, originalRouter: EndpointRouter? = nil, operation: OperationOutputModel, originalOperation: OperationOutputModel? = nil) {
            // Only attempt to automatically retry this request if no originalOperation is provided (meaning it's not a recovery attempt)
            SwedbankPayAPIEndpointRouter(endpoint: Endpoint(router: router, href: operation.href, method: operation.method),
                                         sessionStartTimestamp: Date()).makeRequest(automaticRetry: Self.automaticRetry(for: router, isRecovery: originalOperation != nil || originalRouter != nil)) { result in
                switch result {
                case .success(let success):
                    if let paymentOutputModel = success {
                        if self.automaticConfiguration, operation.rel == .getPayment {
                            guard let urls = paymentOutputModel.paymentSession.urls, urls.completeUrl != nil, urls.hostUrls != nil else {
                                self.delegate?.sdkProblemOccurred(problem: .automaticConfigurationFailed)

                                BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                                                   succeeded: self.delegate != nil,
                                                                                   values: ["problem": SwedbankPaySDK.PaymentSessionProblem.automaticConfigurationFailed.rawValue]))

                                return
                            }

                            self.orderInfo = SwedbankPaySDK.ViewPaymentOrderInfo(isV3: true,
                                                                                 webViewBaseURL: nil,
                                                                                 viewPaymentLink: URL(string: "https://")!,
                                                                                 completeUrl: urls.completeUrl!,
                                                                                 cancelUrl: urls.cancelUrl,
                                                                                 paymentUrl: urls.paymentUrl,
                                                                                 termsOfServiceUrl: urls.termsOfServiceUrl)
                        }

                        if let eventLogging = paymentOutputModel.operations?.firstOperation(withRel: .eventLogging) {
                            BeaconService.shared.href = eventLogging.href
                        }

                        self.sessionOperationHandling(paymentOutputModel: paymentOutputModel, culture: paymentOutputModel.paymentSession.culture)
                    }
                case .failure(let failure):
                    DispatchQueue.main.async {
                        
                        if let problem = self.translateErrorToProblemOrMakeRecoveryAttempt(error: failure, router: router, originalRouter: originalRouter, operation: operation, originalOperation: originalOperation) {
                            self.delegate?.sdkProblemOccurred(problem: problem)

                            let error = failure as NSError

                            BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                                               succeeded: self.delegate != nil,
                                                                               values: ["problem": problem.rawValue,
                                                                                        "errorDescription": error.localizedDescription,
                                                                                        "errorCode": String(error.code),
                                                                                        "errorDomain": error.domain]))
                        }
                    }
                }
            }
        }
        
        private func translateErrorToProblemOrMakeRecoveryAttempt(error: Error, router: EndpointRouter?, originalRouter: EndpointRouter? = nil, operation: OperationOutputModel, originalOperation: OperationOutputModel? = nil) -> SwedbankPaySDK.PaymentSessionProblem? {
            let problem: SwedbankPaySDK.PaymentSessionProblem?
            
            switch (error, initialSessionURL) {
            case (SwedbankPayAPIError.operationNotAllowed, _) where operation.rel == .abortPayment:
                problem = SwedbankPaySDK.PaymentSessionProblem.abortPaymentNotAllowed
            case let (SwedbankPayAPIError.operationNotAllowed, sessionURL?) where operation.rel != .getPayment,
                let (SwedbankPayAPIError.genericOperationError, sessionURL?) where operation.rel != .getPayment:
                // If we're getting a 409 server error where Session API can't find or won't allow the operation, and it's not a result of a getPayment call, attempt a single getPayment call to recover
                makeRecoveryRequest(sessionURL: sessionURL, router: router, operation: operation)
                
                // Do not return a problem, recovery attempt was started instead
                problem = nil
            case let (_, sessionURL?) where router?.isKlarnaOperation == true
                                         && originalOperation == nil
                                         && !(operation.rel.map { klarnaRefollowedRels.contains($0) } ?? false):
                // Uncertain result on a Klarna step: never replay it blindly, re-fetch the session and let the
                // fresh state decide (the step is followed once more only if it's re-advertised)
                klarnaUncertainRel = operation.rel
                makeRecoveryRequest(sessionURL: sessionURL, router: router, operation: operation)

                problem = nil
            default:
                if (originalRouter ?? router)?.isKlarnaOperation == true, let sessionURL = initialSessionURL {
                    // The Klarna attempt ends here; retrying re-fetches the session instead of replaying the request
                    retireKlarnaAttempt(failHandedOffAttempt: false)
                    problem = SwedbankPaySDK.PaymentSessionProblem.paymentSessionAPIRequestFailed(error: error, retry: {
                        self.makeRequest(router: .getPayment, operation: self.sessionOperation(for: sessionURL))
                    })
                } else {
                    problem = SwedbankPaySDK.PaymentSessionProblem.paymentSessionAPIRequestFailed(error: error, retry: {
                        self.makeRequest(router: originalRouter ?? router, operation: originalOperation ?? operation) // If this was a recovery attempt (originalRouter and originalOperation is set), the retry block should initiate the original outer and operation instead of the recovery getPayment call
                    })
                }
            }
            return problem
        }

        private func launchClientApp(task: IntegrationTask, failPaymentAttemptOperation: OperationOutputModel) {
            guard let href = task.href, var components = URLComponents(string: href) else {
                self.delegate?.sdkProblemOccurred(problem: .internalInconsistencyError)

                BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                                   succeeded: self.delegate != nil,
                                                                   values: ["problem": SwedbankPaySDK.PaymentSessionProblem.internalInconsistencyError.rawValue]))

                return
            }

            // If the scheme is `swish` then we need to add a `callbackurl` if it's not already included in the link.
            if components.scheme == "swish",
               components.queryItems?.contains(where: { $0.name == "callbackurl" }) == false ||
               components.queryItems?.contains(where: { $0.name == "callbackurl" && ($0.value == nil || $0.value?.isEmpty == true) }) == true {
                if let paymentUrl = orderInfo?.paymentUrl?.absoluteString {
                    components.queryItems?.append(URLQueryItem(name: "callbackurl", value: paymentUrl.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed)))
                }
            }

            if let url = components.url {
                DispatchQueue.main.async {
                    UIApplication.shared.open(url) { complete in
                        self.instrument = nil
                        
                        if complete {
                            self.hasLaunchClientAppURLs.append(url)
                        } else {
                            self.makeRequest(router: .failPaymentAttempt(problemType: .clientAppLaunchFailed, errorCode: nil), operation: failPaymentAttemptOperation)
                        }

                        BeaconService.shared.log(type: .launchClientApp(values: ["callbackUrl": self.orderInfo?.paymentUrl?.absoluteString ?? "",
                                                                                 "clientAppLaunchUrl": url.absoluteString,
                                                                                 "launchSucceeded": complete.description]))
                    }
                }
            }
        }

        private func sessionOperation(for sessionURL: URL) -> OperationOutputModel {
            return OperationOutputModel(rel: .getPayment,
                                        href: sessionURL.absoluteString,
                                        method: "GET",
                                        next: nil,
                                        tasks: nil,
                                        expects: nil)
        }

        /// Re-fetches the session once after a failed operation. Providing the original operation marks the call as a recovery,
        /// so it is not retried automatically and a retry from the resulting problem targets the original operation.
        private func makeRecoveryRequest(sessionURL: URL, router: EndpointRouter?, operation: OperationOutputModel) {
            makeRequest(router: .getPayment, originalRouter: router, operation: sessionOperation(for: sessionURL), originalOperation: operation)
        }

        private func makeApplePayAuthorization(attemptPayloadOperation: OperationOutputModel, failPaymentAttemptOperation: OperationOutputModel, task: IntegrationTask) {
            guard let merchantIdentifier = merchantIdentifier else {
                self.delegate?.sdkProblemOccurred(problem: .internalInconsistencyError)

                BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                                   succeeded: self.delegate != nil,
                                                                   values: ["problem": SwedbankPaySDK.PaymentSessionProblem.internalInconsistencyError.rawValue]))

                return
            }

            self.applePayAuthorization = SwedbankPayAuthorization(operation: attemptPayloadOperation,
                                                                  task: task,
                                                                  merchantIdentifier: merchantIdentifier,
                                                                  completionHandler: { self.applePayAuthorization = nil },
                                                                  stateHandler: { result in
                switch result {
                case .success(let paymentOutputModel):
                    let state = self.sessionOperationHandling(paymentOutputModel: paymentOutputModel, culture: paymentOutputModel.paymentSession.culture)
                    switch state {
                    case .complete:
                        return .success
                    default:
                        return .failure
                    }
                case .failure(ApplePayError.userCancelled):
                    self.makeRequest(router: .failPaymentAttempt(problemType: .userCancelled, errorCode: nil), operation: failPaymentAttemptOperation)
                    return .failure
                case .failure(let error):
                    self.makeRequest(router: .failPaymentAttempt(problemType: .technicalError, errorCode: error.localizedDescription), operation: failPaymentAttemptOperation)
                    return .failure
                }
            })

            applePayAuthorization?.present()
        }

        @discardableResult private func sessionOperationHandling(paymentOutputModel: PaymentOutputModel, culture: String? = nil) -> SwedbankPayPaymentSessionState {
            ongoingModel = paymentOutputModel

            var hasShowedError = false
            
            if let modelProblem = paymentOutputModel.problem,
               let problemOperation = modelProblem.operation,
               problemOperation.rel == .acknowledgeFailedAttempt {
                if !hasShownProblemDetails.contains(where: { $0.operation?.href == problemOperation.href }) {
                    hasShownProblemDetails.append(modelProblem)
                    hasShowedError = true

                    DispatchQueue.main.async {
                        self.delegate?.sessionProblemOccurred(problem: modelProblem)

                        BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sessionProblemOccurred",
                                                                           succeeded: self.delegate != nil,
                                                                           values: ["problemTitle": modelProblem.title ?? "",
                                                                                    "problemStatus": String(modelProblem.status ?? 0),
                                                                                    "problemDetail": modelProblem.detail ?? ""]))
                    }

                    makeRequest(router: .acknowledgeFailedAttempt, operation: problemOperation)

                    if klarnaAttempt != .taskHandedOff {
                        // The server ended the Klarna attempt with a problem
                        retireKlarnaAttempt(failHandedOffAttempt: false)
                    }
                }
            }

            let operations = paymentOutputModel.prioritisedOperations

            if let preparePayment = operations.firstOperation(withRel: .preparePayment) {
                // Initial state of payment session, run preparePayment operation
                
                makeRequest(router: .preparePayment, operation: preparePayment)
            } else if let attemptPayload = operations.firstOperation(withRel: .attemptPayload),
                      let failPayment = paymentOutputModel.paymentSession.methods?.firstMethod(withName: AvailableInstrument.applePay(canMakePayments: true, canMakePaymentsUsingNetworksAndCapabilities: true).paymentMethod)?.operations?.firstOperation(withRel: .failPaymentAttempt),
                      let walletSdk = attemptPayload.firstTask(withRel: .walletSdk) {
                // We have an active walletSdk task, this means we should initiate an Apple Pay Payment Request locally on the device
                
                makeApplePayAuthorization(attemptPayloadOperation: attemptPayload, failPaymentAttemptOperation: failPayment, task: walletSdk)
            } else if klarnaAttempt == .expanded,
                      klarnaUncertainRel == .expandMethod,
                      mayFollowKlarnaStep(.expandMethod),
                      let expandMethod = paymentOutputModel.paymentSession.methods?
                .firstMethod(withName: SwedbankPaySDK.PaymentAttemptInstrument.klarna.paymentMethod)?.operations?
                .firstOperation(withRel: .expandMethod) {
                // Klarna attempt: expand-method had an uncertain result and is re-advertised, follow it once more

                followKlarnaStep(router: .expandMethod(instrument: .klarna), operation: expandMethod)
            } else if klarnaAttempt == .started || klarnaAttempt == .expanded,
                      let createAssessment = operations.firstOperation(withRel: .createAssessment),
                      mayFollowKlarnaStep(.createAssessment) {
                // Klarna attempt: follow the advertised create-assessment with the entry view's instrumentPayload

                followKlarnaStep(router: .createAssessment, operation: createAssessment)
            } else if klarnaAttempt == .started || klarnaAttempt == .expanded,
                      let prepareAuthentication = operations.firstOperation(withRel: .prepareAuthentication),
                      mayFollowKlarnaStep(.prepareAuthentication) {
                // Klarna attempt: follow the advertised prepare-authentication (bodyless)

                followKlarnaStep(router: .prepareAuthentication, operation: prepareAuthentication)
            } else if klarnaAttempt == .started || klarnaAttempt == .expanded,
                      let accomplishAuthentication = operations.firstOperation(withRel: .accomplishAuthentication),
                      let walletSdk = accomplishAuthentication.firstTask(withRel: .walletSdk),
                      let clientToken = walletSdk.expects?.value(for: "ClientToken"),
                      !clientToken.isEmpty {
                // Klarna attempt: the wallet-sdk task carries the ClientToken for the native Klarna view

                startKlarnaAuthorization(accomplishAuthenticationOperation: accomplishAuthentication, clientToken: clientToken)
            } else if klarnaAttempt == .started || klarnaAttempt == .expanded,
                      let accomplishAuthentication = operations.firstOperation(withRel: .accomplishAuthentication),
                      accomplishAuthentication.firstTask(withRel: .walletSdk) != nil {
                // Klarna attempt: the wallet-sdk task's required ClientToken is missing or empty, fail explicitly

                failKlarnaAttempt(problemType: .technicalError, errorCode: "KlarnaInvalidClientToken")
            } else if klarnaAttempt == .taskCompleted,
                      let accomplishAuthentication = operations.firstOperation(withRel: .accomplishAuthentication),
                      klarnaUncertainRel == .accomplishAuthentication,
                      mayFollowKlarnaStep(.accomplishAuthentication) {
                // Klarna attempt: the parent accomplish-authentication had an uncertain result and a fresh
                // session re-advertises it, so the server didn't take it; follow it once more

                followKlarnaStep(router: .accomplishAuthentication, operation: accomplishAuthentication)
            } else if klarnaAttempt == .taskCompleted,
                      let createAuthorization = operations.firstOperation(withRel: .createAuthorization),
                      mayFollowKlarnaStep(.createAuthorization) {
                // Klarna attempt approved and accomplished: follow the advertised create-authorization (bodyless)

                followKlarnaStep(router: .createAuthorization, operation: createAuthorization)
            } else if klarnaAttempt == .taskCompleted,
                      let finalizePaymentAttempt = operations.firstOperation(withRel: .finalizePaymentAttempt),
                      mayFollowKlarnaStep(.finalizePaymentAttempt) {
                // Klarna attempt authorized: follow the advertised finalize-payment-attempt (bodyless), the last
                // step on stage (not in ESY-9014)

                followKlarnaStep(router: .finalizePaymentAttempt, operation: finalizePaymentAttempt)
            } else if let instrument = self.instrument,
                      (paymentOutputModel.paymentSession.instrumentModePaymentMethod != nil && paymentOutputModel.paymentSession.instrumentModePaymentMethod != instrument.paymentMethod)
                        || !paymentOutputModel.paymentSession.allPaymentMethods.contains(where: {$0 == instrument.paymentMethod}),
                      let customizePayment = paymentOutputModel.operations?.firstOperation(withRel: .customizePayment) {
                // Resetting Instrument Mode session to Menu Mode (instrumentModePaymentMethod set to nil), if new payment attempt is made with an instrument other than the current Instrument Mode instrument or with an instrument not in the list of methods (restricted menu)
                
                makeRequest(router: .customizePayment(instrument: nil, paymentMethod: nil, restrictToPaymentMethods: nil), operation: customizePayment)
            } else if let instrument = self.instrument,
                      instrument.instrumentModeRequired,
                      paymentOutputModel.paymentSession.instrumentModePaymentMethod == nil
                        || paymentOutputModel.paymentSession.instrumentModePaymentMethod != instrument.paymentMethod,
                      let customizePayment = paymentOutputModel.operations?.firstOperation(withRel: .customizePayment) {
                // Switching to Instrument Mode from Menu Mode session (instrumentModePaymentMethod set to nil) or from Instrument Mode with other instrument, if new payment attempt is made with an Instrument Mode required instrument (newCreditCard)
                
                makeRequest(router: .customizePayment(instrument: instrument, paymentMethod: nil, restrictToPaymentMethods: nil), operation: customizePayment)
            } else if let instrument = self.instrument,
                      instrument.instrumentModeRequired,
                      paymentOutputModel.paymentSession.instrumentModePaymentMethod == instrument.paymentMethod {
                // Session is in Instrument Mode, and the set instrument is matching payment attempt, time to create a web based view and send to the merchant app
                
                self.instrument = nil
                
                DispatchQueue.main.async {
                    self.createSwedbankPaySDKController()
                }
            } else if let sdkControllerMode = self.sdkControllerMode,
                      case .instrumentMode(let instrument) = sdkControllerMode,
                      paymentOutputModel.paymentSession.instrumentModePaymentMethod == nil
                        || paymentOutputModel.paymentSession.instrumentModePaymentMethod != instrument.paymentMethod,
                      let customizePayment = paymentOutputModel.operations?.firstOperation(withRel: .customizePayment) {
                // Switching to Instrument Mode from Menu Mode session (instrumentModePaymentMethod set to nil) or from Instrument Mode with other instrument, if a SDK view controller is requiested in instrument mode
                
                makeRequest(router: .customizePayment(instrument: nil, paymentMethod: instrument.paymentMethod, restrictToPaymentMethods: nil), operation: customizePayment)
            } else if let sdkControllerMode = self.sdkControllerMode,
                      case .instrumentMode(let instrument) = sdkControllerMode,
                      paymentOutputModel.paymentSession.instrumentModePaymentMethod == instrument.paymentMethod {
                // Session is in Instrument Mode, and the set SDK view controller mode is matching the instrument, time to create a web based view and send to the merchant app
                
                self.sdkControllerMode = nil
                
                DispatchQueue.main.async {
                    self.createSwedbankPaySDKController()
                }
            } else if let sdkControllerMode = self.sdkControllerMode,
                      case .menu(let restrictedToInstruments) = sdkControllerMode,
                      paymentOutputModel.paymentSession.instrumentModePaymentMethod != nil
                        || paymentOutputModel.paymentSession.restrictedToInstruments?.sorted() != restrictedToInstruments?.compactMap({$0.paymentMethod}).sorted(),
                      let customizePayment = paymentOutputModel.operations?.firstOperation(withRel: .customizePayment) {
                // Switching to Menu Mode with potential list of restricted instruments from Instrument Mode or when  list of restricted instruments doesn't match (different list of instruments)
                
                makeRequest(router: .customizePayment(instrument: nil, paymentMethod: nil, restrictToPaymentMethods: restrictedToInstruments?.compactMap({$0.paymentMethod})), operation: customizePayment)
            } else if let sdkControllerMode = self.sdkControllerMode,
                      case .menu(let restrictedToInstruments) = sdkControllerMode,
                      paymentOutputModel.paymentSession.instrumentModePaymentMethod == nil
                        && paymentOutputModel.paymentSession.restrictedToInstruments?.sorted() == restrictedToInstruments?.compactMap({$0.paymentMethod}).sorted() {
                // Session is in Menu Mode, and the list of restricted instruments match the set SDK view controller mode, time to create a web based view and send to the merchant app
                
                self.sdkControllerMode = nil
                
                DispatchQueue.main.async {
                    self.createSwedbankPaySDKController()
                }
            } else if operations.containsOperation(withRel: .startPaymentAttempt),
                      let instrument = instrument,
                      let startPaymentAttempt = paymentOutputModel.paymentSession.methods?
                .firstMethod(withName: instrument.paymentMethod)?.operations?
                .firstOperation(withRel: .startPaymentAttempt) {
                // We have a startPaymentAttempt and it's matching the set instrument, time to make a payment attempt

                makeRequest(router: .startPaymentAttempt(instrument: instrument, culture: culture), operation: startPaymentAttempt)
                self.instrument = nil
            } else if let launchClientApp = operations.first(where: { $0.firstTask(withRel: .launchClientApp) != nil }),
                      let tasks = launchClientApp.firstTask(withRel: .launchClientApp),
                      let failPayment = paymentOutputModel.paymentSession.methods?.firstMethod(withName: AvailableInstrument.swish(prefills: nil).paymentMethod)?.operations?.firstOperation(withRel: .failPaymentAttempt),
                      !hasLaunchClientAppURLs.contains(where: { $0.absoluteString.contains(tasks.href ?? "") }) {
                // We have an active launchClientApp task, and the contained URL isn't in the list of already launched Client App URLs, launch the external app on the device
                
                self.launchClientApp(task: tasks, failPaymentAttemptOperation: failPayment)
            } else if let scaMethodRequest = operations.first(where: { $0.firstTask(withRel: .scaMethodRequest) != nil }),
                      let task = scaMethodRequest.firstTask(withRel: .scaMethodRequest),
                      let href = task.href,
                      !href.isEmpty,
                      !scaMethodRequestDataPerformed.contains(where: { $0.name == task.expects?.value(for: "threeDSMethodData") ?? "null" }) {
                // We have an active scaMethodRequest task, with a non-empty and non-nil href, and we haven't loaded the Method Request URL before (as identified by threeDSMethodData value as key), load the SCA Method Request in the "invisble web view"
                
                DispatchQueue.main.async {
                    self.webViewService.load(task: task) { result in
                        switch result {
                        case .success:
                            self.scaMethodRequestDataPerformed.append((name: task.expects?.value(for: "threeDSMethodData") ?? "null", value: "Y"))
                        case .failure:
                            self.scaMethodRequestDataPerformed.append((name: task.expects?.value(for: "threeDSMethodData") ?? "null", value: "N"))
                        }

                        self.sessionOperationHandling(paymentOutputModel: paymentOutputModel, culture: culture)
                    }
                }
            } else if let createAuthentication = operations.firstOperation(withRel: .createAuthentication),
                      let notificationUrl = createAuthentication.expects?.value(for: "NotificationUrl") {
                // We have a createAuthentication operation and should move forward with sending one of the Method Completion Indicators
                
                self.notificationUrl = notificationUrl

                if let task = createAuthentication.firstTask(withRel: .scaMethodRequest),
                   let scaMethod = scaMethodRequestDataPerformed.first(where: { $0.name == task.expects?.value(for: "threeDSMethodData") ?? "null" }) {
                    // We have loaded the Method Request URL in the "invisible web view" before (as identified by threeDSMethodData value as key), so we can use the result and run the createAuthentication operation
                    
                    makeRequest(router: .createAuthentication(methodCompletionIndicator: scaMethod.value, notificationUrl: notificationUrl), operation: createAuthentication)
                } else if let methodCompletionIndicator = createAuthentication.expects?.value(for: "methodCompletionIndicator") {
                    // The Session API has already provided us with a pre-defined Method Completion Indicator, so we take that and run the createAuthentication operation
                    
                    makeRequest(router: .createAuthentication(methodCompletionIndicator: methodCompletionIndicator, notificationUrl: notificationUrl), operation: createAuthentication)
                } else {
                    // We didn't have a result from a loaded Method Request URL, and we didn't get a pre-defined Method Completion Indicator, so we will have to send in the Unkonwn (U) indicator
                    
                    makeRequest(router: .createAuthentication(methodCompletionIndicator: "U", notificationUrl: notificationUrl), operation: createAuthentication)
                }
            } else if let operation = operations.first(where: { $0.firstTask(withRel: .scaRedirect) != nil }),
                      let task = operation.firstTask(withRel: .scaRedirect),
                      !scaRedirectDataPerformed.contains(where: { $0.name == task.expects?.value(for: "creq") }) {
                // We have an active scaRedirect task, and the 3D secure page hasn't been shown to the user yet (as identified by creq as key), tell the merchant app to show a 3D Secure View Controller
                
                DispatchQueue.main.async {
                    self.webViewController.notificationUrl = self.notificationUrl

                    self.delegate?.show3DSecureViewController(viewController: self.webViewController)

                    BeaconService.shared.log(type: .sdkCallbackInvoked(name: "show3DSecureViewController",
                                                                       succeeded: self.delegate != nil,
                                                                       values: nil))

                    self.scaRedirectDataPerformed(task: task, culture: culture)
                }
            } else if let completeAuthentication = operations.firstOperation(withRel: .completeAuthentication),
                      let task = completeAuthentication.tasks?.first(where: { $0.expects?.contains(where: { $0.name == "creq" } ) ?? false } ),
                      let scaRedirect = scaRedirectDataPerformed.first(where: { $0.name == task.expects?.value(for: "creq") }) {
                // We have an active scaRedirect task, and the 3D secure page has been shown to the user (as identified by creq as key), run the completeAuthentication operation with the result
                
                makeRequest(router: .completeAuthentication(cRes: scaRedirect.value), operation: completeAuthentication)
            } else if let redirectPayer = operations.firstOperation(withRel: .redirectPayer) {
                // We have a redirectPayer operation, this means the payment session has ended and we can look at the URL to determine the result
                
                let state: SwedbankPayPaymentSessionState
                
                if redirectPayer.href == self.orderInfo?.cancelUrl?.absoluteString {
                    // URL matches the cancelUrl, the session has been cancelled
                    state = .undefined
                    
                    DispatchQueue.main.async {
                        self.delegate?.paymentSessionCanceled()

                        BeaconService.shared.log(type: .sdkCallbackInvoked(name: "paymentSessionCanceled",
                                                                           succeeded: self.delegate != nil,
                                                                           values: nil))
                    }
                } else if redirectPayer.href == self.orderInfo?.completeUrl.absoluteString {
                    // URL matches the completeUrl, the session has been completed
                    state = .complete
                    
                    DispatchQueue.main.async {
                        self.delegate?.paymentSessionComplete()

                        BeaconService.shared.log(type: .sdkCallbackInvoked(name: "paymentSessionComplete",
                                                                           succeeded: self.delegate != nil,
                                                                           values: nil))
                    }
                } else {
                    // Redirect to an unknown URL, no way to recover from here
                    state = .undefined
                    
                    DispatchQueue.main.async {
                        self.delegate?.sdkProblemOccurred(problem: .paymentSessionEndStateReached)
                        
                        BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                                           succeeded: self.delegate != nil,
                                                                           values: ["problem": SwedbankPaySDK.PaymentSessionProblem.paymentSessionEndStateReached.rawValue]))
                    }
                }
                sessionIsOngoing = false
                initialSessionURL = nil
                hasLaunchClientAppURLs = []
                hasShownProblemDetails = []
                scaMethodRequestDataPerformed = []
                scaRedirectDataPerformed = []
                notificationUrl = nil
                hasShownAvailableInstruments = false
                resetKlarnaAttempt()
                
                return state
            } else if let instrument = self.instrument,
                      instrument != .klarna || klarnaAttempt == .started, // Klarna expands once per attempt
                      let operation = paymentOutputModel.paymentSession.methods?
                .firstMethod(withName: instrument.paymentMethod)?.operations?
                .first(where: { $0.rel == .expandMethod || $0.rel == .startPaymentAttempt || $0.rel == .getPayment }) {
                // We have a method matching the set instrument, and it has one of the three supported method operations (expandMethod, startPaymentAttempt or getPayment)

                switch operation.rel {
                case .expandMethod:
                    // The current instrument has an expandMethod operation, run that to move to the next step of the process (startPaymentAttempt)
                    
                    if instrument == .klarna {
                        // The rest of the Klarna attempt is driven by klarnaAttempt, not by the instrument
                        klarnaAttempt = .expanded
                        self.instrument = nil
                        followKlarnaStep(router: .expandMethod(instrument: instrument), operation: operation)
                    } else {
                        makeRequest(router: .expandMethod(instrument: instrument), operation: operation)
                    }
                case .startPaymentAttempt:
                    // The current instrument has a startPaymentAttempt operation, run that to move to the next step of the process (getPayment, redirectPayer or problem)
                    
                    makeRequest(router: .startPaymentAttempt(instrument: instrument, culture: culture), operation: operation)
                    self.instrument = nil
                case .getPayment:
                    // The current instrument has a getPayment operation, run that so we're polling the session until we can move to the next step of the process (redirectPayer or problem)
                    
                    makeRequest(router: .getPayment, operation: operation)
                default:
                    // We already checked the operation in the if statement above, so this code should not be reachable
                    
                    fatalError("Operantion rel is not supported for makeNativePaymentAttempt: \(String(describing: operation.rel))")
                }
            } else if let getPayment = operations.firstOperation(withRel: .getPayment) {
                // We're told to simply fetch the session again, wait until polling and fetch the session, running the session operation handling once again
                
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    self.makeRequest(router: .getPayment, operation: getPayment)
                }
            } else if hasShownAvailableInstruments == false {
                // No process has been initiated above, and we haven't sent the available instrumnts to the merchant app for this session yet, so send the list and wait for action
                
                DispatchQueue.main.async {
                    let availableInstruments: [AvailableInstrument] = paymentOutputModel.paymentSession.methods?.compactMap({ model in
                        switch model {
                        case .swish(let prefills, _):
                            return AvailableInstrument.swish(prefills: prefills)
                        case .creditCard(let prefills, _, _):
                            return AvailableInstrument.creditCard(prefills: prefills)
                        case .applePay(_, let cardBrands, let merchantCapabilities):
                            let networks = cardBrands?.compactMap { brand in
                                SwedbankPaymentNetwork(rawValueIgnoringCase: brand)?.pkPaymentNetwork
                            }
                            let capabilities = merchantCapabilities?.compactMap { capability in
                                SwedbankMerchantCapability(rawValue: capability)
                            }
                            return AvailableInstrument.applePay(canMakePayments: PKPaymentAuthorizationController.canMakePayments(),
                                                                canMakePaymentsUsingNetworksAndCapabilities: PKPaymentAuthorizationController.canMakePayments(usingNetworks: networks ?? [], capabilities: capabilities?.pkMerchantCapabilities() ?? []))
                        case .klarna:
                            // Only offered when the app has set the Klarna add-on; never as a web method
                            return self.klarna == nil ? nil : AvailableInstrument.klarna
                        case .webBased(let paymentMethod):
                            return AvailableInstrument.webBased(paymentMethod: paymentMethod)
                        }
                    }) ?? []
                    
                    self.hasShownAvailableInstruments = true
                    
                    self.delegate?.paymentSessionFetched(availableInstruments: availableInstruments)
                    
                    BeaconService.shared.log(type: .sdkCallbackInvoked(name: "paymentSessionFetched",
                                                                       succeeded: self.delegate != nil,
                                                                       values: ["instruments": availableInstruments.compactMap({ $0.paymentMethod }).joined(separator: ";")]))
                }
            } else if !hasShowedError {
                // No process has been initiated at all. The session is in a state that this session operation handling logic can't resolve.
                
                retireKlarnaAttempt(failHandedOffAttempt: false)

                DispatchQueue.main.async {
                    self.delegate?.sdkProblemOccurred(problem: .paymentSessionEndStateReached)

                    BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                                       succeeded: self.delegate != nil,
                                                                       values: ["problem": SwedbankPaySDK.PaymentSessionProblem.paymentSessionEndStateReached.rawValue]))
                }
            }
            
            return .undefined
        }

        private func resetKlarnaAttempt() {
            klarnaAttempt = nil
            klarnaAuthorization = nil
            klarnaHandOffID = nil
            klarnaAccomplishAuthentication = nil
            klarnaViewShown = false
            klarnaFollowedRels = []
            klarnaRefollowedRels = []
            klarnaUncertainRel = nil
        }

        /// Ends an ongoing Klarna attempt so it can't drive the session any further. A handed-off Klarna
        /// view is cancelled; with `failHandedOffAttempt` the attempt is also failed as UserCancelled.
        ///
        /// - returns: `true` when fail-payment-attempt was sent; its response then drives the session.
        @discardableResult
        private func retireKlarnaAttempt(failHandedOffAttempt: Bool) -> Bool {
            guard let state = klarnaAttempt else {
                return false
            }

            if state == .taskHandedOff {
                dismissKlarnaViewIfShown()
                let authorization = klarnaAuthorization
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
            resetKlarnaAttempt()
            return false
        }

        /// A Klarna step may be followed when it hasn't been followed in this attempt, or once more
        /// when its last request had an uncertain result and a fresh session re-advertises it.
        private func mayFollowKlarnaStep(_ rel: OperationRel) -> Bool {
            if !klarnaFollowedRels.contains(rel) {
                return true
            }
            return klarnaUncertainRel == rel && !klarnaRefollowedRels.contains(rel)
        }

        private func followKlarnaStep(router: EndpointRouter, operation: OperationOutputModel) {
            if let rel = operation.rel {
                if klarnaFollowedRels.contains(rel) {
                    klarnaRefollowedRels.insert(rel)
                }
                klarnaFollowedRels.insert(rel)
                if klarnaUncertainRel == rel {
                    klarnaUncertainRel = nil
                }
            }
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
            resetKlarnaAttempt()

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

        private func startKlarnaAuthorization(accomplishAuthenticationOperation: OperationOutputModel, clientToken: String) {
            guard let authorization = klarna else {
                // The app removed the Klarna add-on after starting the attempt
                failKlarnaAttempt(problemType: .technicalError, errorCode: "KlarnaNotAvailable")
                return
            }
            let handOffID = UUID()

            klarnaAttempt = .taskHandedOff
            klarnaAuthorization = authorization // kept for this attempt even if the app clears `klarna`
            klarnaHandOffID = handOffID
            klarnaAccomplishAuthentication = accomplishAuthenticationOperation
            instrument = nil // the rest of the attempt is driven by klarnaAttempt

            let request = SwedbankPaySDK.KlarnaAuthorizationRequest(clientToken: clientToken, returnURL: orderInfo?.paymentUrl)
            DispatchQueue.main.async { [weak self] in
                authorization.authorize(request, show: { viewController in
                    self?.showKlarnaView(viewController, handOffID: handOffID)
                }, completion: { result in
                    self?.klarnaAuthorizationFinished(result, handOffID: handOffID)
                })
            }
        }

        /// Asks the delegate to show the add-on's Klarna view, once per hand-off and only while it's current.
        private func showKlarnaView(_ viewController: UIViewController, handOffID: UUID) {
            guard Thread.isMainThread else {
                DispatchQueue.main.async { self.showKlarnaView(viewController, handOffID: handOffID) }
                return
            }
            guard klarnaAttempt == .taskHandedOff, klarnaHandOffID == handOffID, !klarnaViewShown else {
                return
            }

            klarnaViewShown = true
            delegate?.showKlarnaViewController(viewController: viewController)

            BeaconService.shared.log(type: .sdkCallbackInvoked(name: "showKlarnaViewController",
                                                               succeeded: delegate != nil,
                                                               values: nil))
        }

        /// Asks the delegate to dismiss the Klarna view, if it was asked to show it for this hand-off.
        private func dismissKlarnaViewIfShown() {
            guard klarnaViewShown else {
                return
            }
            klarnaViewShown = false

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
            guard klarnaAttempt == .taskHandedOff,
                  klarnaHandOffID == handOffID,
                  let accomplishAuthentication = klarnaAccomplishAuthentication else {
                return
            }

            dismissKlarnaViewIfShown()

            switch result {
            case .approved:
                // wallet-sdk task completed: follow the parent accomplish-authentication, bodyless
                klarnaAttempt = .taskCompleted
                klarnaAuthorization = nil
                klarnaHandOffID = nil
                followKlarnaStep(router: .accomplishAuthentication, operation: accomplishAuthentication)
            case .cancelled:
                failKlarnaAttempt(problemType: .userCancelled, errorCode: nil)
            case .failed(let errorCode):
                failKlarnaAttempt(problemType: .technicalError, errorCode: errorCode)
            }
        }

        internal func handleCallbackUrl(_ url: URL) -> Bool {
            guard url.appendingPathComponent("") == orderInfo?.paymentUrl?.appendingPathComponent(""),
                  paymentViewSessionIsOngoing == false else {
                return false
            }

            if klarnaAttempt == .taskHandedOff {
                // Klarna returns to the app on the payment URL while its view is up; the Klarna result, not a
                // re-fetch, drives the session from here
                BeaconService.shared.log(type: .clientAppCallback(values: ["callbackUrl": url.absoluteString]))

                return true
            }

            if let ongoingModel = ongoingModel {
                if let operation = ongoingModel.paymentSession.allMethodOperations.firstOperation(withRel: .getPayment) {
                    makeRequest(router: .getPayment, operation: operation)
                }
            }

            BeaconService.shared.log(type: .clientAppCallback(values: ["callbackUrl": url.absoluteString]))

            return true
        }

        private func scaRedirectDataPerformed(task: IntegrationTask, culture: String?) {
            self.webViewController.load(task: task) { result in
                switch result {
                case .success(let value):
                    if !self.scaRedirectDataPerformed.contains(where: { $0.value == value }) {
                        self.scaRedirectDataPerformed.append((name: task.expects!.value(for: "creq")!, value: value))

                        self.delegate?.dismiss3DSecureViewController()

                        BeaconService.shared.log(type: .sdkCallbackInvoked(name: "dismiss3DSecureViewController",
                                                                           succeeded: self.delegate != nil,
                                                                           values: nil))

                        if let model = self.ongoingModel {
                            self.sessionOperationHandling(paymentOutputModel: model, culture: culture)
                        }
                    }
                case .failure(let error):
                    let problem = SwedbankPaySDK.PaymentSessionProblem.paymentSession3DSecureViewControllerLoadFailed(error: error, retry: {
                        self.scaRedirectDataPerformed(task: task, culture: culture)
                    })

                    self.delegate?.sdkProblemOccurred(problem: problem)

                    let error = error as NSError

                    BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                                       succeeded: self.delegate != nil,
                                                                       values: ["problem": problem.rawValue,
                                                                                "errorDescription": error.localizedDescription,
                                                                                "errorCode": String(error.code),
                                                                                "errorDomain": error.domain]))
                }
            }
        }
    }
}

extension SwedbankPaySDK.SwedbankPayPaymentSession: SwedbankPaySDKInternalDelegate {
    public func updatePaymentOrderFailed(updateInfo: Any, error: any Error) {
        let problem = SwedbankPaySDK.PaymentSessionProblem.paymentSessionAPIRequestFailed(error: error, retry: nil)

        self.delegate?.sdkProblemOccurred(problem: problem)

        let error = error as NSError

        BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                           succeeded: self.delegate != nil,
                                                           values: ["problem": problem.rawValue,
                                                                    "errorDescription": error.localizedDescription,
                                                                    "errorCode": String(error.code),
                                                                    "errorDomain": error.domain]))
    }

    public func paymentComplete() {
        self.delegate?.paymentSessionComplete()

        BeaconService.shared.log(type: .sdkCallbackInvoked(name: "paymentSessionComplete",
                                                           succeeded: self.delegate != nil,
                                                           values: nil))
    }

    public func paymentCanceled() {
        self.delegate?.paymentSessionCanceled()

        BeaconService.shared.log(type: .sdkCallbackInvoked(name: "paymentSessionCanceled",
                                                           succeeded: self.delegate != nil,
                                                           values: nil))
    }

    public func paymentFailed(error: any Error) {
        let problem = SwedbankPaySDK.PaymentSessionProblem.paymentControllerPaymentFailed(error: error, retry: nil)

        self.delegate?.sdkProblemOccurred(problem: problem)

        let error = error as NSError

        BeaconService.shared.log(type: .sdkCallbackInvoked(name: "sdkProblemOccurred",
                                                           succeeded: self.delegate != nil,
                                                           values: ["problem": problem.rawValue,
                                                                    "errorDescription": error.localizedDescription,
                                                                    "errorCode": String(error.code),
                                                                    "errorDomain": error.domain]))
    }
}
