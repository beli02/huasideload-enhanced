import Foundation
import AuthenticationServices
import UIKit

// Live foreground web-auth wrapper. Only this file depends on UIKit/AuthenticationServices;
// SpotifyAuthManager and the rest of the Spotify logic stay Foundation/CryptoKit testable.
@MainActor
final class SpotifyWebSessionHandle: SpotifyWebAuthHandle {
    private var cancelHandler: (() -> Void)?

    init(cancelHandler: @escaping () -> Void) {
        self.cancelHandler = cancelHandler
    }

    func cancel() {
        let handler = cancelHandler
        cancelHandler = nil
        handler?()
    }
}

@MainActor
final class SpotifyWebSessionAuthenticator: NSObject, SpotifyWebAuthenticating, ASWebAuthenticationPresentationContextProviding {
    private weak var session: ASWebAuthenticationSession?

    @discardableResult
    func start(url: URL,
               callbackScheme: String,
               completion: @escaping @MainActor (URL?, Error?) -> Void) -> SpotifyWebAuthHandle? {
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callbackURL, error in
            Task { @MainActor in
                completion(callbackURL, error)
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        session.start()
        return SpotifyWebSessionHandle { [weak session] in
            session?.cancel()
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
                return window
            }
        }
        return ASPresentationAnchor()
    }
}
