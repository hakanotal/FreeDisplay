#!/usr/bin/env swift
// Prints what macOS reports for every connected display: identity, the full mode list
// (sizes, refresh rates, mode IDs) and, on Apple Silicon, the framebuffer and DDC nodes in
// the IORegistry. Run it once per connection (direct cable, adapter, dock) and compare.
//
//   swift scripts/display-diagnostics.swift          # modes and IORegistry
//   swift scripts/display-diagnostics.swift --ddc    # also read brightness over DDC (read only)
//
// Quit FreeDisplay first when using --ddc, so the two don't talk to the monitor at once.

import AppKit
import CoreGraphics
import Foundation
import IOKit

let wantsDDC = CommandLine.arguments.contains("--ddc")

func hex(_ value: UInt32) -> String { String(format: "0x%04x", value) }

func uuidString(_ id: CGDirectDisplayID) -> String {
    guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
          let string = CFUUIDCreateString(nil, uuid) else { return "?" }
    return string as String
}

// MARK: - CoreGraphics

var count: UInt32 = 0
CGGetOnlineDisplayList(0, nil, &count)
var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
CGGetOnlineDisplayList(count, &ids, &count)

print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
for id in ids.prefix(Int(count)) {
    let name = NSScreen.screens.first {
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
    }?.localizedName ?? "?"
    print("\n=== Display \(id): \(name)")
    print("builtin=\(CGDisplayIsBuiltin(id) != 0) main=\(CGDisplayIsMain(id) != 0) "
        + "mirrorOf=\(CGDisplayMirrorsDisplay(id)) online=\(CGDisplayIsOnline(id) != 0)")
    print("vendor=\(hex(CGDisplayVendorNumber(id))) model=\(hex(CGDisplayModelNumber(id))) "
        + "serial=\(hex(CGDisplaySerialNumber(id))) uuid=\(uuidString(id))")

    let current = CGDisplayCopyDisplayMode(id)
    if let current {
        print(String(format: "current: %dx%d (pixels %dx%d) %.3f Hz id=%d",
                     current.width, current.height, current.pixelWidth, current.pixelHeight,
                     current.refreshRate, current.ioDisplayModeID))
    }

    let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
    let modes = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode]) ?? []
    print("modes (\(modes.count)):")
    print("      id  logical      pixels       refresh   gui  flags")
    for mode in modes.sorted(by: {
        ($0.pixelWidth, $0.pixelHeight, $0.width, $0.refreshRate) > ($1.pixelWidth, $1.pixelHeight, $1.width, $1.refreshRate)
    }) {
        let mark = mode.ioDisplayModeID == current?.ioDisplayModeID ? "*" : " "
        print(String(format: "%@ %6d  %-11@  %-11@  %8.3f  %@  0x%08x",
                     mark, mode.ioDisplayModeID,
                     "\(mode.width)x\(mode.height)" as NSString,
                     "\(mode.pixelWidth)x\(mode.pixelHeight)" as NSString,
                     mode.refreshRate,
                     (mode.isUsableForDesktopGUI() ? "yes" : "no ") as NSString,
                     mode.ioFlags))
    }
}

// MARK: - IORegistry (Apple Silicon)

func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
}

func entryName(_ entry: io_registry_entry_t) -> String {
    var buffer = [CChar](repeating: 0, count: 128)
    guard IORegistryEntryGetName(entry, &buffer) == KERN_SUCCESS else { return "?" }
    return String(cString: buffer)
}

func parentName(_ entry: io_registry_entry_t) -> String {
    var parent: io_registry_entry_t = 0
    guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { return "?" }
    defer { IOObjectRelease(parent) }
    return entryName(parent)
}

func forEachService(_ className: String, _ body: (io_service_t) -> Void) {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { return }
    defer { IOObjectRelease(iterator) }
    var service = IOIteratorNext(iterator)
    while service != 0 {
        body(service)
        IOObjectRelease(service)
        service = IOIteratorNext(iterator)
    }
}

/// Top-level properties whose names hint at the link (adapter, lanes, rates, encoding).
func linkProperties(_ entry: io_registry_entry_t) -> [String] {
    var dict: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(entry, &dict, kCFAllocatorDefault, 0) == KERN_SUCCESS,
          let properties = dict?.takeRetainedValue() as? [String: Any] else { return [] }
    let pattern = try! NSRegularExpression(pattern: "transport|link|(^|[^p])lanes?$|hdmi|dpcd|bpc|dsc|pcon|branch|encoding|frl|dptiming",
                                           options: .caseInsensitive)
    return properties.keys.sorted().compactMap { key in
        guard pattern.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)) != nil else { return nil }
        let value = String(describing: properties[key]!).replacingOccurrences(of: "\n", with: " ")
        return "  \(key) = \(value.prefix(300))"
    }
}

