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
import KlarnaCore
import KlarnaPayments
import SwedbankPaySDK

/// Hosts Klarna's payment view for one Klarna step and runs it like the Android SDK: initialize with the
/// ClientToken → authorize (auto-finalize, with the payer's addresses if the order has any) at once. Reports the first event that ends the step.
///
/// `load` is not called, so Klarna's inline widget is never shown: the payer goes straight to Klarna's own window
/// (agreed with the Android SDK, 2026-12-10). The payment view still has to be in the view hierarchy for `authorize`.
///
/// Never logs the ClientToken or Klarna's authorization token.
///
/// Klarna calls its listener on the main thread (its view is main-actor isolated), but the protocol isn't marked so.
/// In the Swift 6 language mode the conformance needs `@preconcurrency`; in the Swift 5 mode the SDK builds in,
/// that attribute only adds a warning, so it's left out for now.
final class KlarnaPaymentViewController: UIViewController, KlarnaPaymentEventListener {
    private static let category = "klarna"

    private let request: SwedbankPaySDK.KlarnaAuthorizationRequest
    private var onEvent: ((KlarnaEvent) -> Void)?
    private var paymentView: KlarnaPaymentView?
    private var paymentViewHeight: NSLayoutConstraint?

    init(request: SwedbankPaySDK.KlarnaAuthorizationRequest, onEvent: @escaping (KlarnaEvent) -> Void) {
        self.request = request
        self.onEvent = onEvent
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// Stops reporting events; the step has ended elsewhere.
    func stopListening() {
        onEvent = nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        if #available(iOS 13.0, *) {
            view.backgroundColor = .systemBackground
        } else {
            view.backgroundColor = .white
        }
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel,
                                                           target: self,
                                                           action: #selector(closeTapped))

        // Klarna's console output (every bridge message, stored identifiers, session IDs) only goes quiet with the
        // global setting, called before the view is created; the per-view loggingLevel below had no effect on device
        // (2.17.0). The global one is deprecated: replace it once Klarna names the supported way. It is process-wide:
        // it also applies to the host app's own Klarna views (see KlarnaAuthorization).
        KlarnaMobileSDKCommon.setLoggingLevel(.error)

        let paymentView: KlarnaPaymentView
        if let returnURL = request.returnURL {
            paymentView = KlarnaPaymentView(category: Self.category, returnUrl: returnURL, eventListener: self)
        } else {
            paymentView = KlarnaPaymentView(category: Self.category, eventListener: self)
        }
        // The supported per-component setting; kept for when Klarna honours it (it did not in 2.17.0, see above)
        paymentView.loggingLevel = .error
        self.paymentView = paymentView

        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        paymentView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(paymentView)
        // Klarna's hook for a view inside a scroll view: it adjusts the scroll view's insets for the keyboard. Nothing
        // is rendered inline (no load, see above) and the payer acts in Klarna's own window, so this guards against changes.
        paymentView.parentScrollView = scrollView

        // Klarna loads for a moment and then covers this screen with its own window; show that something is happening.
        // It stays until the step ends (the session keeps working after Klarna's window closes), below Klarna's view
        // so it never covers Klarna's content.
        let activityIndicator: UIActivityIndicatorView
        if #available(iOS 13.0, *) {
            activityIndicator = UIActivityIndicatorView(style: .large)
        } else {
            activityIndicator = UIActivityIndicatorView(style: .gray)
        }
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        activityIndicator.startAnimating()
        view.insertSubview(activityIndicator, belowSubview: scrollView)

        let height = paymentView.heightAnchor.constraint(equalToConstant: 0)
        paymentViewHeight = height
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: guide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            paymentView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            paymentView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            paymentView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            paymentView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            paymentView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),
            height,
            activityIndicator.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: guide.centerYAnchor)
        ])

        paymentView.initialize(clientToken: request.clientToken)
    }

    @objc private func closeTapped() {
        report(.closedByPayer)
    }

    private func report(_ event: KlarnaEvent) {
        guard let onEvent else {
            return
        }
        self.onEvent = nil
        onEvent(event)
    }

    // MARK: - KlarnaPaymentEventListener

    func klarnaInitialized(paymentView: KlarnaPaymentView) {
        // Straight to authorize, without load: no inline widget (see the class comment)
        paymentView.authorize(autoFinalize: true,
                              jsonData: klarnaAuthorizeJSONData(billingAddress: request.billingAddress,
                                                                shippingAddress: request.shippingAddress))
    }

    func klarnaLoaded(paymentView: KlarnaPaymentView) {}

    func klarnaLoadedPaymentReview(paymentView: KlarnaPaymentView) {}

    func klarnaAuthorized(paymentView: KlarnaPaymentView, approved: Bool, authToken: String?, finalizeRequired: Bool) {
        switch klarnaStepAfterAuthorized(approved: approved,
                                          hasToken: authToken?.isEmpty == false,
                                          finalizeRequired: finalizeRequired) {
        case .finalise:
            paymentView.finalise()
        case .report(let event):
            report(event)
        }
    }

    func klarnaReauthorized(paymentView: KlarnaPaymentView, approved: Bool, authToken: String?) {}

    func klarnaFinalized(paymentView: KlarnaPaymentView, approved: Bool, authToken: String?) {
        report(.authorized(approved: approved, hasToken: authToken?.isEmpty == false))
    }

    func klarnaResized(paymentView: KlarnaPaymentView, to newHeight: CGFloat) {
        paymentViewHeight?.constant = newHeight
    }

    func klarnaFailed(inPaymentView paymentView: KlarnaPaymentView, withError error: KlarnaPaymentError) {
        report(.failed(name: error.name))
    }
}
