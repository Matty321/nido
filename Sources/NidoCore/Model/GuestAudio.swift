// SPDX-License-Identifier: Apache-2.0
import Foundation
import Virtualization

/// Sound for a Linux VM (#25, `VMConfig.audio`): the guest plays on the Mac's output, and only
/// with `outputAndMicrophone` hears the Mac's microphone. Off (nil) by default; macOS VMs never.
public enum GuestAudio: String, Codable, Sendable, CaseIterable {
    case output
    case outputAndMicrophone = "output-microphone"

    public var hasMicrophone: Bool { self == .outputAndMicrophone }

    /// Changes `config` (a Linux VM, stopped: the caller holds its lock) to `setting`. Refused for
    /// a macOS VM, and for a suspended one when it would change: the saved state has the machine
    /// it had.
    public static func set(_ setting: GuestAudio?, on config: inout VMConfig, bundle: VMBundle) throws {
        guard config.guest == .linux else { throw NidoError.audioNotForMac(config.name.rawValue) }
        guard config.audio != setting else { return }
        if bundle.hasSuspendedState(config) { throw NidoError.audioSuspended(config.name.rawValue) }
        config.audio = setting
    }

    /// The virtio sound device for `setting`: one output stream to the Mac's default output, and
    /// an input stream from its default input only with the microphone. None when off.
    static func devices(for setting: GuestAudio?) -> [VZAudioDeviceConfiguration] {
        guard let setting else { return [] }
        let sound = VZVirtioSoundDeviceConfiguration()
        let output = VZVirtioSoundDeviceOutputStreamConfiguration()
        output.sink = VZHostAudioOutputStreamSink()
        var streams: [VZVirtioSoundDeviceStreamConfiguration] = [output]
        if setting.hasMicrophone {
            let input = VZVirtioSoundDeviceInputStreamConfiguration()
            input.source = VZHostAudioInputStreamSource()
            streams.append(input)
        }
        sound.streams = streams
        return [sound]
    }
}
