import Foundation

@available(iOS 17.0, *)
enum PetTrialRunner {
    static func failure(_ message: String) -> NSError {
        NSError(domain: "PetTrial", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
