import AVFoundation
import LiveKitWebRTC
import UIKit

/// One place the sound of a call can go.
struct CallAudioOption: Identifiable, Equatable {
    enum Kind: Equatable { case phone, speaker, device }
    let id: String
    let name: String
    let kind: Kind
    let selected: Bool
}

/// Choosing where a call's sound goes: this phone's ear speaker, the loudspeaker, or a connected device (AirPods, a
/// Bluetooth headset or car, a wired headset). While a Bluetooth device is allowed, iOS keeps the sound on it whatever
/// the microphone is set to, so choosing the phone's ear speaker turns Bluetooth off for the call, and choosing the
/// device turns it back on. The device is remembered meanwhile, since iOS stops listing it while it is off.
enum CallAudioRoutes {
    private static let deviceTypes: Set<AVAudioSession.Port> = [.bluetoothHFP, .bluetoothLE, .headsetMic, .usbAudio, .carAudio]

    private struct Device { var uid: String; var name: String }
    @MainActor private static var bluetoothAllowed = true
    @MainActor private static var remembered: [Device] = []

    /// A new call, or the end of one: Bluetooth is allowed again and nothing is remembered.
    @MainActor
    static func reset() {
        bluetoothAllowed = true
        remembered = []
    }

    @MainActor
    private static func devices() -> [Device] {
        let audio = AVAudioSession.sharedInstance()
        let live = (audio.availableInputs ?? []).filter { deviceTypes.contains($0.portType) }.map { Device(uid: $0.uid, name: $0.portName) }
        if bluetoothAllowed { remembered = live; return live }
        // Bluetooth is off for this call: iOS does not list the device now, so the one seen before is offered.
        return remembered
    }

    /// Whether a device can be chosen at all.
    @MainActor
    static func hasDevices() -> Bool { !devices().isEmpty }

    /// Only an iPhone has an ear speaker. An iPad or a Mac (the iPad app on a Mac too) always plays on its own speaker, so
    /// there is nothing to switch until earbuds or another device are connected.
    static var isPhone: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && !ProcessInfo.processInfo.isiOSAppOnMac
    }

    @MainActor
    static func options() -> [CallAudioOption] {
        let audio = AVAudioSession.sharedInstance()
        let outputs = audio.currentRoute.outputs
        let onSpeaker = outputs.contains { $0.portType == .builtInSpeaker }
        let list = devices()
        let onDevice = !onSpeaker && outputs.contains { out in
            list.contains { $0.uid == out.uid } || [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .carAudio, .usbAudio].contains(out.portType)
        }
        var options: [CallAudioOption] = []
        if isPhone { options.append(CallAudioOption(id: "phone", name: "iPhone", kind: .phone, selected: !onSpeaker && !onDevice)) }
        options.append(CallAudioOption(id: "speaker", name: "Speaker", kind: .speaker, selected: onSpeaker || (!isPhone && !onDevice)))
        for device in list { options.append(CallAudioOption(id: device.uid, name: device.name, kind: .device, selected: onDevice)) }
        return options
    }

    @MainActor
    static func choose(_ option: CallAudioOption) {
        let session = LKRTCAudioSession.sharedInstance()
        let audio = AVAudioSession.sharedInstance()
        _ = devices() // remember what is there before anything is switched off
        session.lockForConfiguration()
        defer { session.unlockForConfiguration() }
        func attempt(_ what: String, _ work: () throws -> Void) {
            do { try work() } catch { AppLog.error("call", "Audio route: \(what) failed, code \((error as NSError).code)") }
        }
        switch option.kind {
        case .speaker:
            attempt("speaker") { try session.overrideOutputAudioPort(.speaker) }
        case .phone:
            // Bluetooth off for the call: the ear speaker is then the only place the sound can go.
            bluetoothAllowed = false
            attempt("turn Bluetooth off") { try session.setCategory(AVAudioSession.Category.playAndRecord, with: []) }
            attempt("clear override") { try session.overrideOutputAudioPort(.none) }
            if let builtIn = audio.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                attempt("prefer the device") { try session.setPreferredInput(builtIn) }
            }
        case .device:
            bluetoothAllowed = true
            attempt("turn Bluetooth on") { try session.setCategory(AVAudioSession.Category.playAndRecord, with: [.allowBluetooth]) }
            attempt("clear override") { try session.overrideOutputAudioPort(.none) }
            if let device = audio.availableInputs?.first(where: { $0.uid == option.id }) {
                attempt("prefer the device") { try session.setPreferredInput(device) }
            } else {
                // Not offered any more (taken out while Bluetooth was off).
                remembered = []
                AppLog.info("call", "Audio route: the device is no longer there")
            }
        }
        // What the system did with it, a moment later. Port kinds only, never a name.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            AppLog.info("call", "Audio route now: \(describe())")
        }
    }

    /// The kinds of port in use and on offer, for the log. Never a device's name.
    @MainActor
    static func describe() -> String {
        let audio = AVAudioSession.sharedInstance()
        let out = audio.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
        let inn = audio.currentRoute.inputs.map { $0.portType.rawValue }.joined(separator: ",")
        let preferred = audio.preferredInput?.portType.rawValue ?? "none"
        return "out [\(out)], in [\(inn)], preferred \(preferred), Bluetooth \(bluetoothAllowed ? "allowed" : "off")"
    }
}
