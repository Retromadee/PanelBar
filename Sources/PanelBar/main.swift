// PanelBar: a customizable control panel in the menu bar, for macOS Ventura, Sonoma and Sequoia.
// https://github.com/Retromadee/PanelBar  (MIT License)
// Controls are only read while the panel is open. The one background task is a daily update check.
import Cocoa
import AudioToolbox
import Carbon.HIToolbox
import CoreAudio
import CoreWLAN
import IOKit.ps
import IOKit.pwr_mgt
import Security
import ServiceManagement
import SwiftUI

// MARK: - Model

enum Size: String, Codable, CaseIterable { case small, medium, large }

enum Kind: String, Codable, CaseIterable {
    case wifi, bluetooth, darkMode, nightShift, keepAwake, lowPower, battery, output
    case brightness, volume, screenshot, lock, displaySleep, shortcut, app

    var title: String {
        switch self {
        case .wifi: return "Wi-Fi"
        case .bluetooth: return "Bluetooth"
        case .darkMode: return "Dark Mode"
        case .nightShift: return "Night Shift"
        case .keepAwake: return "Keep Awake"
        case .lowPower: return "Low Power"
        case .battery: return "Battery"
        case .output: return "Sound Output"
        case .brightness: return "Display"
        case .volume: return "Sound"
        case .screenshot: return "Screenshot"
        case .lock: return "Lock Screen"
        case .displaySleep: return "Display Off"
        case .shortcut: return "Shortcut"
        case .app: return "App"
        }
    }
    var symbol: String {
        switch self {
        case .wifi: return "wifi"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .darkMode: return "circle.lefthalf.filled"
        case .nightShift: return "sunset.fill"
        case .keepAwake: return "cup.and.saucer.fill"
        case .lowPower: return "bolt.fill"
        case .battery: return "battery.75"
        case .output: return "hifispeaker.fill"
        case .brightness: return "sun.max.fill"
        case .volume: return "speaker.wave.2.fill"
        case .screenshot: return "camera.viewfinder"
        case .lock: return "lock.fill"
        case .displaySleep: return "moon.zzz.fill"
        case .shortcut: return "square.stack.3d.up.fill"
        case .app: return "app.fill"
        }
    }
    var isSlider: Bool { self == .brightness || self == .volume }
    var sizes: [Size] { isSlider ? [.medium, .large] : Size.allCases }
    /// Controls that come from the gallery once; shortcuts and apps can be added many times.
    var isSingle: Bool { self != .shortcut && self != .app }
}

struct Tile: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: Kind
    var size: Size
    var value: String? = nil   // shortcut name or app path

    var span: (w: Int, h: Int) {
        if kind.isSlider { return size == .large ? (4, 1) : (2, 1) }
        switch size {
        case .small: return (1, 1)
        case .medium: return (2, 1)
        case .large: return (2, 2)
        }
    }
    var title: String {
        guard let value else { return kind.title }
        return kind == .app ? (value as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "") : value
    }
}

enum Grid {
    static let columns = 4, maxRows = 8          // 32 spots
    static let cell: CGFloat = 66, gap: CGFloat = 10
    static let width = CGFloat(columns) * cell + CGFloat(columns - 1) * gap

    /// Puts each tile in the first free spot, in order.
    static func place(_ tiles: [Tile]) -> (frames: [UUID: CGRect], rows: Int) {
        var used = Set<Int>(), frames: [UUID: CGRect] = [:], rows = 0
        for t in tiles {
            let (w, h) = t.span
            var row = 0
            search: while true {
                for col in 0...(columns - w) {
                    let spots = (0..<h).flatMap { r in (0..<w).map { (row + r) * columns + col + $0 } }
                    if used.isDisjoint(with: spots) {
                        used.formUnion(spots)
                        frames[t.id] = CGRect(x: CGFloat(col) * (cell + gap), y: CGFloat(row) * (cell + gap),
                                              width: length(w), height: length(h))
                        rows = max(rows, row + h)
                        break search
                    }
                }
                row += 1
            }
        }
        return (frames, rows)
    }
    static func length(_ n: Int) -> CGFloat { CGFloat(n) * cell + CGFloat(max(0, n - 1)) * gap }
}

// MARK: - System controls

/// Functions Apple doesn't publish are looked up at run time. If one is missing, its control is disabled.
func privateFunction<T>(_ library: String, _ name: String, as type: T.Type) -> T? {
    guard let lib = dlopen(library, RTLD_LAZY), let sym = dlsym(lib, name) else { return nil }
    return unsafeBitCast(sym, to: type)
}

@discardableResult
func run(_ path: String, _ args: [String]) -> (ok: Bool, output: String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return (false, "") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus == 0, String(decoding: data, as: UTF8.self))
}

enum Bluetooth {
    private static let lib = "/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth"
    private static let getter = privateFunction(lib, "IOBluetoothPreferenceGetControllerPowerState", as: (@convention(c) () -> Int32).self)
    private static let setter = privateFunction(lib, "IOBluetoothPreferenceSetControllerPowerState", as: (@convention(c) (Int32) -> Void).self)
    static var isOn: Bool? { setter == nil ? nil : getter.map { $0() == 1 } }
    static func set(_ on: Bool) { setter?(on ? 1 : 0) }
}

