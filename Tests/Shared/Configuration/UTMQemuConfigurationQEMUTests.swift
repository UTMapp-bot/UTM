//
// Copyright © 2026 Turing Software, LLC. All rights reserved.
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
//

import XCTest
@testable import UTM

/// The rules behind the QEMU tweaks and maintenance settings.
final class UTMQemuConfigurationQEMUTests: XCTestCase {
    /// The default machine, which supports Secure Boot.
    private let system = UTMQemuConfigurationSystem()

    func testAddingATPMResetsUefiVariablesAndPreloadsSecureBootKeys() {
        var qemu = UTMQemuConfigurationQEMU()
        qemu.setTPMDevice(true, for: system)
        XCTAssertTrue(qemu.hasTPMDevice)
        XCTAssertTrue(qemu.isUefiVariableResetRequested)
        XCTAssertTrue(qemu.hasPreloadedSecureBootKeys)
    }

    func testRemovingTheTPMDropsTheKeyPreloadButKeepsTheResetRequest() {
        var qemu = UTMQemuConfigurationQEMU()
        qemu.setTPMDevice(true, for: system)
        qemu.setTPMDevice(false, for: system)
        XCTAssertFalse(qemu.hasTPMDevice)
        XCTAssertTrue(qemu.isUefiVariableResetRequested)
        XCTAssertFalse(qemu.hasPreloadedSecureBootKeys)
    }

    func testCancellingTheVariableResetDropsTheKeyPreload() {
        var qemu = UTMQemuConfigurationQEMU()
        qemu.setTPMDevice(true, for: system)
        qemu.setUefiVariableResetRequested(false)
        XCTAssertFalse(qemu.isUefiVariableResetRequested)
        XCTAssertFalse(qemu.hasPreloadedSecureBootKeys)
        XCTAssertTrue(qemu.hasTPMDevice)
    }

    func testRequestingTheVariableResetDoesNotPreloadKeysByItself() {
        var qemu = UTMQemuConfigurationQEMU()
        qemu.setUefiVariableResetRequested(true)
        XCTAssertTrue(qemu.isUefiVariableResetRequested)
        XCTAssertFalse(qemu.hasPreloadedSecureBootKeys)
    }

    func testSecureBootKeysNeedAResetAndATPM() {
        for (isReset, hasTPM) in [(false, false), (true, false), (false, true), (true, true)] {
            var qemu = UTMQemuConfigurationQEMU()
            qemu.isUefiVariableResetRequested = isReset
            qemu.hasTPMDevice = hasTPM
            XCTAssertEqual(qemu.canPreloadSecureBootKeys(for: system), isReset && hasTPM, "reset \(isReset), TPM \(hasTPM)")
        }
    }

    func testUefiIsSupportedOnlyWhereFirmwareShips() {
        let supported: Set<QEMUArchitecture> = [.arm, .aarch64, .i386, .x86_64, .loongarch64, .riscv64]
        for architecture in QEMUArchitecture.allCases {
            XCTAssertEqual(architecture.hasUefiSupport, supported.contains(architecture), "\(architecture)")
        }
    }

    func testPcAndQ35MachinesShareTheirDefaults() {
        XCTAssertTrue(QEMUTarget_x86_64.pc.isPcOrQ35Machine)
        XCTAssertTrue(QEMUTarget_x86_64.q35.isPcOrQ35Machine)
        XCTAssertTrue(QEMUTarget_i386.pc.isPcOrQ35Machine)
        XCTAssertFalse(QEMUTarget_x86_64.isapc.isPcOrQ35Machine)
        XCTAssertFalse(QEMUTarget_x86_64.microvm.isPcOrQ35Machine)
    }

    func testPS2ControllerIsOnlyForPcAndQ35Machines() {
        XCTAssertTrue(QEMUTarget_x86_64.pc.hasPS2ControllerSupport)
        XCTAssertTrue(QEMUTarget_x86_64.q35.hasPS2ControllerSupport)
        let versioned = QEMUTarget_x86_64.allCases.filter { $0.rawValue.hasPrefix("pc-q35-") }
        XCTAssertFalse(versioned.isEmpty)
        XCTAssertTrue(versioned.allSatisfy { $0.hasPS2ControllerSupport })
        XCTAssertFalse(QEMUTarget_x86_64.isapc.hasPS2ControllerSupport)
        XCTAssertFalse(QEMUTarget_x86_64.microvm.hasPS2ControllerSupport)
        XCTAssertFalse(QEMUTarget_aarch64.virt.hasPS2ControllerSupport)
    }
}

// MARK: - Secure Boot support

