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

import XCTest
@testable import SwedbankPaySDK

/// The session logs events from the main queue and from URLSession's queues, so BeaconService must be safe to use
/// from several threads at once.
final class BeaconServiceTests: XCTestCase {
    func testLoggingAndClearingFromManyThreadsAtOnce() {
        let service = BeaconService()
        // No href: every send fails at once, so the beacons stay queued and are re-sent on each log, all without
        // network access.
        DispatchQueue.concurrentPerform(iterations: 2_000) { i in
            switch i % 10 {
            case 0:
                service.clear()
            case 1:
                service.href = nil
            default:
                service.log(type: .sdkMethodInvoked(name: "test\(i)", succeeded: true, values: nil))
            }
        }
    }
}