enum Appearance {
    private static let lib = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    private static let getter = privateFunction(lib, "SLSGetAppearanceThemeLegacy", as: (@convention(c) () -> Bool).self)
    private static let setter = privateFunction(lib, "SLSSetAppearanceThemeLegacy", as: (@convention(c) (Bool) -> Void).self)
    static var isDark: Bool? { setter == nil ? nil : getter.map { $0() } }
    static func set(_ dark: Bool) { setter?(dark) }
}

enum NightShift {
    private static let client: NSObject? = {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) != nil,
              let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type else { return nil }
        return cls.init()
    }()
    static var isOn: Bool? {
        let sel = NSSelectorFromString("getBlueLightStatus:")
        guard let client, client.responds(to: sel), let imp = client.method(for: sel) else { return nil }
        typealias Fn = @convention(c) (NSObject, Selector, UnsafeMutableRawPointer) -> Bool
        // The status struct is about 40 bytes; its second byte says whether Night Shift is on.
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 16)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: 256)
        guard unsafeBitCast(imp, to: Fn.self)(client, sel, buffer) else { return nil }
        return buffer.load(fromByteOffset: 1, as: UInt8.self) != 0
    }
    static func set(_ on: Bool) {
        let sel = NSSelectorFromString("setEnabled:")
        guard let client, client.responds(to: sel), let imp = client.method(for: sel) else { return }
        typealias Fn = @convention(c) (NSObject, Selector, Bool) -> Bool
        _ = unsafeBitCast(imp, to: Fn.self)(client, sel, on)
    }
}

enum Brightness {
    private static let lib = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    private static let getter = privateFunction(lib, "DisplayServicesGetBrightness", as: (@convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32).self)
    private static let setter = privateFunction(lib, "DisplayServicesSetBrightness", as: (@convention(c) (UInt32, Float) -> Int32).self)
    private static var display: UInt32? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &n)
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 }
    }
    static var value: Double? {
        var v: Float = 0
        guard setter != nil, let getter, let d = display, getter(d, &v) == 0 else { return nil }
        return Double(v)
    }
    static func set(_ v: Double) { if let d = display { _ = setter?(d, Float(v)) } }
}

enum Audio {
    struct Device { let id: AudioObjectID; let name: String }

    private static func address(_ sel: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static func get<T>(_ obj: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var a = addr, v = initial, size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(obj, &a) else { return nil }
        let status = withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(obj, &a, 0, nil, &size, $0) }
        return status == noErr ? v : nil
    }
    private static func put<T>(_ obj: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ value: T) {
        var a = addr, v = value
        _ = withUnsafePointer(to: &v) { AudioObjectSetPropertyData(obj, &a, 0, nil, UInt32(MemoryLayout<T>.size), $0) }
    }
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let volumeAddress = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput)
    private static let muteAddress = address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput)

    static var current: AudioObjectID? { return self.get(system, address(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0)) }

    static func name(_ id: AudioObjectID) -> String? {
        var a = address(kAudioObjectPropertyName), size = UInt32(MemoryLayout<CFString?>.size)
        var name: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }
    static var outputs: [Device] {
        var a = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), n: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &n) == noErr, n > 0,
                  get(id, address(kAudioDevicePropertyIsHidden), UInt32(0)) != 1,
                  let name = name(id) else { return nil }
            return Device(id: id, name: name)
        }
    }
    static func select(_ id: AudioObjectID) { put(system, address(kAudioHardwarePropertyDefaultOutputDevice), id) }

    /// nil when the device has no software volume, which is common for audio interfaces.
    static var volume: Double? {
        guard let d = current, let v = get(d, volumeAddress, Float32(0)) else { return nil }
        var a = volumeAddress, settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(d, &a, &settable) == noErr, settable.boolValue else { return nil }
        return get(d, muteAddress, UInt32(0)) == 1 ? 0 : Double(v)
    }
    static func setVolume(_ v: Double) {
        guard let d = current else { return }
        put(d, volumeAddress, Float32(v))
        if v > 0, get(d, muteAddress, UInt32(0)) == 1 { put(d, muteAddress, UInt32(0)) }
    }
}

enum Battery {
    static var status: (percent: Int, onAC: Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let now = d[kIOPSCurrentCapacityKey] as? Int, let top = d[kIOPSMaxCapacityKey] as? Int, top > 0 else { continue }
            return (now * 100 / top, d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }
}

final class KeepAwake {
    private var id: IOPMAssertionID = 0
    private(set) var isOn = false
    func set(_ on: Bool) {
        guard on != isOn else { return }
        if on {
            isOn = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn), "PanelBar Keep Awake" as CFString, &id) == kIOReturnSuccess
        } else {
            IOPMAssertionRelease(id)
            isOn = false
        }
    }
}

// MARK: - Store

final class Store: ObservableObject {
    static let defaultTiles: [Tile] = [
        Tile(kind: .wifi, size: .medium), Tile(kind: .bluetooth, size: .medium),
        Tile(kind: .output, size: .large), Tile(kind: .darkMode, size: .small), Tile(kind: .nightShift, size: .small),
        Tile(kind: .keepAwake, size: .small), Tile(kind: .lowPower, size: .small),
        Tile(kind: .brightness, size: .large), Tile(kind: .volume, size: .large),
        Tile(kind: .battery, size: .medium), Tile(kind: .screenshot, size: .small), Tile(kind: .lock, size: .small),
    ]

