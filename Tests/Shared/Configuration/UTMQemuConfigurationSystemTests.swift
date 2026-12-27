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

/// The rules behind the memory and CPU entries of the system settings.
final class UTMQemuConfigurationSystemTests: XCTestCase {
    private func system(memory: Int, jit: Int = 0) -> UTMQemuConfigurationSystem {
        var system = UTMQemuConfigurationSystem()
        system.memorySize = memory
        system.jitCacheSize = jit
        return system
    }

    func testMemoryBelowTheMinimumIsCleared() {
        var system = system(memory: UTMQemuConfigurationSystem.minimumMemorySizeMib - 1)
        XCTAssertFalse(system.clampMemorySettings())
        XCTAssertEqual(system.memorySize, 0)
    }

    func testTheMinimumMemoryIsKept() {
        var system = system(memory: UTMQemuConfigurationSystem.minimumMemorySizeMib)
        XCTAssertTrue(system.clampMemorySettings())
        XCTAssertEqual(system.memorySize, UTMQemuConfigurationSystem.minimumMemorySizeMib)
    }

    func testANegativeJitCacheIsCleared() {
        var system = system(memory: 1024, jit: -1)
        XCTAssertFalse(system.clampMemorySettings())
        XCTAssertEqual(system.jitCacheSize, 0)
        XCTAssertEqual(system.memorySize, 1024)
    }

    func testBothInvalidEntriesAreClearedTogether() {
        var system = system(memory: 16, jit: -5)
        XCTAssertFalse(system.clampMemorySettings())
        XCTAssertEqual(system.memorySize, 0)
        XCTAssertEqual(system.jitCacheSize, 0)
    }

    func testValidMemorySettingsAreLeftAlone() {
        var system = system(memory: 1024, jit: 256)
        XCTAssertTrue(system.clampMemorySettings())
        XCTAssertEqual(system.memorySize, 1024)
        XCTAssertEqual(system.jitCacheSize, 256)
    }

    func testTheDefaultJitCacheIsAQuarterOfTheMemoryAndIsMirroredWithoutTheEntitlement() {
        let system = system(memory: 1024)
        XCTAssertEqual(system.effectiveJitCacheSizeMib, 256)
        XCTAssertEqual(system.estimatedMemoryUsageMib(hasJitEntitlements: true), 1024 + 256 + 128)
        XCTAssertEqual(system.estimatedMemoryUsageMib(hasJitEntitlements: false), 1024 + 512 + 128)
    }

    /// Mac OS X translates more code than a quarter of the memory of a Power Mac holds.
    func testPowerMacHasALargeJitCacheByDefault() {
        var system = system(memory: 512)
        system.architecture = .ppc
        system.target = QEMUTarget_ppc.mac99
        #if os(macOS)
        XCTAssertEqual(system.effectiveJitCacheSizeMib, 1024)
        #else
        XCTAssertEqual(system.effectiveJitCacheSizeMib, 128, "the memory of an app is limited")
        #endif
        system.jitCacheSize = 64
        XCTAssertEqual(system.effectiveJitCacheSizeMib, 64)
        system.jitCacheSize = 0
        #if os(macOS)
        system.architecture = .ppc64
        system.target = QEMUTarget_ppc64.powermac7_3
        XCTAssertEqual(system.effectiveJitCacheSizeMib, 1024)
        #endif
        system.architecture = .ppc
        system.target = QEMUTarget_ppc.g3beige
        XCTAssertEqual(system.effectiveJitCacheSizeMib, 128)
    }

    func testAnExplicitJitCacheSizeIsUsedAsIs() {
        let system = system(memory: 1024, jit: 100)
        XCTAssertEqual(system.effectiveJitCacheSizeMib, 100)
        XCTAssertEqual(system.estimatedMemoryUsageMib(hasJitEntitlements: true), 1024 + 100 + 128)
        XCTAssertEqual(system.estimatedMemoryUsageMib(hasJitEntitlements: false), 1024 + 200 + 128)
    }

    func testUsageWithinTheThresholdIsNotFlagged() {
        let system = system(memory: 1024)
        XCTAssertFalse(system.isMemoryOverallocated(totalDeviceMemoryMib: 2048, hasJitEntitlements: false), "1024 + 512 + 128 is under 90% of 2048")
    }

    func testUsageOverTheThresholdIsFlagged() {
        let system = system(memory: 1200)
        XCTAssertTrue(system.isMemoryOverallocated(totalDeviceMemoryMib: 2048, hasJitEntitlements: false), "1200 + 600 + 128 is over 90% of 2048")
        XCTAssertFalse(system.isMemoryOverallocated(totalDeviceMemoryMib: 2048, hasJitEntitlements: true), "1200 + 300 + 128 is under 90% of 2048")
    }

    func testAHugeEntryDoesNotTrap() {
        let system = system(memory: Int.max / 8)
        XCTAssertTrue(system.isMemoryOverallocated(totalDeviceMemoryMib: 65536, hasJitEntitlements: false))
    }

    func testANegativeCoreCountMeansTheDefault() {
        var system = UTMQemuConfigurationSystem()
        system.cpuCount = -3
        system.clampCpuCount()
        XCTAssertEqual(system.cpuCount, 0)
        system.cpuCount = 4
        system.clampCpuCount()
        XCTAssertEqual(system.cpuCount, 4)
    }

    // MARK: Machine types removed from QEMU

