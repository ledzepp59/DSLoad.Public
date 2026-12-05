import Foundation
#if os(macOS)
import CoreMediaIO
#else
import CallKit
#endif

/// Détecte un appel en cours, pour mettre les téléchargements en pause (mode nuit).
/// - Mac : une caméra est utilisée par une app (FaceTime, Teams, Zoom, Meet…).
/// - iPhone : un appel téléphonique, FaceTime ou d'une app compatible CallKit (WhatsApp…).
enum CallMonitor {
    static var isInCall: Bool {
        #if os(macOS)
        cameraInUse()
        #else
        callObserver.calls.contains { !$0.hasEnded }
        #endif
    }

    #if os(macOS)
    /// Interroge CoreMediaIO : l'une des caméras tourne-t-elle quelque part ? Aucune image n'est
    /// lue et aucune autorisation n'est nécessaire.
    private static func cameraInUse() -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, &size) == 0, size > 0 else {
            return false
        }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, size, &used, &devices) == 0 else {
            return false
        }
        var running = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard)
        )
        for device in devices {
            var value: UInt32 = 0
            var read: UInt32 = 0
            if CMIOObjectGetPropertyData(device, &running, 0, nil, UInt32(MemoryLayout<UInt32>.size), &read, &value) == 0, value != 0 {
                return true
            }
        }
        return false
    }
    #else
    private static let callObserver = CXCallObserver()
    #endif
}