    @Published var tiles: [Tile] { didSet { if persist, dragging == nil { save() } } }
    @Published var editing = false
    @Published var solidity: Double { didSet { if persist { UserDefaults.standard.set(solidity, forKey: "solidity") } } }
    @Published var on: [Kind: Bool] = [:]
    @Published var detail: [Kind: String] = [:]
    @Published var level: [Kind: Double] = [:]
    @Published var shortcuts: [String] = []
    @Published var message: String?
    var dragging: UUID? { didSet { if dragging == nil, oldValue != nil, persist { save() } } }
    var sliding = false
    var close: () -> Void = {}
    var pickApp: () -> Void = {}

    private let persist: Bool
    private let awake = KeepAwake()
    private let work = DispatchQueue(label: "panelbar.controls", qos: .userInitiated)
    private var timer: Timer?
    private var pending: [Kind: Date] = [:]   // just switched: don't let a refresh flip them back

    init(persist: Bool = true) {
        self.persist = persist
        let saved = persist ? UserDefaults.standard.data(forKey: "tiles").flatMap { try? JSONDecoder().decode([Tile].self, from: $0) } : nil
        tiles = saved ?? Store.defaultTiles
        solidity = persist ? UserDefaults.standard.double(forKey: "solidity") : 0.5
    }
    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(tiles), forKey: "tiles") }

    // The state is only read while the panel is open.
    func opened() {
        message = nil
        refresh()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func closed() {
        timer?.invalidate(); timer = nil
        editing = false
    }

    func refresh() {
        let kinds = Set(tiles.map(\.kind)), awakeOn = awake.isOn
        work.async { [weak self] in
            let r = Store.read(kinds, awake: awakeOn)
            DispatchQueue.main.async { self?.apply(r) }
        }
    }
    typealias Reading = (on: [Kind: Bool], detail: [Kind: String], level: [Kind: Double])

    static func read(_ kinds: Set<Kind>, awake: Bool) -> Reading {
        var r: Reading = ([:], [:], [:])
        func toggle(_ k: Kind, _ value: @autoclosure () -> Bool?) {
            guard kinds.contains(k) else { return }
            let v = value()
            r.on[k] = v
            r.detail[k] = v.map { $0 ? "On" : "Off" } ?? "Not available"
        }
        toggle(.wifi, CWWiFiClient.shared().interface()?.powerOn())
        toggle(.bluetooth, Bluetooth.isOn)
        toggle(.darkMode, Appearance.isDark)
        toggle(.nightShift, NightShift.isOn)
        toggle(.keepAwake, awake)
        toggle(.lowPower, ProcessInfo.processInfo.isLowPowerModeEnabled)
        if kinds.contains(.brightness) { r.level[.brightness] = Brightness.value }
        if kinds.contains(.volume) { r.level[.volume] = Audio.volume }
        if kinds.contains(.output) { r.detail[.output] = Audio.current.flatMap(Audio.name) ?? "None" }
        if kinds.contains(.battery) {
            r.detail[.battery] = Battery.status.map { "\($0.percent)%" + ($0.onAC ? " ⚡︎" : "") } ?? "No battery"
        }
        return r
    }
    private func apply(_ r: Reading) {
        var r = r
        for (k, until) in pending {
            if until < Date() { pending[k] = nil } else { r.on[k] = on[k]; r.detail[k] = detail[k] }
        }
        if on != r.on { on = r.on }
        if detail != r.detail { detail = r.detail }
        if !sliding, level != r.level { level = r.level }
    }

    func setLevel(_ k: Kind, _ v: Double) {
        guard level[k] != nil else { return }
        level[k] = v
        if k == .volume { Audio.setVolume(v) } else { Brightness.set(v) }
    }

    private func flip(_ k: Kind, _ action: @escaping (Bool) -> Void) {
        guard let now = on[k] else { return }
        on[k] = !now
        detail[k] = !now ? "On" : "Off"
        pending[k] = Date().addingTimeInterval(2.5)
        work.async { action(!now) }
    }

    func activate(_ t: Tile) {
        message = nil
        switch t.kind {
        case .wifi: flip(.wifi) { on in
            do { try CWWiFiClient.shared().interface()?.setPower(on) }
            catch { self.fail(.wifi, "Wi-Fi couldn't be switched.") } }
        case .bluetooth: flip(.bluetooth, Bluetooth.set)
        case .darkMode: flip(.darkMode) { v in DispatchQueue.main.async { Appearance.set(v) } }
        case .nightShift: flip(.nightShift, NightShift.set)
        case .keepAwake:
            awake.set(!awake.isOn)
            refresh()
        case .lowPower: flip(.lowPower) { on in
            // Uses the rule LowPowerBar installs, so no password is needed.
            if !run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "lowpowermode", on ? "1" : "0"]).ok {
                self.fail(.lowPower, "Install LowPowerBar to switch this without a password.")
            } }
        case .battery: openSettings("com.apple.Battery-Settings.extension")
        case .output: chooseOutput()
        case .brightness, .volume: break
        case .screenshot: close(); openApp("/System/Applications/Utilities/Screenshot.app")
        case .lock:
            close()
            let lock = privateFunction("/System/Library/PrivateFrameworks/login.framework/login",
                                       "SACLockScreenImmediate", as: (@convention(c) () -> Int32).self)
            _ = lock?()
        case .displaySleep: close(); work.async { run("/usr/bin/pmset", ["displaysleepnow"]) }
        case .shortcut:
            guard let name = t.value else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                if !run("/usr/bin/shortcuts", ["run", name]).ok {
                    DispatchQueue.main.async { self.message = "“\(name)” didn't finish." }
                }
            }
        case .app: if let path = t.value { close(); openApp(path) }
        }
    }
    private func fail(_ k: Kind, _ text: String) {
        DispatchQueue.main.async { self.pending[k] = nil; self.message = text; self.refresh() }
    }
    private func openApp(_ path: String) {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
    }
    private func openSettings(_ pane: String) {
        close()
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }
    private func chooseOutput() {
        let menu = NSMenu(), now = Audio.current
        for d in Audio.outputs {
            menu.addItem(ClosureItem(d.name, checked: d.id == now) { [weak self] in Audio.select(d.id); self?.refresh() })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureItem("Sound Settings…") { [weak self] in self?.openSettings("com.apple.Sound-Settings.extension") })
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    // Editing
    var gallery: [Kind] { Kind.allCases.filter { k in k.isSingle && !tiles.contains { $0.kind == k } } }

    func startEditing() {
        editing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let names = run("/usr/bin/shortcuts", ["list"]).output.split(separator: "\n").map(String.init)
            DispatchQueue.main.async { self.shortcuts = names }
        }
    }
    func add(_ kind: Kind, value: String? = nil) {
        replace(tiles + [Tile(kind: kind, size: kind.isSlider ? .large : .small, value: value)])
        refresh()
    }
    func remove(_ t: Tile) { replace(tiles.filter { $0.id != t.id }) }
    func resize(_ t: Tile, _ size: Size) {
        guard let i = tiles.firstIndex(where: { $0.id == t.id }) else { return }
        var new = tiles
        new[i].size = size
        replace(new)
    }
    func nextSize(_ t: Tile) {
        let s = t.kind.sizes
        resize(t, s[((s.firstIndex(of: t.size) ?? 0) + 1) % s.count])
    }
    func move(_ id: UUID, onto target: UUID) {
        guard let from = tiles.firstIndex(where: { $0.id == id }), let to = tiles.firstIndex(where: { $0.id == target }) else { return }
        var new = tiles
        new.insert(new.remove(at: from), at: to)
        replace(new)
    }
    func reset() { replace(Store.defaultTiles); solidity = 0; refresh() }

    private func replace(_ new: [Tile]) {
        guard Grid.place(new).rows <= Grid.maxRows else { message = "The panel is full. Remove or shrink a control first."; return }
        message = nil
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { tiles = new }
    }
    func addShortcutMenu() {
        let menu = NSMenu()
        if shortcuts.isEmpty { menu.addItem(NSMenuItem(title: "No shortcuts found", action: nil, keyEquivalent: "")) }
        for name in shortcuts { menu.addItem(ClosureItem(name) { [weak self] in self?.add(.shortcut, value: name) }) }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

final class ClosureItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, checked: Bool = false, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}

