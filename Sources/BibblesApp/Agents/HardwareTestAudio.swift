#if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import CoreAudio
import Foundation

/// Finds an acoustic test route without changing the system default devices.
enum HardwareTestAudio {
    static func device(scope: AudioObjectPropertyScope) -> AudioDeviceID? {
        var devices = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &devices, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard !ids.isEmpty, AudioObjectGetPropertyData(system, &devices, 0, nil, &size, &ids) == noErr else { return nil }
        return ids.first { id in
            var transport = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                       mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
            var type: UInt32 = 0
            var bytes = UInt32(MemoryLayout.size(ofValue: type))
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope, mElement: 0)
            return AudioObjectGetPropertyData(id, &transport, 0, nil, &bytes, &type) == noErr
                && type == kAudioDeviceTransportTypeBuiltIn
                && AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == noErr && bytes > 0
        }
    }
}
#endif