/// The timings the framebuffer accepted for this link, with color depths and encodings.
func printTimings(_ elements: [[String: Any]]) {
    guard !elements.isEmpty else { return }
    print("  timings (\(elements.count)):")
    for element in elements {
        let h = element["HorizontalAttributes"] as? [String: Any] ?? [:]
        let v = element["VerticalAttributes"] as? [String: Any] ?? [:]
        let width = (h["Active"] as? NSNumber)?.intValue ?? 0
        let height = (v["Active"] as? NSNumber)?.intValue ?? 0
        let rate = ((v["PreciseSyncRate"] ?? v["SyncRate"]) as? NSNumber).map { $0.doubleValue / 65536 } ?? 0
        let colors = (element["ColorModes"] as? [[String: Any]] ?? []).map { mode in
            let depth = (mode["Depth"] as? NSNumber)?.intValue ?? 0
            let encoding = (mode["PixelEncoding"] as? NSNumber)?.intValue ?? -1
            let dsc = (mode["SupportsDSC"] as? NSNumber)?.intValue ?? 0
            return "\(depth)bit/enc\(encoding)\(dsc != 0 ? "/dsc" : "")"
        }
        var notes: [String] = []
        if element["IsPreferred"] as? Bool == true { notes.append("preferred") }
        if element["IsInterlaced"] as? Bool == true { notes.append("interlaced") }
        if let vrr = (element["MaximumVariableRefreshRate"] as? NSNumber)?.intValue, vrr > 0 { notes.append("vrr<=\(vrr)") }
        if let dscIDs = element["DSCRequiredColorElementIDs"] as? [Any], !dscIDs.isEmpty { notes.append("needsDSC") }
        print(String(format: "    %5dx%-5d %8.3f Hz  %@ %@", width, height, rate,
                     colors.joined(separator: ",") as NSString, notes.joined(separator: " ") as NSString))
    }
}

#if arch(arm64)
print("\n=== IORegistry: external framebuffers")
for className in ["IOMobileFramebufferShim", "AppleCLCD2"] {
    forEachService(className) { service in
        if let external = property(service, "external") as? Bool, !external { return }
        print("\(className) under \(parentName(service))")
        if let attributes = property(service, "DisplayAttributes") as? [String: Any],
           let product = attributes["ProductAttributes"] as? [String: Any] {
            for key in product.keys.sorted() { print("  ProductAttributes.\(key) = \(product[key]!)") }
        }
        linkProperties(service).forEach { print($0) }
        printTimings(property(service, "TimingElements") as? [[String: Any]] ?? [])
    }
}

print("\n=== IORegistry: DCPAVServiceProxy (DDC path)")
forEachService("DCPAVServiceProxy") { service in
    let location = property(service, "Location") as? String ?? "?"
    print("DCPAVServiceProxy under \(parentName(service)) location=\(location)")
    linkProperties(service).forEach { print($0) }
}

if wantsDDC {
    typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
    guard let createSym = dlsym(handle, "IOAVServiceCreateWithService"),
          let readSym = dlsym(handle, "IOAVServiceReadI2C"),
          let writeSym = dlsym(handle, "IOAVServiceWriteI2C") else {
        print("IOAVService symbols not found"); exit(1)
    }
    let create = unsafeBitCast(createSym, to: Create.self)
    let readI2C = unsafeBitCast(readSym, to: Transfer.self)
    let writeI2C = unsafeBitCast(writeSym, to: Transfer.self)

    print("\n=== DDC read of VCP 0x10 (brightness), read only")
    forEachService("DCPAVServiceProxy") { service in
        guard (property(service, "Location") as? String ?? "External") == "External" else { return }
        let label = parentName(service)
        guard let av = create(kCFAllocatorDefault, service)?.takeRetainedValue() else {
            print("\(label): could not open IOAVService"); return
        }
        for attempt in 1...3 {
            let payload: [UInt8] = [0x82, 0x01, 0x10]
            var request = payload + [payload.reduce(UInt8(0x6E ^ 0x51), ^)]
            let sent = writeI2C(av, 0x37, 0x51, &request, UInt32(request.count))
            usleep(40_000)
            var reply = [UInt8](repeating: 0, count: 12)
            let got = readI2C(av, 0x37, 0x51, &reply, UInt32(reply.count))
            var checksum: UInt8 = 0x50
            for byte in reply[0..<10] { checksum ^= byte }
            let valid = reply[0] == 0x6E && reply[2] == 0x02 && reply[3] == 0 && reply[4] == 0x10 && checksum == reply[10]
            let bytes = reply.map { String(format: "%02X", $0) }.joined(separator: " ")
            print("\(label) attempt \(attempt): write=\(sent) read=\(got) valid=\(valid) reply=\(bytes)")
            if valid {
                let maximum = Int(reply[6]) << 8 | Int(reply[7]), value = Int(reply[8]) << 8 | Int(reply[9])
                print("\(label): brightness \(value) / \(maximum)")
                break
            }
            usleep(60_000)
        }
    }
}
#endif