// MARK: - Views

struct Blur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover; v.blendingMode = .behindWindow; v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// Translucent fill with a light edge, brighter at the top left.
struct Glass: View {
    var radius: CGFloat
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(Color.primary.opacity(0.08))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.05), .white.opacity(0.15)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8))
    }
}

struct TileFace: View {
    @ObservedObject var store: Store
    let tile: Tile
    private var active: Bool { store.on[tile.kind] == true }

    @ViewBuilder private func icon(_ d: CGFloat) -> some View {
        if tile.kind == .app, let path = tile.value {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: d, height: d)
        } else {
            Image(systemName: tile.kind.symbol)
                .font(.system(size: d * 0.44, weight: .semibold))
                .foregroundColor(active ? .white : .primary)
                .frame(width: d, height: d)
                .background(Circle().fill(active ? Color.accentColor : Color.primary.opacity(0.12)))
        }
    }
    private var text: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(tile.title).font(.system(size: 12, weight: .semibold)).lineLimit(tile.size == .large ? 2 : 1)
            if let d = store.detail[tile.kind] {
                Text(d).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(tile.size == .large ? 2 : 1)
            }
        }
    }
    var body: some View {
        Group {
            if tile.kind.isSlider {
                LevelSlider(store: store, kind: tile.kind)
            } else {
                switch tile.size {
                case .small: icon(40)
                case .medium:
                    HStack(spacing: 8) { icon(38); text; Spacer(minLength: 0) }.padding(.horizontal, 10)
                case .large:
                    VStack(alignment: .leading) { icon(46); Spacer(minLength: 0); text }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).padding(14)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Glass(radius: 22))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .help(tile.title)
    }
}

struct LevelSlider: View {
    @ObservedObject var store: Store
    let kind: Kind
    var body: some View {
        let v = store.level[kind]
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(kind.title).font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(v.map { "\(Int(($0 * 100).rounded()))%" } ?? (kind == .volume ? "Set on device" : "Not available"))
                    .font(.system(size: 11)).foregroundColor(.secondary).monospacedDigit().lineLimit(1)
            }
            GeometryReader { g in
                let h = g.size.height, w = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.14))
                    Capsule().fill(Color.white).frame(width: h + (w - h) * CGFloat(v ?? 0))
                    Image(systemName: kind.symbol).font(.system(size: 10, weight: .bold)).foregroundColor(.gray).frame(width: h)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { store.sliding = true; store.setLevel(kind, min(1, max(0, Double(($0.location.x - h / 2) / (w - h))))) }
                    .onEnded { _ in store.sliding = false })
            }
            .frame(height: 20)
        }
        .padding(.horizontal, 12)
        .allowsHitTesting(!store.editing)
        .opacity(v == nil ? 0.5 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind.title)
        .accessibilityValue(v.map { "\(Int($0 * 100)) percent" } ?? "Not available")
        .accessibilityAdjustableAction { d in
            if let v { store.setLevel(kind, min(1, max(0, v + (d == .increment ? 0.06 : -0.06)))) }
        }
    }
}

