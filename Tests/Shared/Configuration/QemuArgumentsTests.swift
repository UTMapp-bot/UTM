//
// Copyright © 2026 osy. All rights reserved.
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

/// Command lines generated from a configuration. Each test builds its
/// configuration in code from the per-architecture defaults, pins the host
/// state the generator reads (user defaults, capabilities, CPU count), and
/// asserts on the arguments the fix it names would have changed.
@MainActor final class QemuArgumentsTests: XCTestCase {
    private var savedCapabilities: UTMCapabilities!
    private var savedArguments: [String: Any]!
    private var resources: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        savedCapabilities = UTMCapabilities.current
        savedArguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        resources = FileManager.default.temporaryDirectory.appendingPathComponent("qemu-resources-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        UTMQemuConfiguration.resourceURLOverride = resources
    }

    override func tearDownWithError() throws {
        UTMQemuConfiguration.resourceURLOverride = nil
        UTMCapabilities.current = savedCapabilities
        UserDefaults.standard.setVolatileDomain(savedArguments, forName: UserDefaults.argumentDomain)
        try FileManager.default.removeItem(at: resources)
        try super.tearDownWithError()
    }

    /// Settings the generator reads from `UserDefaults.standard`, applied through the
    /// argument domain so nothing is written to disk and the host's own launch
    /// arguments stay in place.
    private func setDefaults(_ values: [String: Any]) {
        var domain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        domain.merge(values) { _, new in new }
        UserDefaults.standard.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
    }

    private func configuration(architecture: QEMUArchitecture, target: any QEMUTarget) -> UTMQemuConfiguration {
        let config = UTMQemuConfiguration()
        config.system.architecture = architecture
        config.system.target = target
        config.reset(forArchitecture: architecture, target: target)
        config.system.cpuCount = 2
        config.information.name = "Test"
        return config
    }

    private func drive(_ config: UTMQemuConfiguration, interface: QEMUDriveInterface, type: QEMUDriveImageType = .disk, imageURL: URL? = URL(fileURLWithPath: "/tmp/image.qcow2"), interfaceVersion: Int = UTMQemuConfigurationDrive.latestInterfaceVersion) -> UTMQemuConfigurationDrive {
        var drive = UTMQemuConfigurationDrive(forArchitecture: config.system.architecture, target: config.system.target)
        drive.imageType = type
        drive.interface = interface
        drive.imageURL = imageURL
        drive.interfaceVersion = interfaceVersion
        return drive
    }

    private func arguments(_ config: UTMQemuConfiguration) -> QEMUArgumentList {
        QEMUArgumentList(config.allArguments)
    }

    // MARK: Drives

    /// A CD drive with nothing inserted has no file, so `file.locking=off` must not
    /// be emitted for it even when file locking is globally disabled (c50daa63).
    func testNoLockingOptionForEmptyCdWhenLockingDisabled_c50daa63() throws {
        setDefaults(["UseFileLock": false])
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.drives = [drive(config, interface: .usb, type: .cd, imageURL: nil)]
        let args = arguments(config)
        let cd = try XCTUnwrap(args.value(of: "-drive", containing: "media=cdrom"))
        let options = QEMUArgumentList.options(cd)
        XCTAssertFalse(options.contains("file.locking=off"), cd)
        XCTAssertFalse(options.contains { $0.hasPrefix("file.filename=") }, cd)
        XCTAssertTrue(options.contains("readonly=on"), cd)
    }

    func testLockingDisabledOnDiskWhenSettingIsOff() throws {
        setDefaults(["UseFileLock": false])
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.drives = [drive(config, interface: .virtio)]
        let disk = try XCTUnwrap(arguments(config).value(of: "-drive", containing: "media=disk"))
        XCTAssertTrue(QEMUArgumentList.options(disk).contains("file.locking=off"), disk)
    }

    func testLockingKeptWhenSettingIsOn() throws {
        setDefaults(["UseFileLock": true])
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.drives = [drive(config, interface: .virtio)]
        let disk = try XCTUnwrap(arguments(config).value(of: "-drive", containing: "media=disk"))
        XCTAssertFalse(QEMUArgumentList.options(disk).contains("file.locking=off"), disk)
    }

    /// Machines other than the PC family take two units per IDE bus (44973db9).
    func testIdeDrivesShareBusesInPairsOnVirt() {
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.drives = (0..<3).map { _ in drive(config, interface: .ide) }
        let devices = arguments(config).devices(ofType: "ide-hd").map(QEMUArgumentList.options)
        guard devices.count == 3 else {
            return XCTFail("expected 3 IDE devices, got \(devices)")
        }
        XCTAssertTrue(devices[0].contains("bus=ide.0") && devices[0].contains("unit=0"), "\(devices[0])")
        XCTAssertTrue(devices[1].contains("bus=ide.0") && devices[1].contains("unit=1"), "\(devices[1])")
        XCTAssertTrue(devices[2].contains("bus=ide.1") && devices[2].contains("unit=0"), "\(devices[2])")
    }

    /// PC machines are hard-coded to one unit per IDE bus in QEMU (f072dced).
    func testIdeDrivesGetOneBusEachOnPc() {
        let config = configuration(architecture: .x86_64, target: QEMUTarget_x86_64.q35)
        config.drives = (0..<3).map { _ in drive(config, interface: .ide) }
        let devices = arguments(config).devices(ofType: "ide-hd").map(QEMUArgumentList.options)
        guard devices.count == 3 else {
            return XCTFail("expected 3 IDE devices, got \(devices)")
        }
        for (index, options) in devices.enumerated() {
            XCTAssertTrue(options.contains("bus=ide.\(index)"), "\(options)")
            XCTAssertFalse(options.contains { $0.hasPrefix("unit=") }, "\(options)")
        }
    }

    /// Drives saved before the pairing change keep one bus each so their guest
    /// device order does not change (interface version 0).
    func testLegacyInterfaceVersionKeepsOneIdeBusPerDrive() throws {
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.drives = (0..<2).map { _ in drive(config, interface: .ide, interfaceVersion: 0) }
        let second = try XCTUnwrap(arguments(config).devices(ofType: "ide-hd").dropFirst().first)
        let options = QEMUArgumentList.options(second)
        XCTAssertTrue(options.contains("bus=ide.1"), second)
        XCTAssertFalse(options.contains { $0.hasPrefix("unit=") }, second)
    }

    /// ARM64 guests such as Rocky Linux 9 have no driver for the LSI controller, so
    /// SCSI drives on a virt machine get one VirtIO SCSI controller (#7712).
    func testScsiDrivesUseVirtioScsiOnArm64Virt_7712() throws {
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.drives = [drive(config, interface: .scsi), drive(config, interface: .scsi, type: .cd)]
        let args = arguments(config)
        XCTAssertEqual(args.devices(ofType: "virtio-scsi-pci"), ["virtio-scsi-pci,id=scsi0"])
        XCTAssertTrue(args.devices(ofType: "lsi53c895a").isEmpty)
        let cd = try XCTUnwrap(args.devices(ofType: "scsi-cd").first)
        XCTAssertTrue(QEMUArgumentList.options(cd).contains("bus=scsi0.0"), cd)
    }

