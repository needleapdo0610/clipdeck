import Foundation
import LocalAuthentication

/// Authenticates access to locked pinboards with Touch ID and macOS password fallback (#21a).
public enum LocalAuthGate {
    public static func authenticate(reason: String, completion: @escaping (Bool, String?) -> Void) {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            DispatchQueue.main.async {
                completion(false, error?.localizedDescription ?? "Authentication is unavailable on this Mac.")
            }
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, authError in
            DispatchQueue.main.async {
                completion(success, authError?.localizedDescription)
            }
        }
    }
}
