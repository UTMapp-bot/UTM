//
// Copyright © 2022 osy. All rights reserved.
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

import Foundation

/// Basic hardware settings.
struct UTMQemuConfigurationSystem: Codable {
    /// The QEMU architecture to emulate.
    var architecture: QEMUArchitecture = .x86_64
    
    /// The QEMU machine target to emulate.
    var target: any QEMUTarget = QEMUTarget_x86_64.q35
    
    /// The QEMU CPU to emulate. Note that `default` will use the default CPU for the architecture.
    var cpu: any QEMUCPU = QEMUCPU_x86_64.default
    
    /// Optional list of CPU flags to add to the target CPU.
    var cpuFlagsAdd: [any QEMUCPUFlag] = []
    
    /// Optional list of CPU flags to remove from the defaults of the target CPU. Parsed after `cpuFlagsAdd`.
    var cpuFlagsRemove: [any QEMUCPUFlag] = []
    
    /// Number of CPU cores to emulate. Set to 0 to match the number of available cores on the host.
    var cpuCount: Int = 0
    
    /// Set to true to force emulation on multiple cores even when the results may be incorrect.
    var isForceMulticore: Bool = false
    
    /// The RAM of the guest in MiB.
    var memorySize: Int = 512
    
    /// The JIT cache (code cache) in MiB.
    var jitCacheSize: Int = 0
    
    enum CodingKeys: String, CodingKey {
        case architecture = "Architecture"
        case target = "Target"
        case cpu = "CPU"
        case cpuFlagsAdd = "CPUFlagsAdd"
        case cpuFlagsRemove = "CPUFlagsRemove"
        case cpuCount = "CPUCount"
        case isForceMulticore = "ForceMulticore"
        case memorySize = "MemorySize"
        case jitCacheSize = "JITCacheSize"
    }
    
    init() {
    }
    
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        architecture = try values.decode(QEMUArchitecture.self, forKey: .architecture)
        do {
            target = try values.decode(architecture.targetType, forKey: .target)
        } catch UTMConfigurationError.invalidConfigurationValue(let value) {
            guard let successor = Self.oldestSupportedVersion(ofTarget: value, in: architecture.targetType) else {
                throw UTMConfigurationError.invalidConfigurationValue(value)
            }
            logger.warning("Machine '\(value)' was removed from QEMU, using '\(successor.rawValue)' instead")
            target = successor
        }
        do {
            cpu = try values.decode(architecture.cpuType, forKey: .cpu)
        } catch UTMConfigurationError.invalidConfigurationValue(let value) {
            logger.warning("Unable to decode CPU '\(value)', resetting to default CPU")
            cpu = architecture.cpuType.default
        }
        cpuFlagsAdd = try values.decode([AnyQEMUConstant].self, forKey: .cpuFlagsAdd)
        cpuFlagsRemove = try values.decode([AnyQEMUConstant].self, forKey: .cpuFlagsRemove)
        cpuCount = try values.decode(Int.self, forKey: .cpuCount)
        isForceMulticore = try values.decode(Bool.self, forKey: .isForceMulticore)
        memorySize = try values.decode(Int.self, forKey: .memorySize)
        jitCacheSize = try values.decode(Int.self, forKey: .jitCacheSize)
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(architecture, forKey: .architecture)
        try container.encode(target.asAnyQEMUConstant(), forKey: .target)
        try container.encode(cpu.asAnyQEMUConstant(), forKey: .cpu)
        try container.encode(cpuFlagsAdd.map({ flag in flag.asAnyQEMUConstant() }), forKey: .cpuFlagsAdd)
        try container.encode(cpuFlagsRemove.map({ flag in flag.asAnyQEMUConstant() }), forKey: .cpuFlagsRemove)
        try container.encode(cpuCount, forKey: .cpuCount)
        try container.encode(isForceMulticore, forKey: .isForceMulticore)
        try container.encode(memorySize, forKey: .memorySize)
        try container.encode(jitCacheSize, forKey: .jitCacheSize)
    }
}

// MARK: - Machine types removed from QEMU

