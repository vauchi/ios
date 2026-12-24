// SPDX-FileCopyrightText: 2026 Mattia Egloff <mattia.egloff@pm.me>
// SPDX-License-Identifier: GPL-3.0-or-later

import AppleHw
import CommandContract
import EventContract
import Foundation

protocol AppleHardwarePort: AnyObject {
    var onEvent: ((Event) -> Void)? { get set }
    func execute(_ command: Command) -> Bool
}

extension AppleHardware: AppleHardwarePort {}

/// Called on the main thread, as required by AppleHardware's ports.
final class LocationHardwareBridge {
    private let hardware: any AppleHardwarePort

    init(hardware: any AppleHardwarePort = AppleHardware(), report: @escaping (Result<String, Error>) -> Void) {
        self.hardware = hardware
        hardware.onEvent = { event in
            report(Result {
                let data = try JSONEncoder().encode(event)
                guard let json = String(data: data, encoding: .utf8) else {
                    throw EncodingError.invalidValue(event, .init(
                        codingPath: [], debugDescription: "Invalid UTF-8 event"
                    ))
                }
                return json
            })
        }
    }

    func request(timeoutMs: UInt32) throws {
        let json = #"{"LocationRequest":{"timeout_ms":\#(timeoutMs)}}"#
        let command = try JSONDecoder().decode(Command.self, from: Data(json.utf8))
        _ = hardware.execute(command)
    }

    @discardableResult
    func executeAddressBookCommands(from data: Data) throws -> Int {
        let envelope = try JSONDecoder().decode(HardwareCommandEnvelope.self, from: data)
        return envelope.commands.reduce(into: 0) { executed, command in
            guard case let .commandClass(variant) = command,
                  variant.upsertAddressBookContact != nil || variant.removeAddressBookContact != nil
            else { return }
            if hardware.execute(command) {
                executed += 1
            }
        }
    }
}

private struct HardwareCommandEnvelope: Decodable {
    let commands: [Command]
}