    /// Other PCI machines keep the LSI controller their guests have drivers for.
    func testScsiDrivesKeepLsiControllerOnPc() {
        let config = configuration(architecture: .x86_64, target: QEMUTarget_x86_64.q35)
        config.drives = [drive(config, interface: .scsi)]
        let args = arguments(config)
        XCTAssertEqual(args.devices(ofType: "lsi53c895a").count, 1)
        XCTAssertTrue(args.devices(ofType: "virtio-scsi-pci").isEmpty)
    }

    /// The m68k virt machine has no PCI bus and keeps its VirtIO MMIO SCSI controller (#7008).
    func testScsiDrivesUseVirtioMmioScsiOnM68kVirt() {
        let config = configuration(architecture: .m68k, target: QEMUTarget_m68k.virt)
        config.drives = [drive(config, interface: .scsi)]
        let args = arguments(config)
        XCTAssertEqual(args.devices(ofType: "virtio-scsi-device"), ["virtio-scsi-device,id=scsi0"])
        XCTAssertTrue(args.devices(ofType: "virtio-scsi-pci").isEmpty)
    }

    /// The Quadra 800 has a built-in SCSI bus, so no controller is added.
    func testScsiDrivesUseBuiltInBusOnQ800() throws {
        let config = configuration(architecture: .m68k, target: QEMUTarget_m68k.q800)
        config.drives = [drive(config, interface: .scsi)]
        let args = arguments(config)
        XCTAssertTrue(args.values(of: "-device").filter { $0.hasSuffix(",id=scsi0") }.isEmpty)
        let disk = try XCTUnwrap(args.devices(ofType: "scsi-hd").first)
        XCTAssertTrue(QEMUArgumentList.options(disk).contains("bus=scsi.0"), disk)
    }

    /// The device carries the drive's shortened serial, not its 36-character id (0f138b8a).
    func testVirtioDriveCarriesDriveSerial_0f138b8a() throws {
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.drives = [drive(config, interface: .virtio)]
        let device = try XCTUnwrap(arguments(config).devices(ofType: "virtio-blk-pci").first)
        XCTAssertTrue(QEMUArgumentList.options(device).contains("serial=\(config.drives[0].serial)"), device)
    }

    /// A saved state is resumed on the machine it was saved on, not on what the target stands for now.
    func testSavedMachineReplacesTheTarget() throws {
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.qemu.hasHypervisor = false
        config.qemu.savedMachine = UTMQemuSavedMachine(type: "virt-10.0", hasKernelIrqchip: true)
        let machine = try XCTUnwrap(arguments(config).values(of: "-machine").first)
        XCTAssertTrue(machine.hasPrefix("virt-10.0,"), machine)
        XCTAssertTrue(QEMUArgumentList.options(machine).contains("gic-version=3"), machine)
        XCTAssertFalse(try XCTUnwrap(arguments(config).values(of: "-accel").first).contains("kernel-irqchip"), "TCG has none")
    }

    /// QEMU refuses an NVMe serial longer than 20 characters, where it used to cut it off. A guest
    /// must keep seeing the serial it was installed with.
    func testNvmeSerialIsTheStartOfTheDriveIdThatFits() throws {
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.drives = [drive(config, interface: .nvme)]
        let device = try XCTUnwrap(arguments(config).devices(ofType: "nvme").first)
        XCTAssertGreaterThan(config.drives[0].id.count, 20)
        XCTAssertTrue(QEMUArgumentList.options(device).contains("serial=\(config.drives[0].id.prefix(20))"), device)
    }

    /// `-prom-env boot-device=` chooses the boot device on PowerPC, and QEMU
    /// rejects it together with `bootindex` (#5717).
    func testBootIndexOmittedWhenPromEnvSelectsBootDevice() throws {
        let config = configuration(architecture: .ppc, target: QEMUTarget_ppc.mac99)
        config.drives = [drive(config, interface: .ide)]
        config.qemu.additionalArguments = [QEMUArgument("-prom-env"), QEMUArgument("boot-device=hd:,\\yaboot")]
        let device = try XCTUnwrap(arguments(config).devices(ofType: "ide-hd").first)
        XCTAssertFalse(QEMUArgumentList.options(device).contains { $0.hasPrefix("bootindex=") }, device)
        config.qemu.additionalArguments = []
        let withIndex = try XCTUnwrap(arguments(config).devices(ofType: "ide-hd").first)
        XCTAssertTrue(QEMUArgumentList.options(withIndex).contains("bootindex=0"), withIndex)
    }

    // MARK: Display

    private func display(_ hardware: any QEMUDisplayDevice, vgaRamMib: Int? = nil) -> UTMQemuConfigurationDisplay {
        var display = UTMQemuConfigurationDisplay()
        display.hardware = hardware
        display.vgaRamMib = vgaRamMib
        return display
    }

    /// The memory size stays in the configuration when another card is selected, and QEMU
    /// does not start a card that has no such property.
    func testVideoMemoryIsOnlyPassedToCardsThatHaveIt() throws {
        let config = configuration(architecture: .x86_64, target: QEMUTarget_x86_64.q35)
        for card in [QEMUDisplayDevice_x86_64.virtio_vga, .virtio_ramfb] {
            config.displays = [display(card, vgaRamMib: 32)]
            XCTAssertEqual(arguments(config).devices(ofType: card.rawValue).count, 1)
            XCTAssertFalse(arguments(config).strings.contains { $0.contains("vgamem_mb") }, "\(card)")
        }

        config.displays = [display(QEMUDisplayDevice_x86_64.qxl_vga, vgaRamMib: 64), display(QEMUDisplayDevice_x86_64.qxl)]
        XCTAssertEqual(arguments(config).devices(ofType: "qxl-vga"), ["qxl-vga,vgamem_mb=64"])
        XCTAssertEqual(arguments(config).devices(ofType: "qxl"), ["qxl,vgamem_mb=64"])
    }

    func testVoodooIsAddedNextToTheVgaCard() {
        let config = configuration(architecture: .i386, target: QEMUTarget_i386.pc)
        config.displays = [display(QEMUDisplayDevice_i386.cirrus_vga, vgaRamMib: 4), display(QEMUDisplayDevice_i386.voodoo2)]
        XCTAssertEqual(arguments(config).devices(ofType: "cirrus-vga"), ["cirrus-vga,vgamem_mb=4"])
        XCTAssertEqual(arguments(config).devices(ofType: "voodoo2"), ["voodoo2"])
    }

    /// Of the cards that a Power Mac can have, only `VGA` has these switches.
    func testPowerMacPassesItsOptionsOnlyToTheVgaCard() {
        let config = configuration(architecture: .ppc, target: QEMUTarget_ppc.mac99)
        XCTAssertEqual(arguments(config).devices(ofType: "VGA"), ["VGA,edid=on,mac-accel=on"])
        config.displays = [display(QEMUDisplayDevice_ppc.cirrus_vga)]
        XCTAssertEqual(arguments(config).devices(ofType: "cirrus-vga"), ["cirrus-vga"])
    }