    private func decodedTarget(_ target: String, architecture: String) throws -> String {
        let plist: [String: Any] = [
            "Architecture": architecture, "Target": target, "CPU": "default",
            "CPUFlagsAdd": [String](), "CPUFlagsRemove": [String](), "CPUCount": 0,
            "ForceMulticore": false, "MemorySize": 1024, "JITCacheSize": 0,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        return try PropertyListDecoder().decode(UTMQemuConfigurationSystem.self, from: data).target.rawValue
    }

    private func oldestVersion(of board: String, in type: any QEMUTarget.Type) throws -> String {
        let versions = type.allRawValues.filter { $0.hasPrefix(board + "-") && $0.dropFirst(board.count + 1).first?.isNumber == true }
        return try XCTUnwrap(versions.min { $0.compare($1, options: .numeric) == .orderedAscending })
    }

    func testARemovedMachineVersionBecomesTheOldestOneLeft() throws {
        let q35 = try oldestVersion(of: "pc-q35", in: QEMUTarget_x86_64.self)
        XCTAssertEqual(try decodedTarget("pc-q35-2.4", architecture: "x86_64"), q35)
        XCTAssertEqual(try decodedTarget("pc-q35-4.0.1", architecture: "x86_64"), q35, "a version with three parts")
        XCTAssertEqual(try decodedTarget("virt-2.10", architecture: "aarch64"), try oldestVersion(of: "virt", in: QEMUTarget_aarch64.self))
    }

    func testAMachineVersionQemuStillHasIsKept() throws {
        let newest = try XCTUnwrap(QEMUTarget_x86_64.allRawValues.filter { $0.hasPrefix("pc-q35-") }.max { $0.compare($1, options: .numeric) == .orderedAscending })
        XCTAssertEqual(try decodedTarget(newest, architecture: "x86_64"), newest)
        XCTAssertEqual(try decodedTarget("q35", architecture: "x86_64"), "q35")
    }

    func testAMachineWithoutASuccessorIsRefused() {
        XCTAssertThrowsError(try decodedTarget("pc-q35-99.0", architecture: "x86_64"), "newer than this QEMU")
        XCTAssertThrowsError(try decodedTarget("not-a-machine", architecture: "x86_64"))
    }

    // MARK: Machine of a saved state

    private func system(_ architecture: QEMUArchitecture, _ target: any QEMUTarget) -> UTMQemuConfigurationSystem {
        var system = UTMQemuConfigurationSystem()
        system.architecture = architecture
        system.target = target
        return system
    }

    func testATargetIsResolvedToTheVersionItStandsFor() throws {
        XCTAssertEqual(system(.aarch64, QEMUTarget_aarch64.virt).resolvedTarget, try newestVersion(of: "virt", in: QEMUTarget_aarch64.self))
        XCTAssertEqual(system(.x86_64, QEMUTarget_x86_64.q35).resolvedTarget, try newestVersion(of: "pc-q35", in: QEMUTarget_x86_64.self))
        XCTAssertEqual(system(.x86_64, QEMUTarget_x86_64.pc).resolvedTarget, try newestVersion(of: "pc-i440fx", in: QEMUTarget_x86_64.self))
        XCTAssertEqual(system(.x86_64, QEMUTarget_x86_64.pc_q35_10_0).resolvedTarget, "pc-q35-10.0")
        XCTAssertEqual(system(.ppc, QEMUTarget_ppc.mac99).resolvedTarget, "mac99", "not versioned")
    }

    private func newestVersion(of board: String, in type: any QEMUTarget.Type) throws -> String {
        let versions = type.allRawValues.filter { $0.hasPrefix(board + "-") && $0.dropFirst(board.count + 1).first?.isNumber == true }
        return try XCTUnwrap(versions.max { $0.compare($1, options: .numeric) == .orderedAscending })
    }

    /// States saved before the machine was recorded are from QEMU 10.0.
    func testAStateWithoutARecordedMachineIsFromQemu10() {
        var kernelIrqchip: Bool?
        if #available(macOS 15, *) {
            kernelIrqchip = true
        }
        XCTAssertEqual(system(.aarch64, QEMUTarget_aarch64.virt).unrecordedMachine(isHypervisorUsed: true), .init(type: "virt-10.0", hasKernelIrqchip: kernelIrqchip))
        XCTAssertEqual(system(.aarch64, QEMUTarget_aarch64.virt).unrecordedMachine(isHypervisorUsed: false), .init(type: "virt-10.0"))
        XCTAssertEqual(system(.x86_64, QEMUTarget_x86_64.q35).unrecordedMachine(isHypervisorUsed: true), .init(type: "pc-q35-10.0"))
        XCTAssertEqual(system(.x86_64, QEMUTarget_x86_64.pc_q35_9_0).unrecordedMachine(isHypervisorUsed: false), .init(type: "pc-q35-9.0"), "a version the user chose")
        XCTAssertEqual(system(.ppc, QEMUTarget_ppc.mac99).unrecordedMachine(isHypervisorUsed: false), .init(type: "mac99"), "without the pointer of Mac OS 9")
        XCTAssertEqual(system(.ppc, QEMUTarget_ppc.g3beige).unrecordedMachine(isHypervisorUsed: false), .init(type: "g3beige"))
        XCTAssertEqual(system(.riscv64, QEMUTarget_riscv64.virt).unrecordedMachine(isHypervisorUsed: false), .init(type: "virt"))
        // an alias without a version has to compare equal to the machine that runs
        let powernv = system(.ppc64, QEMUTarget_ppc64.powernv)
        XCTAssertEqual(powernv.unrecordedMachine(isHypervisorUsed: false), .init(type: powernv.resolvedTarget))
    }
}
