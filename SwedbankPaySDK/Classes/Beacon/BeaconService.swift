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

/// Sends the SDK's event-logging beacons. Used from the main queue and from URLSession's queues, so all state is
/// accessed on `queue`; requests are started outside it, as a failed one may report back at once.
class BeaconService {
    static let shared = BeaconService()

    private let queue = DispatchQueue(label: "BeaconService")

    private var _href: String?
    var href: String? {
        get { queue.sync { _href } }
        set { queue.sync { _href = newValue } }
    }

    /// Beacons waiting to be sent: new ones, and ones whose request failed (re-sent on the next log).
    private var beacons: [Beacon] = []

    func clear() {
        queue.sync { beacons = [] }
    }

    func log(type: BeaconType) {
        let (href, pending): (String?, [Beacon]) = queue.sync {
            beacons.append(Beacon(actionType: type, created: Date()))
            let pending = beacons
            beacons = []
            return (_href, pending)
        }

        for beacon in pending.reversed() {
            BeaconEndpointRouter(href: href, beacon: beacon).makeRequest { result in
                if case .failure = result {
                    self.queue.sync { self.beacons.append(beacon) }
                }
            }
        }
    }
}