    /// QEMU does not load a state into a card that has the pointer when it was saved without.
    func testPowerMacResumesAnOldStateWithoutThePointer() {
        let config = configuration(architecture: .ppc, target: QEMUTarget_ppc.mac99)
        XCTAssertEqual(config.currentMachine, .init(type: "mac99", hasMacPointer: true))
        config.qemu.savedMachine = config.system.unrecordedMachine(isHypervisorUsed: false)
        XCTAssertEqual(arguments(config).devices(ofType: "VGA"), ["VGA,edid=on"])
        XCTAssertEqual(config.currentMachine, .init(type: "mac99"), "a new state is like the old one")
        config.qemu.savedMachine = .init(type: "mac99", hasMacPointer: true)
        XCTAssertEqual(arguments(config).devices(ofType: "VGA"), ["VGA,edid=on,mac-accel=on"])
        config.qemu.savedMachine = nil
        config.displays = [display(QEMUDisplayDevice_ppc.ati_radeon_9700)]
        XCTAssertEqual(config.currentMachine, .init(type: "mac99"))
    }

    func testPowerMacWithRadeon9700() throws {
        let config = configuration(architecture: .ppc, target: QEMUTarget_ppc.mac99)
        config.displays = [display(QEMUDisplayDevice_ppc.ati_radeon_9700, vgaRamMib: 16)]
        let list = arguments(config)
        XCTAssertEqual(list.devices(ofType: "ati-radeon-9700"), ["ati-radeon-9700"])
        XCTAssertEqual(list.values(of: "-bios"), ["openbios-ppc-r300"])
        let machine = QEMUArgumentList.options(try XCTUnwrap(list.values(of: "-machine").first))
        XCTAssertTrue(machine.contains("agp=on"), "\(machine)")
        XCTAssertTrue(machine.contains("core99-nvram=on"), "\(machine)")
        // Mac OS X has no driver for the VirtIO tablet
        XCTAssertEqual(list.devices(ofType: "usb-tablet").count, 1)
        XCTAssertTrue(list.devices(ofType: "virtio-tablet-pci").isEmpty)
    }

    func testPowerMacWithRadeon7000() throws {
        let config = configuration(architecture: .ppc, target: QEMUTarget_ppc.mac99)
        config.displays = [display(QEMUDisplayDevice_ppc.ati_radeon_7000, vgaRamMib: 16)]
        let list = arguments(config)
        XCTAssertEqual(list.devices(ofType: "ati-vga"), ["ati-vga,model=r100,vgamem_mb=32,romfile="])
        XCTAssertEqual(list.values(of: "-bios"), ["openbios-ppc-r100"])
        XCTAssertFalse(try XCTUnwrap(list.values(of: "-machine").first).contains("agp"))
        XCTAssertEqual(list.devices(ofType: "virtio-tablet-pci").count, 1)
    }

    func testRadeonKeepsTheFirmwareOfTheUser() {
        let config = configuration(architecture: .ppc, target: QEMUTarget_ppc.mac99)
        for card in [QEMUDisplayDevice_ppc.ati_radeon_7000, .ati_radeon_9700] {
            config.displays = [display(card)]
            config.drives = [drive(config, interface: .none, type: .bios, imageURL: URL(fileURLWithPath: "/tmp/bios.bin"))]
            XCTAssertEqual(arguments(config).values(of: "-bios"), ["/tmp/bios.bin"], "\(card)")
            config.drives = [drive(config, interface: .none, type: .linuxKernel, imageURL: URL(fileURLWithPath: "/tmp/vmlinux"))]
            XCTAssertEqual(arguments(config).values(of: "-bios").count, 1, "a kernel is started by the firmware")
        }
    }

    func testRadeon9700KeepsAPointerWithoutUsb() {
        let config = configuration(architecture: .ppc, target: QEMUTarget_ppc.mac99)
        config.displays = [display(QEMUDisplayDevice_ppc.ati_radeon_9700)]
        config.input.usbBusSupport = .disabled
        XCTAssertEqual(arguments(config).devices(ofType: "virtio-tablet-pci").count, 1)
    }

    /// Existing Power Macs do not change, or their saved states could not be loaded.
    func testPowerMacWithVgaCardStaysAsItWas() throws {
        let list = arguments(configuration(architecture: .ppc, target: QEMUTarget_ppc.mac99))
        XCTAssertEqual(list.values(of: "-machine"), ["mac99,via=pmu"])
        XCTAssertTrue(list.values(of: "-bios").isEmpty)
        XCTAssertEqual(list.devices(ofType: "virtio-tablet-pci").count, 1)
        XCTAssertTrue(list.devices(ofType: "usb-tablet").isEmpty)
    }

    // MARK: Input

    /// With a PS/2 controller the USB keyboard and mouse would show up as
    /// duplicate input devices in the guest (a7103d3c).
    func testNoUsbHidDevicesWhenPs2ControllerIsUsed_a7103d3c() {
        let config = configuration(architecture: .x86_64, target: QEMUTarget_x86_64.pc)
        config.input.usbBusSupport = .usb2_0
        config.qemu.hasPS2Controller = true
        let args = arguments(config)
        XCTAssertTrue(args.devices(ofType: "usb-kbd").isEmpty)
        XCTAssertTrue(args.devices(ofType: "usb-mouse").isEmpty)
        XCTAssertFalse(args.devices(ofType: "usb-tablet").isEmpty, "the tablet is independent of PS/2")
    }

    func testUsbHidDevicesWithoutPs2Controller() {
        let config = configuration(architecture: .x86_64, target: QEMUTarget_x86_64.pc)
        config.input.usbBusSupport = .usb2_0
        config.qemu.hasPS2Controller = false
        let args = arguments(config)
        XCTAssertEqual(args.devices(ofType: "usb-kbd").count, 1)
        XCTAssertEqual(args.devices(ofType: "usb-mouse").count, 1)
    }

    // MARK: Network

    /// eTSEC, the first PowerPC card in the list, is a sysbus device that only ppce500 can
    /// take; on any other machine QEMU refused to start: "Parameter 'driver' expects a
    /// dynamic sysbus device type for the machine" (#7592).
    func testPseriesDefaultNetworkCardIsVirtio() {
        let targets = QEMUTarget_ppc64.allCases.filter { $0.rawValue.hasPrefix("pseries") }
        XCTAssertFalse(targets.isEmpty)
        for target in targets {
            let args = arguments(configuration(architecture: .ppc64, target: target))
            XCTAssertEqual(args.devices(ofType: "virtio-net-pci").count, 1, target.rawValue)
            XCTAssertTrue(args.devices(ofType: "eTSEC").isEmpty, target.rawValue)
        }
    }

    func testOnlyPpce500DefaultsToEtsec() {
        let targets: [(QEMUArchitecture, any QEMUTarget)] = QEMUTarget_ppc.allCases.map { (.ppc, $0) } + QEMUTarget_ppc64.allCases.map { (.ppc64, $0) }
        for (architecture, target) in targets {
            let args = arguments(configuration(architecture: architecture, target: target))
            let expected = target.rawValue == QEMUTarget_ppc.ppce500.rawValue ? 1 : 0
            XCTAssertEqual(args.devices(ofType: "eTSEC").count, expected, "\(architecture) \(target.rawValue)")
        }
        // 40p has no default card of its own, so it takes the first one left in the list
        let args = arguments(configuration(architecture: .ppc, target: QEMUTarget_ppc._40p))
        XCTAssertEqual(args.devices(ofType: "e1000e").count, 1)
    }