extension UTMQemuConfigurationQEMUTests {
    /// riscv64 ships no Secure Boot variables image: adding a TPM there must not ask for
    /// one, or saving the VM fails copying a file that does not exist.
    @MainActor func testTPMOnAMachineWithoutSecureBootStillSaves() async throws {
        var system = UTMQemuConfigurationSystem()
        system.architecture = .riscv64
        system.target = QEMUTarget_riscv64.default
        var qemu = UTMQemuConfigurationQEMU(forArchitecture: system.architecture, target: system.target)
        XCTAssertTrue(qemu.hasUefiBoot)
        qemu.setTPMDevice(true, for: system)
        XCTAssertFalse(qemu.hasPreloadedSecureBootKeys)
        XCTAssertFalse(qemu.canPreloadSecureBootKeys(for: system))
        let dataURL = FileManager.default.temporaryDirectory.appendingPathComponent("QEMUTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataURL, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dataURL)
        }
        _ = try await qemu.saveData(to: dataURL, for: system)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dataURL.appendingPathComponent(QEMUPackageFileName.efiVariables.rawValue).path))
    }

    /// The wizard and a VM start that recreates missing variables set the key preload from
    /// the TPM directly; saving must still use the plain variables where Secure Boot is unsupported.
    @MainActor func testKeyPreloadIsIgnoredOnAMachineWithoutSecureBoot() async throws {
        var system = UTMQemuConfigurationSystem()
        system.architecture = .riscv64
        system.target = QEMUTarget_riscv64.default
        var qemu = UTMQemuConfigurationQEMU(forArchitecture: system.architecture, target: system.target)
        qemu.hasTPMDevice = true
        qemu.hasPreloadedSecureBootKeys = true
        let dataURL = FileManager.default.temporaryDirectory.appendingPathComponent("QEMUTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataURL, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dataURL)
        }
        _ = try await qemu.saveData(to: dataURL, for: system)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dataURL.appendingPathComponent(QEMUPackageFileName.efiVariables.rawValue).path))
    }

    // MARK: Settings that older versions do not have

    /// Encodes the settings, removes the keys and decodes them again, as from an older version.
    private func decoded(_ qemu: UTMQemuConfigurationQEMU, without keys: [String]) throws -> UTMQemuConfigurationQEMU {
        let data = try PropertyListEncoder().encode(qemu)
        var plist = try XCTUnwrap(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        for key in keys {
            XCTAssertNotNil(plist.removeValue(forKey: key), key)
        }
        return try PropertyListDecoder().decode(UTMQemuConfigurationQEMU.self, from: PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
    }

    func testFastEmulationIsOffInOlderConfigurations() throws {
        var qemu = UTMQemuConfigurationQEMU()
        qemu.hasFastEmulation = true
        XCTAssertTrue(try decoded(qemu, without: []).hasFastEmulation)
        XCTAssertFalse(try decoded(qemu, without: ["FastEmulation"]).hasFastEmulation)
    }

    func testNestedVirtualizationIsOffInOlderConfigurations() throws {
        var qemu = UTMQemuConfigurationQEMU()
        qemu.hasNestedVirtualization = true
        XCTAssertTrue(try decoded(qemu, without: []).hasNestedVirtualization)
        XCTAssertFalse(try decoded(qemu, without: ["NestedVirtualization"]).hasNestedVirtualization)
    }

    // MARK: NVRAM of the Power Mac G5

    private func makeDataDirectory() throws -> URL {
        let dataURL = FileManager.default.temporaryDirectory.appendingPathComponent("QEMUTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataURL, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dataURL)
        }
        return dataURL
    }

    @MainActor func testPowerMacG5GetsAnEmptyNvram() async throws {
        var system = UTMQemuConfigurationSystem()
        system.architecture = .ppc64
        system.target = QEMUTarget_ppc64.powermac7_3
        var qemu = UTMQemuConfigurationQEMU(forArchitecture: system.architecture, target: system.target)
        let dataURL = try makeDataDirectory()
        let nvramURL = dataURL.appendingPathComponent(QEMUPackageFileName.macNvram.rawValue)
        let saved = try await qemu.saveData(to: dataURL, for: system)
        XCTAssertTrue(saved.contains(nvramURL), "a file that is not listed is deleted from the VM")
        XCTAssertEqual(qemu.macNvramURL, nvramURL)
        let image = try Data(contentsOf: nvramURL)
        XCTAssertEqual(Array(image[0..<4]), [0x51, 0x46, 0x49, 0xfb], "a QCOW2 image, or no state could be saved")
        XCTAssertEqual(image[24..<32].reduce(0) { $0 << 8 | UInt64($1) }, 16 * 1024, "the only size that the machine takes")
    }

    /// Saving the settings again must not reset the startup disk.
    @MainActor func testPowerMacG5KeepsItsNvram() async throws {
        var system = UTMQemuConfigurationSystem()
        system.architecture = .ppc64
        system.target = QEMUTarget_ppc64.powermac7_3
        var qemu = UTMQemuConfigurationQEMU(forArchitecture: system.architecture, target: system.target)
        let dataURL = try makeDataDirectory()
        let nvramURL = dataURL.appendingPathComponent(QEMUPackageFileName.macNvram.rawValue)
        try Data("written by the guest".utf8).write(to: nvramURL)
        let saved = try await qemu.saveData(to: dataURL, for: system)
        XCTAssertTrue(saved.contains(nvramURL))
        XCTAssertEqual(try Data(contentsOf: nvramURL), Data("written by the guest".utf8))
    }

    @MainActor func testOtherMachinesGetNoMacNvram() async throws {
        var system = UTMQemuConfigurationSystem()
        system.architecture = .ppc64
        system.target = QEMUTarget_ppc64.mac99
        var qemu = UTMQemuConfigurationQEMU(forArchitecture: system.architecture, target: system.target)
        let dataURL = try makeDataDirectory()
        let saved = try await qemu.saveData(to: dataURL, for: system)
        XCTAssertTrue(saved.isEmpty, "\(saved)")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dataURL.path), [])
    }
}