struct PanelView: View {
    @ObservedObject var store: Store
    @State private var drag: (id: UUID, at: CGPoint)?
    @State private var lastTarget: UUID?

    var body: some View {
        let layout = Grid.place(store.tiles)
        VStack(spacing: 12) {
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(store.tiles) { tileView($0, layout.frames) }
            }
            .frame(width: Grid.width, height: max(Grid.cell, Grid.length(layout.rows)))
            .coordinateSpace(name: "grid")

            if let m = store.message {
                Text(m).font(.system(size: 11)).foregroundColor(.secondary).frame(width: Grid.width)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if store.editing { editor } else {
                Button("Edit Controls") { withAnimation { store.startEditing() } }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundColor(.secondary)
            }
        }
        .padding(14)
        .background(Color(nsColor: .windowBackgroundColor).opacity(store.solidity))
        .background(Blur())
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Color.white.opacity(0.2), lineWidth: 0.8))
        .fixedSize()
    }

    @ViewBuilder private func tileView(_ t: Tile, _ frames: [UUID: CGRect]) -> some View {
        let f = frames[t.id] ?? .zero, held = drag?.id == t.id
        let base = TileFace(store: store, tile: t)
            .overlay(alignment: .topLeading) {
                if store.editing {
                    badge("minus", "Remove \(t.title)") { store.remove(t) }.offset(x: -4, y: -4)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if store.editing {
                    badge("arrow.up.left.and.arrow.down.right", "Resize \(t.title)") { store.nextSize(t) }.offset(x: 4, y: 4)
                }
            }
            .contextMenu {
                ForEach(t.kind.sizes, id: \.self) { s in
                    Button((t.size == s ? "✓ " : "") + s.rawValue.capitalized) { store.resize(t, s) }
                }
                Divider()
                Button("Remove") { store.remove(t) }
                if !store.editing { Button("Edit Controls…") { store.startEditing() } }
            }
            .frame(width: f.width, height: f.height)
            .scaleEffect(held ? 1.06 : 1)
            .position(held ? drag!.at : CGPoint(x: f.midX, y: f.midY))
            .zIndex(held ? 1 : 0)
        if store.editing {
            base.gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("grid"))
                .onChanged { g in
                    store.dragging = t.id
                    drag = (t.id, g.location)
                    // Swap only when the pointer enters a tile, so tiles of different sizes don't flicker.
                    let target = Grid.place(store.tiles).frames.first { $0.key != t.id && $0.value.contains(g.location) }?.key
                    if let target, target != lastTarget { store.move(t.id, onto: target) }
                    lastTarget = target
                }
                .onEnded { _ in
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { drag = nil }
                    lastTarget = nil
                    store.dragging = nil
                })
        } else if t.kind.isSlider {
            base
        } else {
            base.onTapGesture { store.activate(t) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(t.title)
                .accessibilityValue(store.detail[t.kind] ?? "")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { store.activate(t) }
        }
    }
    private func badge(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 8, weight: .heavy)).foregroundColor(.white)
                .frame(width: 18, height: 18).background(Circle().fill(Color.gray))
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a control").font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 6) {
                ForEach(store.gallery, id: \.self) { k in chip(k.title, k.symbol) { store.add(k) } }
                chip("Shortcut…", Kind.shortcut.symbol) { store.addShortcutMenu() }
                chip("App…", Kind.app.symbol) { store.pickApp() }
            }
            HStack(spacing: 8) {
                Text("Clear").foregroundColor(.secondary)
                Slider(value: $store.solidity, in: 0...1).controlSize(.small).accessibilityLabel("Background")
                Text("Solid").foregroundColor(.secondary)
            }.font(.system(size: 11))
            HStack {
                Button("Reset") { store.reset() }
                Spacer()
                Button("Done") { withAnimation { store.editing = false } }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: Grid.width)
    }
    private func chip(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).frame(width: 16)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "plus.circle.fill").foregroundColor(.green)
            }
            .font(.system(size: 11, weight: .medium)).padding(.horizontal, 9).frame(height: 28)
            .background(Glass(radius: 10)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Updates

/// Checks GitHub for a newer release at launch and once a day, and installs it in place: downloads the
/// DMG, checks the app inside is PanelBar at the expected version, swaps it in and reopens it.
/// The only requests are for the public release page and DMG; nothing about the user is sent.
final class Updater {
    static let repo = "https://github.com/Retromadee/PanelBar"
    static let bundleID = "io.github.retromadee.panelbar"

    enum State: Equatable { case idle, available(String), downloading, installing }

    /// Closes the panel, which would otherwise cover the alert.
    static var beforeAlert: () -> Void = {}

    private(set) var state = State.idle
    private(set) var notes = ""
    private var timer: Timer?
    private let defaults = UserDefaults.standard

    static var current: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.check(userInitiated: false) }
        let t = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in
            self?.check(userInitiated: false)
        }
        t.tolerance = 3600
        timer = t
    }

    /// One HEAD request: GitHub redirects …/releases/latest to …/releases/tag/vX.Y.Z.
    /// (Not the GitHub API, which rate-limits shared networks.)
    func check(userInitiated: Bool) {
        guard state != .downloading, state != .installing else { return }
        var req = URLRequest(url: URL(string: Self.repo + "/releases/latest")!, timeoutInterval: 20)
        req.httpMethod = "HEAD"
        req.setValue("PanelBar/\(Self.current)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            let http = resp as? HTTPURLResponse
            let tag = http?.statusCode == 200 ? http?.url.flatMap(Self.tag(fromReleasePage:)) : nil
            DispatchQueue.main.async { self.finishCheck(tag: tag, userInitiated: userInitiated) }
        }.resume()
    }

    private func finishCheck(tag: String?, userInitiated: Bool) {
        guard let tag else {
            if userInitiated { Self.say("Couldn't check for updates", "PanelBar couldn't reach GitHub. Check your internet connection and try again.") }
            return
        }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard Self.isNewer(version, than: Self.current) else {
            state = .idle
            if userInitiated { Self.say("You're up to date", "PanelBar \(Self.current) is the newest version.") }
            return
        }
        let isNew = state != .available(version)
        state = .available(version)
        // Pop up once per new version (or whenever asked); after that it waits in the menu.
        let skipped = defaults.string(forKey: "skippedVersion") == version
        let shown = defaults.string(forKey: "offeredVersion") == version
        guard userInitiated || (isNew && !skipped && !shown) else { return }
        defaults.set(version, forKey: "offeredVersion")
        fetchNotes(tag: tag) { self.offer() }
    }

    /// The release notes from GitHub's API, if it answers. The update works without them.
    private func fetchNotes(tag: String, then done: @escaping () -> Void) {
        let url = URL(string: "https://api.github.com/repos/Retromadee/PanelBar/releases/tags/\(tag)")!
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let body = Self.plain(json?["body"] as? String ?? "")
            DispatchQueue.main.async {
                self.notes = body.count > 1200 ? String(body.prefix(1200)) + "…" : body
                done()
            }
        }.resume()
    }

    func offer() {
        guard case .available(let version) = state else { return }
        Self.beforeAlert()
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        let alert = NSAlert()
        alert.messageText = "PanelBar \(version) is available"
        var text = "You have version \(Self.current)."
        if !notes.isEmpty { text += "\n\n" + notes }
        alert.informativeText = text
        alert.addButton(withTitle: "Install and Relaunch")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")
        switch alert.runModal() {
        case .alertFirstButtonReturn: install(version)
        case .alertThirdButtonReturn:
            defaults.set(version, forKey: "skippedVersion")
            state = .idle
        default: break
        }
    }

    // MARK: Installing

    private func install(_ version: String) {
        let dmg = URL(string: "\(Self.repo)/releases/download/v\(version)/PanelBar-\(version).dmg")!
        let app = Bundle.main.bundleURL
        // Can't replace an app run from the DMG or from a folder we can't write to: download it instead.
        guard !app.path.hasPrefix("/Volumes/"),
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            NSWorkspace.shared.open(dmg)
            return
        }
        state = .downloading
        URLSession.shared.downloadTask(with: dmg) { file, resp, _ in
            var staged: URL?
            if let file, (resp as? HTTPURLResponse)?.statusCode == 200 {
                let kept = FileManager.default.temporaryDirectory.appendingPathComponent("PanelBar-update.dmg")
                try? FileManager.default.removeItem(at: kept)
                if (try? FileManager.default.moveItem(at: file, to: kept)) != nil {
                    DispatchQueue.main.async { self.state = .installing }
                    staged = Self.stage(dmg: kept, version: version)
                    try? FileManager.default.removeItem(at: kept)
                }
            }
            DispatchQueue.main.async {
                guard let staged else {
                    self.state = .available(version)
                    Self.say("The update couldn't be installed", "You can download PanelBar \(version) from GitHub instead.")
                    NSWorkspace.shared.open(URL(string: "\(Self.repo)/releases/latest")!)
                    return
                }
                self.relaunch(replacing: app, with: staged)
            }
        }.resume()
    }

    /// Mounts the DMG, checks the app inside is PanelBar at the expected version with a valid
    /// signature, and copies it out next to the temp folder.
    static func stage(dmg: URL, version: String) -> URL? {
        let fm = FileManager.default
        let mount = fm.temporaryDirectory.appendingPathComponent("panelbar-mount-\(UUID().uuidString)")
        guard (try? fm.createDirectory(at: mount, withIntermediateDirectories: true)) != nil,
              run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path])
        else { return nil }
        defer {
            run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
            try? fm.removeItem(at: mount)
        }
        let src = mount.appendingPathComponent("PanelBar.app")
        guard let info = Bundle(url: src)?.infoDictionary,
              info["CFBundleIdentifier"] as? String == bundleID,
              info["CFBundleShortVersionString"] as? String == version,
              sameSigner(src) else { return nil }
        let staged = fm.temporaryDirectory.appendingPathComponent("PanelBar-\(version).app")
        try? fm.removeItem(at: staged)
        return run("/usr/bin/ditto", [src.path, staged.path]) ? staged : nil
    }

    /// A small script waits for this app to quit, swaps in the new one and opens it.
    private func relaunch(replacing old: URL, with new: URL) {
        let script = """
        while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
        rm -rf "$1" && mv "$2" "$1" && xattr -dr com.apple.quarantine "$1" 2>/dev/null; open "$1"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh", old.path, new.path]
        do { try p.run() } catch {
            state = .idle
            return
        }
        NSApp.terminate(nil)
    }

    // MARK: Helpers

    /// The new app must have a valid signature and, when this one is signed with a certificate (not ad-hoc),
    /// satisfy this app's own signing requirement: only builds signed with the same certificate are accepted,
    /// and macOS keeps the Bluetooth permission.
    static func sameSigner(_ app: URL) -> Bool {
        var newCode: SecStaticCode?, me: SecCode?, meStatic: SecStaticCode?, req: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &newCode) == errSecSuccess, let newCode,
              SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &meStatic) == errSecSuccess, let meStatic,
              SecCodeCopyDesignatedRequirement(meStatic, [], &req) == errSecSuccess, let req else { return false }
        var text: CFString?
        SecRequirementCopyString(req, [], &text)
        let adHoc = (text as String?)?.contains("cdhash") ?? true
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(newCode, flags, adHoc ? nil : req) == errSecSuccess
    }

    /// "…/releases/tag/v1.4.0" → "v1.4.0".
    static func tag(fromReleasePage url: URL) -> String? {
        let parts = url.pathComponents
        guard let i = parts.lastIndex(of: "tag"), i + 1 < parts.count else { return nil }
        return parts[i + 1]
    }

    /// "1.10.0" is newer than "1.9.2".
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    /// Release notes are Markdown; an alert shows plain text. Drops the install line (the button does that).
    static func plain(_ md: String) -> String {
        md.components(separatedBy: "\n")
            .filter { !$0.hasPrefix("**Install") }
            .joined(separator: "\n")
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^#+ +"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "\n- ", with: "\n• ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    static func run(_ exe: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    static func say(_ title: String, _ text: String) {
        Self.beforeAlert()
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

// MARK: - App

/// Takes the first click even when another app has the focus.
final class PanelHost: NSHostingView<PanelView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = Store()
    private let updater = Updater()
    private var item: NSStatusItem!
    private var panel: Panel!
    private var host: PanelHost!
    private var monitors: [Any] = []
    private var sizeObserver: Any?
    private var picking = false

    func applicationDidFinishLaunching(_ n: Notification) {
        // First run: start at the right, next to the system icons, so menu bar managers don't hide the icon.
        let position = "NSStatusItem Preferred Position PanelBar"
        if !UserDefaults.standard.bool(forKey: "placedIcon") {
            UserDefaults.standard.set(0, forKey: position)
            UserDefaults.standard.set(true, forKey: "placedIcon")
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "PanelBar"
        item.button?.image = NSImage(systemSymbolName: "square.grid.2x2.fill", accessibilityDescription: "PanelBar")
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])

        host = PanelHost(rootView: PanelView(store: store))
        panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        host.postsFrameChangedNotifications = true
        sizeObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: host, queue: .main) { [weak self] _ in
            self?.place()
        }
        store.close = { [weak self] in self?.hide() }
        store.pickApp = { [weak self] in self?.pickApp() }
        Updater.beforeAlert = { [weak self] in self?.hide() }
        updater.start()
        if CommandLine.arguments.contains("--open") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.show() } }
    }

    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseDown || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            hide()
            showMenu()
        } else {
            panel.isVisible ? hide() : show()
        }
    }

    private func showMenu() {
        let m = NSMenu()
        m.addItem(ClosureItem("Edit Controls…") { [weak self] in self?.show(); self?.store.startEditing() })
        let login = SMAppService.mainApp
        m.addItem(ClosureItem("Open at Login", checked: login.status == .enabled) {
            do { try login.status == .enabled ? login.unregister() : login.register() } catch { NSSound.beep() }
        })
        m.addItem(.separator())
        switch updater.state {
        case .available(let v):
            let up = ClosureItem("Update Available: \(v)…") { [weak self] in self?.updater.offer() }
            up.attributedTitle = NSAttributedString(string: up.title, attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)])
            m.addItem(up)
        case .downloading, .installing:
            m.addItem(NSMenuItem(title: "Updating…", action: nil, keyEquivalent: ""))
        case .idle:
            m.addItem(ClosureItem("Check for Updates…") { [weak self] in self?.updater.check(userInitiated: true) })
        }
        m.addItem(.separator())
        m.addItem(ClosureItem("Quit PanelBar") { NSApp.terminate(nil) })
        item.menu = m
        item.button?.performClick(nil)
        item.menu = nil
    }

    /// Keeps the panel's top edge under the menu bar icon, also when its height changes.
    private func place() {
        guard let button = item.button, let w = button.window, let screen = w.screen ?? NSScreen.main else { return }
        let size = host.fittingSize, b = w.frame, area = screen.visibleFrame
        // An icon hidden by a menu bar manager sits off screen; keep the panel on screen anyway.
        let center = screen.frame.minX...screen.frame.maxX ~= b.midX ? b.midX : area.maxX
        let x = min(max(center - size.width / 2, area.minX + 8), area.maxX - size.width - 8)
        let frame = NSRect(x: x, y: area.maxY - 6 - size.height, width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        panel.invalidateShadow()
    }

    private func show() {
        guard !panel.isVisible else { return }
        store.opened()
        place()
        panel.makeKeyAndOrderFront(nil)
        item.button?.highlight(true)
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                if self?.picking == false { self?.hide() }
            },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, Int(e.keyCode) == kVK_Escape, self.panel.isKeyWindow else { return e }
                self.hide()
                return nil
            },
        ].compactMap { $0 }
    }
    private func hide() {
        guard panel.isVisible else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        panel.orderOut(nil)
        item.button?.highlight(false)
        store.closed()
    }

    private func pickApp() {
        picking = true
        panel.level = .normal
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.application]
        p.prompt = "Add"
        NSApp.activate(ignoringOtherApps: true)
        if p.runModal() == .OK, let url = p.url { store.add(.app, value: url.path) }
        panel.level = .popUpMenu
        panel.makeKeyAndOrderFront(nil)
        picking = false
    }
}

// MARK: - Self test (PanelBar --selftest [folder for pictures])

/// Checks the layout and reads every control. It changes nothing on the Mac.
func selfTest() -> Int32 {
    var failures = 0
    func check(_ name: String, _ ok: Bool) { print(ok ? "ok  " : "FAIL", name); if !ok { failures += 1 } }
    let d = Grid.place(Store.defaultTiles)
    let frames = Array(d.frames.values)
    check("every default tile is placed", frames.count == Store.defaultTiles.count)
    check("no tiles overlap", !frames.indices.contains { i in frames.indices.contains { $0 > i && frames[i].intersects(frames[$0]) } })
    check("tiles stay inside the panel", frames.allSatisfy { $0.maxX <= Grid.width + 0.1 } && d.rows <= Grid.maxRows)

    let s = Store(persist: false)
    let first = s.tiles[0].id, third = s.tiles[2].id
    s.move(first, onto: third)
    check("move reorders", s.tiles[2].id == first)
    s.remove(s.tiles[0])
    check("removed control returns to the gallery", s.gallery.contains(.bluetooth))
    for _ in 0..<60 { s.add(.app, value: "/System/Applications/Calculator.app") }
    check("panel stops at 32 spots", Grid.place(s.tiles).rows <= Grid.maxRows && s.message != nil)
    let decoded = try? JSONDecoder().decode([Tile].self, from: JSONEncoder().encode(s.tiles))
    check("layout survives saving", decoded == s.tiles)

    check("version compare", Updater.isNewer("1.10.0", than: "1.9.2") && !Updater.isNewer("1.0.0", than: "1.0.0"))
    // Real mouse events, sent to an off-screen copy of the panel.
    let ds = Store(persist: false)
    ds.editing = true
    let dv = PanelHost(rootView: PanelView(store: ds)), size = dv.fittingSize
    let dw = Panel(contentRect: NSRect(x: -5000, y: -5000, width: size.width, height: size.height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    dw.contentView = dv
    dw.orderFrontRegardless()
    func wait(_ t: Double) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
    func mouse(_ type: NSEvent.EventType, _ p: CGPoint) {   // p is in grid coordinates
        let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x + 14, y: dv.frame.height - 14 - p.y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: dw.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)!
        dw.sendEvent(e)
        wait(0.02)
    }
    func drag(_ a: Kind, _ b: Kind) {
        let f = Grid.place(ds.tiles).frames
        func mid(_ k: Kind) -> CGPoint { let r = f[ds.tiles.first { $0.kind == k }!.id]!; return CGPoint(x: r.midX, y: r.midY) }
        let p = mid(a), q = mid(b)
        mouse(.leftMouseDown, p)
        for i in 1...20 { let t = CGFloat(i) / 20; mouse(.leftMouseDragged, CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t)) }
        mouse(.leftMouseUp, q)
        wait(0.5)
    }
    wait(0.5)
    func index(_ k: Kind) -> Int { ds.tiles.firstIndex { $0.kind == k }! }
    drag(.wifi, .bluetooth)
    check("dragging a tile moves it", index(.wifi) == 1 && index(.bluetooth) == 0)
    drag(.lock, .darkMode)
    check("dragging across rows moves it", index(.lock) < index(.brightness))
    check("drag ends cleanly, nothing lost", ds.dragging == nil && ds.tiles.count == Store.defaultTiles.count)
    drag(.volume, .wifi)
    check("sliders can be dragged too", index(.volume) < index(.output))
    ds.editing = false
    wait(0.5)
    let cup = Grid.place(ds.tiles).frames[ds.tiles.first { $0.kind == .keepAwake }!.id]!
    for expected in [true, false] {
        mouse(.leftMouseDown, CGPoint(x: cup.midX, y: cup.midY))
        mouse(.leftMouseUp, CGPoint(x: cup.midX, y: cup.midY))
        wait(0.6)
        check("clicking a tile switches it \(expected ? "on" : "off")",
              run("/usr/bin/pmset", ["-g", "assertions"]).output.contains("PanelBar Keep Awake") == expected)
    }
    dw.orderOut(nil)

    let awake = KeepAwake()
    awake.set(true)
    check("keep awake turns on", run("/usr/bin/pmset", ["-g", "assertions"]).output.contains("PanelBar Keep Awake"))
    awake.set(false)
    check("keep awake turns off", !run("/usr/bin/pmset", ["-g", "assertions"]).output.contains("PanelBar Keep Awake"))

    let r = Store.read(Set(Kind.allCases), awake: false)
    for k in Kind.allCases {
        if let l = r.level[k] { print("     \(k.title): \(Int(l * 100))%") }
        else if let t = r.detail[k] { print("     \(k.title): \(t)") }
    }
    print("     Outputs: \(Audio.outputs.map(\.name).joined(separator: ", "))")

    if CommandLine.arguments.count > 2 {
        for (name, editing) in [("panel", false), ("editing", true)] {
            let st = Store(persist: false)
            (st.on, st.detail, st.level) = r
            st.editing = editing
            let v = NSHostingView(rootView: PanelView(store: st))
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: v.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
            w.contentView = v
            v.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[2] + "/\(name).png"))
        }
    }
    return failures == 0 ? 0 : 1
}

let app = NSApplication.shared
if CommandLine.arguments.dropFirst().first == "--selftest" { exit(selfTest()) }
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