    // MARK: Custom arguments

    /// A quoted word is one argument; quotes inside a word are kept (1cf09506).
    func testQuotedCustomArgumentsAreSplitAndUnquoted_1cf09506() {
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.qemu.additionalArguments = [QEMUArgument("-custom \"My VM\" -device virtio-rng,id=\"rng 0\"")]
        XCTAssertEqual(Array(arguments(config).strings.suffix(4)), ["-custom", "My VM", "-device", "virtio-rng,id=\"rng 0\""])
    }

    func testCustomArgumentsFollowGeneratedOnes() {
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.qemu.additionalArguments = [QEMUArgument("-custom"), QEMUArgument("value")]
        let strings = arguments(config).strings
        XCTAssertEqual(strings.suffix(2), ["-custom", "value"])
        XCTAssertEqual(QEMUArgumentList(config.generatedArguments).strings.count, strings.count - 2)
    }

    // MARK: Sound and network

    /// A new g3beige machine got the first PPC sound card (sb16, an ISA card) and
    /// network card (eTSEC, an e500 SoC device), neither of which QEMU can attach
    /// there, and its built-in screamer was left without an audio backend (#7803).
    func testG3BeigeDefaultsUseBuiltInScreamerAndSungem_7803() throws {
        let config = configuration(architecture: .ppc, target: QEMUTarget_ppc.g3beige)
        XCTAssertEqual(config.sound.map(\.hardware.rawValue), [QEMUSoundDevice_ppc.screamer.rawValue])
        XCTAssertEqual(config.networks.map(\.hardware.rawValue), [QEMUNetworkDevice_ppc.sungem.rawValue])
        let args = arguments(config)
        XCTAssertEqual(args.values(of: "-audio").count, 1, "\(args.strings)")
        XCTAssertTrue(args.devices(ofType: "sb16").isEmpty, "\(args.strings)")
        XCTAssertTrue(args.devices(ofType: "eTSEC").isEmpty, "\(args.strings)")
        XCTAssertEqual(args.devices(ofType: "sungem").count, 1, "\(args.strings)")
    }

    /// The screamer is part of both Power Mac machines, so it needs the same `-audio`
    /// backend when another sound card is selected, or QEMU exits with "no default
    /// audio driver available" (#7803).
    func testPowerMacWithOtherSoundCardStillGetsAudioBackend_7803() throws {
        for target in [QEMUTarget_ppc.mac99, .g3beige] {
            let config = configuration(architecture: .ppc, target: target)
            var sound = try XCTUnwrap(UTMQemuConfigurationSound(forArchitecture: .ppc, target: target))
            sound.hardware = QEMUSoundDevice_ppc.AC97
            config.sound = [sound]
            let args = arguments(config)
            #if os(iOS) || os(visionOS)
            XCTAssertEqual(args.values(of: "-audio"), ["none"], "\(target)")
            #else
            XCTAssertEqual(args.values(of: "-audio"), ["coreaudio"], "\(target)")
            #endif
            XCTAssertEqual(args.devices(ofType: "AC97").count, 1, "\(target)")
        }
    }

    func testPcWithSoundCardHasNoDefaultAudioBackend() {
        let config = configuration(architecture: .x86_64, target: QEMUTarget_x86_64.q35)
        XCTAssertFalse(config.sound.isEmpty)
        XCTAssertTrue(arguments(config).values(of: "-audio").isEmpty)
    }

    // MARK: Sharing

    /// VirtFS sharing must produce the `-fsdev` without any further user action (#5531).
    func testVirtfsShareEmitsFsdevAndDevice() throws {
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.sharing.directoryShareMode = .virtfs
        config.sharing.directoryShareUrl = URL(fileURLWithPath: "/tmp/shared")
        config.sharing.isDirectoryShareReadOnly = true
        let args = arguments(config)
        let fsdev = try XCTUnwrap(args.values(of: "-fsdev").first)
        let options = QEMUArgumentList.options(fsdev)
        XCTAssertEqual(options.first, "local", fsdev)
        XCTAssertTrue(options.contains("path=/tmp/shared") && options.contains("readonly=on"), fsdev)
        let device = try XCTUnwrap(args.devices(ofType: "virtio-9p-pci").first)
        XCTAssertTrue(QEMUArgumentList.options(device).contains("fsdev=virtfs0"), device)
    }

    func testVirtiofsShareEmitsOneDevice() throws {
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.sharing.directoryShareMode = .virtiofs
        config.sharing.directoryShareUrl = URL(fileURLWithPath: "/tmp/shared")
        config.sharing.isDirectoryShareReadOnly = true
        let args = arguments(config)
        let device = try XCTUnwrap(args.devices(ofType: "virtio-fs-pci").first)
        let options = QEMUArgumentList.options(device)
        XCTAssertTrue(options.contains("tag=share") && options.contains("path=/tmp/shared") && options.contains("readonly=on"), device)
        XCTAssertTrue(args.values(of: "-fsdev").isEmpty)
    }

    func testNoFsdevWithoutVirtfs() {
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.sharing.directoryShareMode = .webdav
        config.sharing.directoryShareUrl = URL(fileURLWithPath: "/tmp/shared")
        XCTAssertTrue(arguments(config).values(of: "-fsdev").isEmpty)
    }

    // MARK: Remote session

    /// The app creates the pipes and TLS files of a remote session, so they are in a directory
    /// of their own in its temporary directory: the socket directory can be the helper's
    /// container on macOS, where the app cannot create a file.
    func testRemoteSessionFilesAreInADirectoryTheAppOwns() throws {
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.qemu.spiceServerPort = 4444
        config.qemu.isSpiceServerTlsEnabled = true
        let args = arguments(config)
        func path(of flag: String, containing option: String, key: String) throws -> URL {
            let value = try XCTUnwrap(args.value(of: flag, containing: option), "no \(flag) with \(option)")
            let path = try XCTUnwrap(QEMUArgumentList.options(value).first { $0.hasPrefix(key + "=") }, value)
            return URL(fileURLWithPath: String(path.dropFirst(key.count + 1)))
        }
        let files = [
            try path(of: "-chardev", containing: "id=org.qemu.monitor.qmp", key: "path"),
            try path(of: "-chardev", containing: "id=org.qemu.guest_agent", key: "path"),
            try path(of: "-spice", containing: "tls-port=4444", key: "x509-key-file"),
            try path(of: "-spice", containing: "tls-port=4444", key: "x509-cert-file"),
        ]
        let directory = files[0].deletingLastPathComponent()
        XCTAssertEqual(directory.deletingLastPathComponent().standardizedFileURL.path, FileManager.default.temporaryDirectory.standardizedFileURL.path, "the files are not in a directory in the temporary directory")
        for file in files {
            XCTAssertEqual(file.deletingLastPathComponent().path, directory.path, "\(file.path) is not with the session's other files")
        }
    }

    // MARK: Accelerator