extension UTMQemuConfigurationSystem {
    /// Splits a versioned machine type such as `pc-q35-4.0.1` into its board and version.
    private static func versionedTarget(_ rawValue: String) -> (board: Substring, version: [Int])? {
        guard let separator = rawValue.lastIndex(of: "-") else {
            return nil
        }
        let components = rawValue[rawValue.index(after: separator)...].split(separator: ".", omittingEmptySubsequences: false)
        let version = components.compactMap { Int($0) }
        guard components.count >= 2 && version.count == components.count else {
            return nil
        }
        return (rawValue[..<separator], version)
    }

    /// QEMU removes a versioned machine type six years after its release. The oldest remaining
    /// version of the same board is the closest to the hardware the guest was installed on.
    private static func oldestSupportedVersion(ofTarget rawValue: String, in type: any QEMUTarget.Type) -> (any QEMUTarget)? {
        guard let removed = versionedTarget(rawValue) else {
            return nil
        }
        let successor = type.allRawValues
            .compactMap { candidate in versionedTarget(candidate).map { (rawValue: candidate, board: $0.board, version: $0.version) } }
            .filter { $0.board == removed.board && removed.version.lexicographicallyPrecedes($0.version) }
            .min { $0.version.lexicographicallyPrecedes($1.version) }
        return successor.flatMap { type.init(rawValue: $0.rawValue) }
    }
}

// MARK: - Machine of a saved state

/// The machine a running state was saved on. QEMU only loads the state into the same one, while a
/// target such as `virt` or `q35` stands for a newer version with every QEMU release.
struct UTMQemuSavedMachine: Codable, Hashable {
    /// Machine type with its version
    var type: String

    /// The interrupt controller is the one of the hypervisor, `nil` for the default of the machine
    var hasKernelIrqchip: Bool?

    /// The VGA card of a Power Mac has the pointer of Mac OS 9, `nil` if it does not
    var hasMacPointer: Bool?

    /// The guest was given the CPU features of the fast emulation, `nil` if it was not
    var hasFastEmulation: Bool?

    /// The guest had nested virtualization, `nil` if it did not
    var hasNestedVirtualization: Bool?

    private enum CodingKeys: String, CodingKey {
        case type = "Type"
        case hasKernelIrqchip = "KernelIrqchip"
        case hasMacPointer = "MacPointer"
        case hasFastEmulation = "FastEmulation"
        case hasNestedVirtualization = "NestedVirtualization"
    }
}

extension UTMQemuConfigurationSystem {
    /// QEMU version of the releases that did not record the machine of a state
    private static let unrecordedVersion = "10.0"

    /// The version that the target currently stands for, or the target itself
    var resolvedTarget: String {
        // QEMU names it in the description, as in "QEMU 11.2 ARM Virtual Machine (alias of virt-11.2) (virt)"
        let description = target.prettyValue
        guard let start = description.range(of: "(alias of ")?.upperBound,
              let end = description[start...].firstIndex(of: ")") else {
            return target.rawValue
        }
        return String(description[start..<end])
    }

    /// The machine of a state for which none was recorded: without anything that was added since
    func unrecordedMachine(isHypervisorUsed: Bool) -> UTMQemuSavedMachine {
        guard let resolved = Self.versionedTarget(resolvedTarget) else {
            return UTMQemuSavedMachine(type: resolvedTarget)
        }
        let type = resolvedTarget == target.rawValue ? target.rawValue : "\(resolved.board)-\(Self.unrecordedVersion)"
        var machine = UTMQemuSavedMachine(type: type)
        if architecture == .aarch64 && resolved.board == "virt" && isHypervisorUsed {
            // that QEMU used the interrupt controller of the hypervisor wherever there was one
            if #available(macOS 15, *) {
                machine.hasKernelIrqchip = true
            }
        }
        return machine
    }
}

// MARK: - Conversion of old config format

