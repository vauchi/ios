// SPDX-FileCopyrightText: 2026 Mattia Egloff <mattia.egloff@pm.me>
// SPDX-License-Identifier: GPL-3.0-or-later

import CommandContract
import EventContract
@testable import Vauchi
import XCTest

@MainActor
final class AddressBookDispatchTests: XCTestCase {
    private var tempDir: URL!
    private var repo: VauchiRepository!
    private var viewModel: AppViewModel!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        repo = try VauchiRepository(dataDir: tempDir.path)
        try repo.createIdentity(displayName: "Address Book Dispatch Test")
        viewModel = AppViewModel(appEngine: repo.appEngine)
    }

    override func tearDownWithError() throws {
        viewModel = nil
        repo = nil
        try? FileManager.default.removeItem(at: tempDir)
    }

    // @scenario: contacts_management :: An opted-in contact update reaches the phone address book
    func testPresentationEnvelopeRoutesAddressBookCommandsToHardware() throws {
        let hardware = AddressBookRecordingHardware()
        viewModel.locationHardwareBridge = LocationHardwareBridge(hardware: hardware) { _ in }
        let json =
            #"{"commands":[{"UpsertAddressBookContact":{"contact_id":"c1","display_name":"Bob","fields":["# +
            #"{"field_type":"phone","label":"Mobile","value":"+41 79 000 00 01"}]}},"# +
            #"{"RemoveAddressBookContact":{"contact_id":"c1"}}]}"#

        viewModel.receivePresentationEnvelope(json)

        guard hardware.commands.count == 2 else {
            return XCTFail("expected two address-book commands, got \(hardware.commands.count)")
        }
        let encoded = try hardware.commands.map {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? NSDictionary
        }
        XCTAssertEqual(encoded[0], [
            "UpsertAddressBookContact": [
                "contact_id": "c1",
                "display_name": "Bob",
                "fields": [[
                    "field_type": "phone",
                    "label": "Mobile",
                    "value": "+41 79 000 00 01",
                ]],
            ],
        ])
        XCTAssertEqual(encoded[1], ["RemoveAddressBookContact": ["contact_id": "c1"]])
    }

    /// @internal
    func testContactsUsageDescriptionExplainsSelectedContactWriteBack() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Info", withExtension: "plist"))
        let properties = try NSDictionary(contentsOf: url, error: ())

        XCTAssertEqual(
            properties["NSContactsUsageDescription"] as? String,
            "Vauchi adds only the contacts you select to your phone's address book and updates their shared details."
        )
    }
}

private final class AddressBookRecordingHardware: AppleHardwarePort {
    var onEvent: ((Event) -> Void)?
    var commands: [Command] = []

    func execute(_ command: Command) -> Bool {
        commands.append(command)
        return true
    }
}