    #if WITH_JIT
    /// Without the JIT entitlement QEMU needs mirror-mapped code (split-wx).
    func testSplitWxFollowsJitEntitlement() throws {
        let config = configuration(architecture: .x86_64, target: QEMUTarget_x86_64.q35)
        config.qemu.hasHypervisor = false
        UTMCapabilities.current = []
        let withoutJit = try XCTUnwrap(arguments(config).values(of: "-accel").first)
        XCTAssertTrue(QEMUArgumentList.options(withoutJit).contains("split-wx=on"), withoutJit)
        UTMCapabilities.current = [.hasJitEntitlements]
        let withJit = try XCTUnwrap(arguments(config).values(of: "-accel").first)
        XCTAssertFalse(QEMUArgumentList.options(withJit).contains("split-wx=on"), withJit)
    }
    #endif

    func testCpuCountIsTakenFromConfiguration() throws {
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.system.cpuCount = 3
        let smp = try XCTUnwrap(arguments(config).values(of: "-smp").first)
        XCTAssertTrue(QEMUArgumentList.options(smp).contains("cpus=3"), smp)
    }

    // MARK: Fast emulation

    private func accelerator(_ config: UTMQemuConfiguration) throws -> [String] {
        QEMUArgumentList.options(try XCTUnwrap(arguments(config).values(of: "-accel").first))
    }

    func testFastEmulationIsOnlyUsedWhereItIsSupported() throws {
        UTMCapabilities.current = [.isAarch64, .hasHypervisorSupport, .hasJitEntitlements, .hasFastEmulation]
        let config = configuration(architecture: .x86_64, target: QEMUTarget_x86_64.q35)
        XCTAssertFalse(try accelerator(config).contains("hybrid=on"), "off by default")
        config.qemu.hasFastEmulation = true
        XCTAssertEqual(try accelerator(config).prefix(2), ["tcg", "hybrid=on"])
        config.system.isForceMulticore = true
        XCTAssertEqual(try accelerator(config).filter { $0.hasPrefix("thread=") }, ["thread=multi"])

        UTMCapabilities.current.remove(.hasFastEmulation)
        XCTAssertFalse(try accelerator(config).contains("hybrid=on"), "the setting can come from another Mac")
        UTMCapabilities.current.insert(.hasFastEmulation)
        let arm = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        arm.qemu.hasFastEmulation = true
        arm.qemu.hasHypervisor = false
        XCTAssertFalse(try accelerator(arm).contains("hybrid=on"))
    }

    #if arch(arm64)
    /// Emulation alone has one CPU by default, as the memory order of x86 is expensive on ARM.
    func testFastEmulationHasMoreCpusByDefault() throws {
        UTMCapabilities.current = [.isAarch64, .hasHypervisorSupport, .hasJitEntitlements, .hasFastEmulation]
        let config = configuration(architecture: .x86_64, target: QEMUTarget_x86_64.q35)
        func cpus() throws -> Int? {
            let options = QEMUArgumentList.options(try XCTUnwrap(arguments(config).values(of: "-smp").first))
            return options.first { $0.hasPrefix("cpus=") }.flatMap { Int($0.dropFirst(5)) }
        }
        config.system.cpuCount = 0
        XCTAssertEqual(try cpus(), 1)
        config.qemu.hasFastEmulation = true
        let count = try XCTUnwrap(cpus())
        XCTAssertTrue((2...4).contains(count), "\(count)")
        // a state is resumed with as many as it was saved with
        let withIt = config.currentMachine
        config.qemu.hasFastEmulation = false
        config.qemu.savedMachine = withIt
        XCTAssertEqual(try cpus(), count)
        config.qemu.savedMachine = nil
        config.qemu.hasFastEmulation = true
        config.system.cpuCount = 7
        XCTAssertEqual(try cpus(), 7, "the user decides")
    }
    #endif

    /// The guest has other CPU features with it, so a state is resumed with what it was saved with.
    func testSavedStateKeepsItsFastEmulation() throws {
        UTMCapabilities.current = [.isAarch64, .hasHypervisorSupport, .hasJitEntitlements, .hasFastEmulation]
        let config = configuration(architecture: .x86_64, target: QEMUTarget_x86_64.q35)
        let withoutIt = config.currentMachine
        XCTAssertNil(withoutIt.hasFastEmulation)
        config.qemu.hasFastEmulation = true
        let withIt = config.currentMachine
        XCTAssertEqual(withIt.hasFastEmulation, true)
        XCTAssertNotEqual(withIt, withoutIt)

        // turned on while the VM was suspended
        for machine in [withoutIt, config.system.unrecordedMachine(isHypervisorUsed: false)] {
            config.qemu.savedMachine = machine
            XCTAssertFalse(try accelerator(config).contains("hybrid=on"), "\(machine)")
            XCTAssertEqual(config.currentMachine, machine, "the next state is like this one")
        }
        // turned off while the VM was suspended
        config.qemu.hasFastEmulation = false
        config.qemu.savedMachine = withIt
        XCTAssertTrue(try accelerator(config).contains("hybrid=on"))
        XCTAssertEqual(config.currentMachine, withIt)
        // the next start from power off
        config.qemu.savedMachine = nil
        XCTAssertFalse(try accelerator(config).contains("hybrid=on"))
    }

    // MARK: Nested virtualization

    private func machine(_ config: UTMQemuConfiguration) throws -> [String] {
        QEMUArgumentList.options(try XCTUnwrap(arguments(config).values(of: "-machine").first))
    }

    private func nestedConfiguration() -> UTMQemuConfiguration {
        UTMCapabilities.current = [.isAarch64, .hasHypervisorSupport, .hasJitEntitlements, .hasNestedVirtualization]
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        config.qemu.hasHypervisor = true
        config.qemu.hasNestedVirtualization = true
        return config
    }

    func testNestedVirtualization() throws {
        let config = nestedConfiguration()
        config.qemu.hasTSO = true
        XCTAssertTrue(try machine(config).contains("virtualization=on"))
        XCTAssertTrue(try machine(config).contains("gic-version=3"))
        XCTAssertEqual(try accelerator(config).prefix(2), ["hvf", "kernel-irqchip=on"])
        XCTAssertFalse(try accelerator(config).contains("tso=on"))
        config.qemu.hasNestedVirtualization = false
        XCTAssertFalse(try machine(config).contains { $0.hasPrefix("virtualization=") }, "off by default")
        XCTAssertFalse(try accelerator(config).contains { $0.hasPrefix("kernel-irqchip=") })
    }

    func testNestedVirtualizationIsOnlyUsedWhereItIsSupported() throws {
        let config = nestedConfiguration()
        UTMCapabilities.current.remove(.hasNestedVirtualization)
        XCTAssertFalse(try machine(config).contains("virtualization=on"), "the setting can come from another Mac")
        UTMCapabilities.current.insert(.hasNestedVirtualization)
        config.qemu.hasHypervisor = false
        XCTAssertNil(config.currentMachine.hasNestedVirtualization, "emulation has it anyway")
    }

