import Foundation
import WatchConnectivity

final class WatchReceiver: NSObject, WCSessionDelegate {
    static let shared = WatchReceiver()

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        do {
            let transfer = try WatchTransfer.unpack(file.metadata)
            let saved = try PhoneArchive().acceptWatchFile(file.fileURL, transfer: transfer)
            session.transferUserInfo(try transfer.receipt)
            if let saved {
                Task { @MainActor in
                    let library = PhoneLibrary.shared
                    if !library.meetings.contains(where: { $0.id == saved.id }) {
                        library.show(saved)
                    }
                    library.synchronize()
                }
            }
        } catch {
            Task { @MainActor in
                PhoneLibrary.shared.error = "Watch import failed. Keep the original on your watch and retry. \(error.localizedDescription)"
            }
        }
    }
}