extension UTMQemuConfigurationSystem {
    init(migrating oldConfig: UTMLegacyQemuConfiguration) {
        self.init()
        if let archStr = oldConfig.systemArchitecture, let arch = QEMUArchitecture(rawValue: archStr) {
            architecture = arch
        }
        if let targetStr = oldConfig.systemTarget {
            target = architecture.targetType.init(rawValue: targetStr) ?? architecture.targetType.default
        }
        if let cpuStr = oldConfig.systemCPU {
            cpu = architecture.cpuType.init(rawValue: cpuStr) ?? architecture.cpuType.default
        }
        if let cpuCountNum = oldConfig.systemCPUCount {
            cpuCount = cpuCountNum.intValue
        }
        if let oldFlags = oldConfig.systemCPUFlags {
            for oldFlag in oldFlags {
                var newFlag = oldFlag
                let isAdd: Bool
                if oldFlag.starts(with: "-") {
                    newFlag.removeFirst()
                    isAdd = false
                } else if oldFlag.starts(with: "+") {
                    newFlag.removeFirst()
                    isAdd = true
                } else {
                    isAdd = true
                }
                let flag = AnyQEMUConstant(rawValue: newFlag)!
                if isAdd {
                    cpuFlagsAdd.append(flag)
                } else {
                    cpuFlagsRemove.append(flag)
                }
            }
        }
        isForceMulticore = oldConfig.systemForceMulticore
        if let memoryNum = oldConfig.systemMemory {
            memorySize = memoryNum.intValue
        }
        if let jitCacheNum = oldConfig.systemJitCacheSize {
            jitCacheSize = jitCacheNum.intValue
        }
    }
}

// MARK: - Editing rules

extension UTMQemuConfigurationSystem {
    /// Smallest memory size QEMU is given; a smaller entry is cleared.
    static let minimumMemorySizeMib = 32
    
    /// Memory QEMU itself needs on top of the guest memory and JIT cache, in MiB.
    static let baseMemoryUsageMib = 128
    
    /// Share of the device memory the estimated usage may reach before it is flagged.
    static let memoryWarningThreshold = 0.9
    
    /// Clears a memory size below the minimum and a negative JIT cache size when editing
    /// ends. Returns false when it cleared either, in which case there is nothing to estimate.
    mutating func clampMemorySettings() -> Bool {
        var isValid = true
        if memorySize < Self.minimumMemorySizeMib {
            memorySize = 0
            isValid = false
        }
        if jitCacheSize < 0 {
            jitCacheSize = 0
            isValid = false
        }
        return isValid
    }
    
    /// Mac OS X has several hundred MiB of translated code when its desktop appears. QEMU
    /// empties a full cache and translates everything again.
    private static let powerMacJitCacheSizeMib = 1024

    /// The JIT cache size QEMU is given: the entry, or by default a quarter of the memory and
    /// more for a Power Mac, which has little memory. iOS limits the memory of an app too much for that.
    var effectiveJitCacheSizeMib: Int {
        guard jitCacheSize <= 0 else {
            return jitCacheSize
        }
        #if os(macOS)
        if [.ppc, .ppc64].contains(architecture) && (target.rawValue == QEMUTarget_ppc.mac99.rawValue || target.isPowerMacG5Machine) {
            return max(memorySize / 4, Self.powerMacJitCacheSizeMib)
        }
        #endif
        return memorySize / 4
    }
    
    /// Host memory the VM is expected to use, in MiB: the guest memory, the JIT cache
    /// (mirrored without the JIT entitlement) and QEMU's own needs.
    func estimatedMemoryUsageMib(hasJitEntitlements: Bool) -> Int {
        let jitMirrorMultiplier = hasJitEntitlements ? 1 : 2
        return memorySize + jitMirrorMultiplier * effectiveJitCacheSizeMib + Self.baseMemoryUsageMib
    }
    
    /// Whether the estimated usage exceeds the warning threshold of the device memory.
    func isMemoryOverallocated(totalDeviceMemoryMib: UInt64, hasJitEntitlements: Bool) -> Bool {
        Double(estimatedMemoryUsageMib(hasJitEntitlements: hasJitEntitlements)) > Double(totalDeviceMemoryMib) * Self.memoryWarningThreshold
    }
    
    /// Clears a negative core count when editing ends; zero means the default.
    mutating func clampCpuCount() {
        if cpuCount < 0 {
            cpuCount = 0
        }
    }
    
    /// Whether the firmware for this machine can boot with Secure Boot keys.
    var hasSecureBootSupport: Bool {
        architecture.hasSecureBootSupport && target.hasSecureBootSupport
    }
}