    func testMachinePropertiesOfTheUserDecideAboutNestedVirtualization() throws {
        let config = nestedConfiguration()
        config.qemu.machinePropertyOverride = "virtualization=off"
        XCTAssertNil(config.currentMachine.hasNestedVirtualization)
        XCTAssertFalse(try machine(config).contains("virtualization=on"))
        config.qemu.hasNestedVirtualization = false
        config.qemu.machinePropertyOverride = "virtualization=on"
        config.displays = [display(QEMUDisplayDevice_aarch64.virtio_ramfb_gl)]
        XCTAssertEqual(config.currentMachine.hasNestedVirtualization, true)
        XCTAssertEqual(try machine(config).filter { $0.hasPrefix("virtualization=") }, ["virtualization=on"])
        XCTAssertFalse(arguments(config).strings.contains { $0.contains("hostmem=") })
    }

    /// The usual firmware hangs there.
    func testNestedVirtualizationHasItsOwnFirmware() throws {
        stageFirmware("edk2-aarch64-code.fd")
        stageFirmware("edk2-aarch64-el2-code.fd")
        let config = nestedConfiguration()
        XCTAssertTrue(try XCTUnwrap(pflashDrives(config).first).contains("/edk2-aarch64-el2-code.fd"))
        config.qemu.hasNestedVirtualization = false
        XCTAssertTrue(try XCTUnwrap(pflashDrives(config).first).contains("/edk2-aarch64-code.fd"))
        config.qemu.machinePropertyOverride = "virtualization=on"
        XCTAssertTrue(try XCTUnwrap(pflashDrives(config).first).contains("/edk2-aarch64-el2-code.fd"))
        config.qemu.hasHypervisor = false
        XCTAssertTrue(try XCTUnwrap(pflashDrives(config).first).contains("/edk2-aarch64-code.fd"), "emulation has the timer")
    }

    /// Mapping memory while the guest runs costs too much.
    func testNestedVirtualizationSharesNoHostMemory() throws {
        setDefaults(["QEMURendererBackend": 0, "QEMUVulkanDriver": 0, "QEMUDirectXDriver": 0])
        let config = nestedConfiguration()
        config.displays = [display(QEMUDisplayDevice_aarch64.virtio_ramfb_gl)]
        var card = QEMUArgumentList.options(try XCTUnwrap(arguments(config).devices(ofType: "virtio-ramfb-gl").first))
        for option in ["hostmem=8G", "blob=true", "venus=true", "neptune=true"] {
            XCTAssertFalse(card.contains(option), option)
        }
        config.qemu.hasNestedVirtualization = false
        card = QEMUArgumentList.options(try XCTUnwrap(arguments(config).devices(ofType: "virtio-ramfb-gl").first))
        XCTAssertTrue(card.contains("hostmem=8G"))
    }

    func testSavedStateKeepsItsNestedVirtualization() throws {
        let config = nestedConfiguration()
        let withIt = config.currentMachine
        XCTAssertEqual(withIt.hasNestedVirtualization, true)
        config.qemu.hasNestedVirtualization = false
        let withoutIt = config.currentMachine
        XCTAssertNotEqual(withIt, withoutIt)
        config.qemu.savedMachine = withIt
        XCTAssertTrue(try machine(config).contains("virtualization=on"))
        XCTAssertTrue(try accelerator(config).contains("kernel-irqchip=on"))
        config.qemu.hasNestedVirtualization = true
        for machine in [withoutIt, config.system.unrecordedMachine(isHypervisorUsed: true)] {
            config.qemu.savedMachine = machine
            XCTAssertFalse(try self.machine(config).contains("virtualization=on"), "\(machine)")
        }
    }

    // MARK: UEFI

    private func stageFirmware(_ name: String) {
        FileManager.default.createFile(atPath: resources.appendingPathComponent(name).path, contents: Data())
    }

    private func pflashDrives(_ config: UTMQemuConfiguration) -> [String] {
        arguments(config).values(of: "-drive").filter { $0.hasPrefix("if=pflash") }
    }

    /// The firmware pflash drives appear only when the firmware image exists in
    /// the resource directory.
    func testUefiFirmwareDrivesFollowAvailableImage() throws {
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        XCTAssertTrue(config.qemu.hasUefiBoot, "virt defaults to UEFI")
        XCTAssertTrue(pflashDrives(config).isEmpty, "no firmware image staged yet")

        stageFirmware("edk2-aarch64-code.fd")
        let pflash = pflashDrives(config)
        guard pflash.count == 2 else {
            return XCTFail("expected code and vars drives, got \(pflash)")
        }
        let code = QEMUArgumentList.options(pflash[0])
        XCTAssertTrue(code.contains("unit=0") && code.contains("readonly=on"), pflash[0])
        XCTAssertTrue(code.contains("file.filename=\(resources.appendingPathComponent("edk2-aarch64-code.fd").path)"), pflash[0])
        XCTAssertTrue(QEMUArgumentList.options(pflash[1]).contains("unit=1"), pflash[1])

        config.qemu.hasUefiBoot = false
        XCTAssertTrue(pflashDrives(config).isEmpty)
    }

    /// A user-supplied BIOS or kernel replaces the bundled firmware.
    func testCustomBiosSuppressesUefiFirmware() throws {
        stageFirmware("edk2-aarch64-code.fd")
        let config = configuration(architecture: .aarch64, target: QEMUTarget_aarch64.virt)
        XCTAssertEqual(pflashDrives(config).count, 2, "firmware is used without a custom BIOS")
        config.drives = [drive(config, interface: .none, type: .bios, imageURL: URL(fileURLWithPath: "/tmp/bios.bin"))]
        XCTAssertTrue(config.hasCustomBios)
        XCTAssertTrue(pflashDrives(config).isEmpty)
    }

    // MARK: Power Mac G5

    private func powerMacG5() -> UTMQemuConfiguration {
        configuration(architecture: .ppc64, target: QEMUTarget_ppc64.powermac7_3)
    }

    func testPowerMacG5HasNothingOfTheOlderPowerMacs() throws {
        let list = arguments(powerMacG5())
        let machine = QEMUArgumentList.options(try XCTUnwrap(list.values(of: "-machine").first))
        XCTAssertEqual(machine.first, "powermac7_3")
        XCTAssertFalse(machine.contains { $0.hasPrefix("via=") || $0.hasPrefix("agp=") }, "\(machine)")
        XCTAssertTrue(list.values(of: "-bios").isEmpty, "the machine finds its firmware itself")
        XCTAssertTrue(list.values(of: "-prom-env").isEmpty)
        XCTAssertTrue(list.values(of: "-cpu").isEmpty, "the default is right")
        XCTAssertTrue(list.devices(ofType: "loader").isEmpty)
        XCTAssertFalse(list.values(of: "-device").contains { $0.contains("virt") }, "\(list.values(of: "-device"))")
        XCTAssertEqual(list.devices(ofType: "VGA"), ["VGA"])
    }

    func testPowerMacG5WithRadeon9700() throws {
        let config = powerMacG5()
        config.displays = [display(QEMUDisplayDevice_ppc64.ati_radeon_9700)]
        let list = arguments(config)
        XCTAssertEqual(list.devices(ofType: "ati-radeon-9700"), ["ati-radeon-9700"])
        XCTAssertFalse(try XCTUnwrap(list.values(of: "-machine").first).contains("agp"))
        XCTAssertTrue(list.values(of: "-bios").isEmpty)
    }

