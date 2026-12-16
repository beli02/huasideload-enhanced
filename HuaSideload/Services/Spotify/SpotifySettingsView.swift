import SwiftUI

// Additive Spotify account section inside the existing Features list. No tokens or secrets are
// displayed; sign-in/sign-out are user actions on the phone and the watch stays token-free.
struct SpotifySettingsView: View {
    @ObservedObject var service: SpotifyService
    @ObservedObject private var auth: SpotifyAuthManager

    init(service: SpotifyService) {
        self.service = service
        self.auth = service.auth
    }

    var body: some View {
        Section {
            if !auth.config.isConfigured && !auth.hasStoredTokens {
                Text(L("Spotify Client ID is not configured. Add SPOTIFY_CLIENT_ID to Config/local.env, run ./generate.sh and reinstall the app.",
                       "Spotify Client ID yapılandırılmadı. Config/local.env dosyasına SPOTIFY_CLIENT_ID ekleyin, ./generate.sh çalıştırın ve uygulamayı yeniden kurun."))
                    .font(.callout)
                    .foregroundStyle(.orange)
            } else {
                HStack(spacing: 8) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                    Text(statusLine)
                }
                if auth.state == .signedIn && auth.reauthSoon {
                    Text(L("Refresh token expires after 6 months. Sign in again soon to renew it.",
                           "Yenileme anahtarı 6 ay sonra dolar. Yenilemek için yakında tekrar giriş yapın."))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let error = auth.lastError, !error.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if auth.state == .authorizing {
                    HStack {
                        ProgressView()
                        Text(L("Waiting for Spotify sign-in…", "Spotify girişi bekleniyor…"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button(L("Cancel", "İptal")) { auth.cancelSignIn() }
                } else if auth.isSignedIn {
                    Button(L("Sign out", "Çıkış yap"), role: .destructive) { auth.signOut() }
                } else {
                    Button(L("Sign in with Spotify", "Spotify ile giriş yap")) { auth.signIn() }
                        .disabled(!auth.config.isConfigured)
                }
                Text(L("Usage since launch: ", "Başlatmadan beri kullanım: ") + service.counters.summary + " · Refreshes \(auth.refreshCount)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(L("Spotify", "Spotify"))
        } footer: {
            Text(L("Sign-in uses Spotify Authorization Code + PKCE in your browser; tokens stay in the iPhone Keychain and are never sent to the watch. Personal-tier apps need the owner's Spotify Premium, and playback control needs Spotify open on an active device. Register the redirect URI huasideload-spotify://callback in your Spotify app exactly.",
                   "Giriş, tarayıcıda Spotify Authorization Code + PKCE kullanır; anahtarlar iPhone Anahtar Zinciri'nde kalır ve saate asla gönderilmez. Personal katmanı uygulamaları sahibinin Spotify Premium aboneliğini gerektirir; oynatma denetimi için bir cihazda Spotify açık olmalıdır. Spotify uygulamanızda huasideload-spotify://callback yönlendirme adresini tam olarak kaydedin."))
        }
    }

    private var statusLine: String {
        switch auth.state {
        case .signedIn:
            return L("Signed in", "Giriş yapıldı")
        case .authorizing:
            return L("Signing in…", "Giriş yapılıyor…")
        case .needsReauth:
            return L("Sign-in expired — sign in again", "Giriş süresi doldu — tekrar giriş yapın")
        case .signedOut:
            return L("Not signed in", "Giriş yapılmadı")
        case .error(let message):
            return message
        }
    }

    private var statusColor: Color {
        switch auth.state {
        case .signedIn: return auth.reauthSoon ? .orange : .green
        case .authorizing: return .blue
        case .signedOut: return .gray
        case .needsReauth, .error: return .orange
        }
    }
}
