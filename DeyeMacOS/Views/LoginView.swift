import SwiftUI

public struct LoginView: View {
    @ObservedObject var appState: AppState

    @State private var appId: String = ""
    @State private var appSecret: String = ""
    @State private var emailOrUsername: String = ""
    @State private var password: String = ""
    @State private var showSecret: Bool = false
    @State private var selectedCenterId: String = DeyeDataCenter.europe.id
    @State private var customURLText: String = "https://"

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 20) {
                    headerView

                    if let notice = appState.dataCenterFallbackNotice {
                        fallbackNoticeView(notice)
                    }

                    formView

                    if let error = appState.errorMessage {
                        errorBannerView(error)
                    }

                    loginButton

                    securityNoteView
                }
                .padding(24)
                .frame(maxWidth: .infinity)
                .frame(minHeight: proxy.size.height)
            }
        }
        .frame(minWidth: 460, minHeight: 560)
        .onAppear {
            appId = appState.credentials.appId
            appSecret = appState.credentials.appSecret
            emailOrUsername = appState.credentials.emailOrUsername
            password = appState.credentials.password
            selectedCenterId = appState.selectedDataCenter.id
            if appState.selectedDataCenter.isCustom {
                customURLText = appState.selectedDataCenter.apiURL
            }
        }
    }

    // MARK: - Header

    private var headerView: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.orange.opacity(0.8), Color.yellow],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 64, height: 64)
                    .shadow(color: Color.orange.opacity(0.3), radius: 8, x: 0, y: 4)

                Image(systemName: "sun.max.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(.white)
            }

            Text("Deye Cloud Girişi")
                .font(.title2)
                .fontWeight(.bold)

            Text("Deye solar inverter verilerine erişmek için geliştirici ve hesap bilgilerinizi girin.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 400)
        }
    }

    // MARK: - Form

    private var formView: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Data Center Selection
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Veri Merkezi (Data Center)")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Hesabın açıldığı bölge")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Picker("Veri Merkezi", selection: $selectedCenterId) {
                    ForEach(DeyeDataCenter.defaults) { center in
                        Text(center.name).tag(center.id)
                    }
                }
                .pickerStyle(.menu)

                if selectedCenterId == "custom" {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("https://sunucu-adresi.deyecloud.com/v1.0/", text: $customURLText)
                            .textFieldStyle(.roundedBorder)
                        switch customURLValidation {
                        case .success:
                            Text("Deye OpenAPI v1.0 kök URL adresini girin.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        case .failure(let error):
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                Text(error.localizedDescription)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.top, 2)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("App ID")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                TextField("Deye Developer App ID", text: $appId)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("App Secret")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(showSecret ? "Gizle" : "Göster") {
                        showSecret.toggle()
                    }
                    .buttonStyle(.link)
                    .font(.caption2)
                }

                if showSecret {
                    TextField("Deye Developer App Secret", text: $appSecret)
                        .textFieldStyle(.roundedBorder)
                } else {
                    SecureField("Deye Developer App Secret", text: $appSecret)
                        .textFieldStyle(.roundedBorder)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("E-posta veya Kullanıcı Adı")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                TextField("Deye Cloud hesap e-postası", text: $emailOrUsername)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Şifre")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                SecureField("Deye Cloud hesap şifresi", text: $password)
                    .textFieldStyle(.roundedBorder)
            }
        }
        .frame(maxWidth: 380)
    }

    // MARK: - Banners

    private func fallbackNoticeView(_ notice: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(notice)
                .font(.caption)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .frame(maxWidth: 380, alignment: .leading)
        .background(Color.orange.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func errorBannerView(_ error: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .frame(maxWidth: 380, alignment: .leading)
        .background(Color.red.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Actions

    private var loginButton: some View {
        Button {
            let creds = Credentials(
                appId: appId,
                appSecret: appSecret,
                emailOrUsername: emailOrUsername,
                password: password
            )
            appState.credentials = creds

            let targetCenter: DeyeDataCenter
            if selectedCenterId == "custom" {
                switch DeyeDataCenter.makeCustom(from: customURLText) {
                case .success(let center):
                    targetCenter = center
                case .failure(let error):
                    appState.errorMessage = error.localizedDescription
                    return
                }
            } else {
                targetCenter = DeyeDataCenter.defaults.first(where: { $0.id == selectedCenterId }) ?? .europe
            }

            Task {
                await appState.login(dataCenter: targetCenter)
            }
        } label: {
            HStack {
                if appState.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.trailing, 4)
                }
                Text(appState.isLoading ? "Bağlanıyor..." : "Bağlan ve Giriş Yap")
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: 380)
            .padding(.vertical, 4)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(!isFormValid || appState.isLoading)
    }

    private var securityNoteView: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "lock.shield.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Kimlik bilgileriniz macOS Anahtar Zinciri'nde saklanır. Yerel (ad-hoc) derlemelerde uygulama güncellenince yeniden giriş gerekebilir.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var isFormValid: Bool {
        let baseValid = !appId.trimmingCharacters(in: .whitespaces).isEmpty &&
            !appSecret.trimmingCharacters(in: .whitespaces).isEmpty &&
            !emailOrUsername.trimmingCharacters(in: .whitespaces).isEmpty &&
            !password.isEmpty

        if selectedCenterId == "custom" {
            guard case .success = customURLValidation else { return false }
        }
        return baseValid
    }

    private var customURLValidation: Result<URL, DeyeDataCenterValidationError> {
        DeyeDataCenterURLValidator.validate(customURLText)
    }
}