    /// Two hard disks go to the SATA ports, all else to the one other bus.
    func testPowerMacG5Drives() {
        let config = powerMacG5()
        config.drives = [drive(config, interface: .ide, type: .cd), drive(config, interface: .ide), drive(config, interface: .ide), drive(config, interface: .ide)]
        let list = arguments(config)
        let disks = list.devices(ofType: "ide-hd").map(QEMUArgumentList.options)
        XCTAssertEqual(disks.map { $0[1] }, ["bus=sata.0", "bus=sata.1", "bus=ide.0"])
        XCTAssertTrue(disks[2].contains("unit=1"), "\(disks[2])")
        XCTAssertFalse(disks[0].contains { $0.hasPrefix("unit=") }, "\(disks[0])")
        let cds = list.devices(ofType: "ide-cd").map(QEMUArgumentList.options)
        XCTAssertEqual(cds.first.map { Array($0[1...2]) }, ["bus=ide.0", "unit=0"])
    }

    /// The machine has a keyboard and a mouse; the first network card is the one on the board.
    func testPowerMacG5BuiltInDevices() throws {
        let config = powerMacG5()
        config.networks.append(try XCTUnwrap(UTMQemuConfigurationNetwork(forArchitecture: .ppc64, target: QEMUTarget_ppc64.powermac7_3)))
        let list = arguments(config)
        XCTAssertTrue(list.strings.contains("-usb"))
        XCTAssertEqual(list.devices(ofType: "usb-tablet").count, 1)
        XCTAssertTrue(list.devices(ofType: "usb-mouse").isEmpty)
        XCTAssertTrue(list.devices(ofType: "usb-kbd").isEmpty)
        let nic = QEMUArgumentList.options(try XCTUnwrap(list.values(of: "-net").first))
        XCTAssertEqual(list.values(of: "-net").count, 1)
        XCTAssertTrue(nic.contains("model=sungem") && nic.contains("netdev=net0"), "\(nic)")
        XCTAssertEqual(list.devices(ofType: "sungem").count, 1)

        config.input.usbBusSupport = .disabled
        XCTAssertEqual(arguments(config).strings.filter { $0 == "-usb" }.count, 1, "there is no other keyboard")
        XCTAssertEqual(arguments(config).devices(ofType: "usb-tablet").count, 1)
    }

    func testPowerMacG5Sound() throws {
        let config = powerMacG5()
        XCTAssertEqual(config.sound.map(\.hardware.rawValue), [QEMUSoundDevice_ppc64.powermac_g5_sound.rawValue])
        var list = arguments(config)
        #if os(macOS)
        XCTAssertTrue(try XCTUnwrap(list.values(of: "-machine").first).contains("audiodev=audio1"))
        XCTAssertTrue(list.values(of: "-audiodev").contains("coreaudio,id=audio1"))
        #else
        XCTAssertTrue(try XCTUnwrap(list.values(of: "-machine").first).contains("audiodev=audio0"))
        #endif
        XCTAssertFalse(list.values(of: "-device").contains { $0.hasPrefix("powermac") })
        config.sound = []
        list = arguments(config)
        XCTAssertFalse(try XCTUnwrap(list.values(of: "-machine").first).contains("audiodev"))
        XCTAssertEqual(list.values(of: "-audio"), ["none"])
    }

    func testPowerMacG5CpuCount() throws {
        let config = powerMacG5()
        for (count, expected) in [(0, 2), (1, 1), (4, 4), (8, 4)] {
            config.system.cpuCount = count
            XCTAssertTrue(try smpOptions(config).contains("cpus=\(expected)"), "\(count)")
        }
    }

    func testPowerMacG5Nvram() throws {
        let config = powerMacG5()
        config.drives = [drive(config, interface: .ide)]
        config.qemu.macNvramURL = URL(fileURLWithPath: "/tmp/mac_nvram.qcow2")
        for isUseFileLock in [true, false] {
            setDefaults(["UseFileLock": isUseFileLock])
            let drives = arguments(config).values(of: "-drive").map(QEMUArgumentList.options)
            let nvram = try XCTUnwrap(drives.last, "after the disk, which is to hold a saved state")
            XCTAssertEqual(Array(nvram.prefix(3)), ["if=mtd", "format=qcow2", "file.filename=/tmp/mac_nvram.qcow2"])
            XCTAssertEqual(nvram.contains("file.locking=off"), !isUseFileLock)
        }
        config.drives.append(drive(config, interface: .mtd))
        XCTAssertEqual(arguments(config).values(of: "-drive").filter { $0.contains("mac_nvram") }, [], "the user has another one")
        config.qemu.isDisposable = true
        XCTAssertTrue(arguments(config).strings.contains("-snapshot"), "nothing is written in a disposable run")
        let other = configuration(architecture: .ppc64, target: QEMUTarget_ppc64.mac99)
        XCTAssertFalse(arguments(other).values(of: "-drive").contains { $0.contains("if=mtd") })
    }

    // MARK: PowerPC CPU count

    /// The PowerPC boards that QEMU limits to one CPU, under both PowerPC architectures.
    private let singleCpuPowerPCTargets: [(QEMUArchitecture, any QEMUTarget)] = [
        QEMUTarget_ppc._40p, .amigaone, .bamboo, .g3beige, .mac99, .none, .pegasos2, .sam460ex, .virtex_ml507,
    ].map { (.ppc, $0) } + [
        QEMUTarget_ppc64._40p, .amigaone, .bamboo, .g3beige, .mac99, .pegasos2, .sam460ex, .virtex_ml507,
    ].map { (.ppc64, $0) }

    private func smpOptions(_ config: UTMQemuConfiguration, file: StaticString = #filePath, line: UInt = #line) throws -> [String] {
        let smp = try XCTUnwrap(arguments(config).values(of: "-smp").first, file: file, line: line)
        return QEMUArgumentList.options(smp)
    }

    /// With the core count left at its default, a single-CPU board such as g3beige (the
    /// default PowerPC machine) or mac99 must not get the host's core count, which QEMU
    /// refuses to start (#6025, #2487).
    func testSingleCpuPowerPCBoardsDefaultToOneCpu_6025() throws {
        for (architecture, target) in singleCpuPowerPCTargets {
            let config = configuration(architecture: architecture, target: target)
            config.system.cpuCount = 0
            let smp = try smpOptions(config)
            XCTAssertEqual(smp.filter { $0.hasPrefix("cpus=") || $0.hasPrefix("cores=") || $0.hasPrefix("threads=") },
                           ["cpus=1", "cores=1", "threads=1"], "\(architecture) \(target.rawValue)")
        }
    }

    /// A core count set on a single-CPU board is limited to its one CPU, as on sam460ex.
    func testSingleCpuPowerPCBoardsLimitConfiguredCpuCount() throws {
        for (architecture, target) in singleCpuPowerPCTargets {
            let config = configuration(architecture: architecture, target: target)
            config.system.cpuCount = 4
            XCTAssertTrue(try smpOptions(config).contains("cpus=1"), "\(architecture) \(target.rawValue)")
        }
    }

    /// The PowerPC boards that take more than one CPU keep a configured core count.
    func testSmpPowerPCBoardsKeepConfiguredCpuCount() throws {
        let targets: [(QEMUArchitecture, any QEMUTarget)] = [
            (.ppc, QEMUTarget_ppc.ppce500), (.ppc, QEMUTarget_ppc.mpc8544ds),
            (.ppc64, QEMUTarget_ppc64.pseries), (.ppc64, QEMUTarget_ppc64.powernv),
        ]
        for (architecture, target) in targets {
            let config = configuration(architecture: architecture, target: target)
            config.system.cpuCount = 4
            XCTAssertTrue(try smpOptions(config).contains("cpus=4"), "\(architecture) \(target.rawValue)")
        }
    }

    /// mpc8544ds takes 15 CPUs and ppce500 32: more, from the user or a large host, is
    /// limited to that, with a topology QEMU accepts.
    func testSmpPowerPCBoardsLimitCpuCountToTheirMaximum() throws {
        let targets: [(any QEMUTarget, Int)] = [(QEMUTarget_ppc.mpc8544ds, 15), (QEMUTarget_ppc.ppce500, 32)]
        for (target, maxCpuCount) in targets {
            let config = configuration(architecture: .ppc, target: target)
            config.system.cpuCount = 64
            let smp = try smpOptions(config)
            XCTAssertEqual(smp.filter { $0.hasPrefix("cpus=") || $0.hasPrefix("cores=") || $0.hasPrefix("threads=") },
                           ["cpus=\(maxCpuCount)", "cores=\(maxCpuCount)", "threads=1"], target.rawValue)
            config.system.cpuCount = 0
            let cpus = try XCTUnwrap(try smpOptions(config).first { $0.hasPrefix("cpus=") }.flatMap { Int($0.dropFirst(5)) })
            XCTAssertTrue((1...maxCpuCount).contains(cpus), "\(target.rawValue): cpus=\(cpus)")
        }
    }

    // MARK: PowerPC sam460ex

    /// The defaults for sam460ex as the wizard leaves them for a custom machine: the
    /// core count left at its default, a CD drive and a disk drive.
    private func sam460exConfiguration() -> UTMQemuConfiguration {
        let config = configuration(architecture: .ppc, target: QEMUTarget_ppc.sam460ex)
        config.system.cpuCount = 0
        let interface = UTMQemuConfigurationDrive.defaultInterface(forArchitecture: .ppc, target: QEMUTarget_ppc.sam460ex, imageType: .disk)
        config.drives = [drive(config, interface: interface, type: .cd, imageURL: nil), drive(config, interface: interface)]
        return config
    }

    /// sam460ex supports one CPU, so the default core count must not follow the host (#7603).
    func testSam460exDefaultsToOneCpu_7603() throws {
        let config = sam460exConfiguration()
        let smp = try XCTUnwrap(arguments(config).values(of: "-smp").first)
        XCTAssertTrue(QEMUArgumentList.options(smp).contains("cpus=1"), smp)
    }

    /// A core count set on a sam460ex VM (by hand, or kept from another machine) is
    /// still limited to the board's one CPU.
    func testSam460exLimitsConfiguredCpuCount() throws {
        let config = sam460exConfiguration()
        config.system.cpuCount = 4
        let smp = try XCTUnwrap(arguments(config).values(of: "-smp").first)
        XCTAssertTrue(QEMUArgumentList.options(smp).contains("cpus=1"), smp)
    }

    /// Every two IDE drives get another SiI3112, whose buses continue the numbering, and the
    /// controllers come before the other PCI devices as on the board.
    func testSam460exMoreThanTwoIdeDrivesGetASecondController() throws {
        let config = sam460exConfiguration()
        config.drives += [drive(config, interface: .ide)]
        let args = arguments(config)
        XCTAssertEqual(args.devices(ofType: "sii3112").count, 2, "\(args.strings)")
        let buses = args.devices(ofType: "ide-hd").map { QEMUArgumentList.options($0).filter { $0.hasPrefix("bus=") } }
        XCTAssertEqual(buses, [["bus=ide.1"], ["bus=ide.2"]])
        let strings = args.strings
        let controller = try XCTUnwrap(strings.firstIndex(of: "sii3112"))
        let nic = try XCTUnwrap(strings.firstIndex { $0.hasPrefix("rtl8139") })
        XCTAssertLessThan(controller, nic, "the controller must take the first PCI slot")
    }

    /// With -nodefaults the board leaves out its SiI3112 SATA controller, which has two
    /// buses of one unit each, so IDE drives need it added explicitly (#7603).
    func testSam460exIdeDrivesGetSii3112Controller_7603() throws {
        let config = sam460exConfiguration()
        XCTAssertEqual(config.drives.map(\.interface), [.ide, .ide])
        let args = arguments(config)
        XCTAssertEqual(args.devices(ofType: "sii3112").count, 1, "\(args.strings)")
        let cd = QEMUArgumentList.options(try XCTUnwrap(args.devices(ofType: "ide-cd").first))
        let hd = QEMUArgumentList.options(try XCTUnwrap(args.devices(ofType: "ide-hd").first))
        XCTAssertTrue(cd.contains("bus=ide.0") && !cd.contains { $0.hasPrefix("unit=") }, "\(cd)")
        XCTAssertTrue(hd.contains("bus=ide.1") && !hd.contains { $0.hasPrefix("unit=") }, "\(hd)")
        let strings = args.strings
        let controller = try XCTUnwrap(strings.firstIndex(of: "sii3112"))
        let firstIde = try XCTUnwrap(strings.firstIndex { $0.hasPrefix("ide-") })
        XCTAssertLessThan(controller, firstIde, "the controller must exist before its drives")
    }

    /// No SiI3112 when no drive is on IDE.
    func testSam460exNoSii3112WithoutIdeDrives() {
        let config = configuration(architecture: .ppc, target: QEMUTarget_ppc.sam460ex)
        config.drives = [drive(config, interface: .usb)]
        XCTAssertTrue(arguments(config).devices(ofType: "sii3112").isEmpty)
    }

    /// The board's firmware needs its UART, which QEMU maps only when it has a backend,
    /// so a VM without a serial port gets a null one (#7603).
    func testSam460exGetsNullSerialWithoutSerialPort_7603() {
        let config = sam460exConfiguration()
        XCTAssertTrue(config.serials.isEmpty)
        XCTAssertEqual(arguments(config).values(of: "-serial"), ["null"])
        var serial = UTMQemuConfigurationSerial()
        serial.mode = .builtin
        serial.target = .autoDevice
        config.serials = [serial]
        XCTAssertEqual(arguments(config).values(of: "-serial"), ["chardev:term0"])
    }

    /// The fallback network card (eTSEC) is a sysbus device sam460ex does not accept and the
    /// fallback sound card (sb16) needs an ISA bus it does not have; both must be PCI (#7603).
    func testSam460exDefaultNetworkAndSoundArePci_7603() throws {
        let config = sam460exConfiguration()
        XCTAssertEqual(config.networks.first?.hardware.rawValue, QEMUNetworkDevice_ppc.rtl8139.rawValue)
        XCTAssertEqual(config.sound.first?.hardware.rawValue, QEMUSoundDevice_ppc.ES1370.rawValue)
        let args = arguments(config)
        XCTAssertEqual(args.devices(ofType: "rtl8139").count, 1, "\(args.strings)")
        XCTAssertEqual(args.devices(ofType: "ES1370").count, 1, "\(args.strings)")
    }
}
