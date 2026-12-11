import SwiftUI
import UIKit

/// Signing in: first with a phone (PhoneSignInPanel: a QR and a code, approved on the phone), and
/// email and password one press away. `onSignedIn` runs after the session is stored and before the
/// screen closes. Menu goes back without signing in.
struct SignInView: View {
    let onSignedIn: () async -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var email = ""
    @State private var password = ""
    @State private var busy = false
    @State private var errorLine: String?
    @State private var withPassword = false
    /// Said over the password form when phone sign-in could not start.
    @State private var phoneNote: String?
    @State private var code = ""
    /// Shown once the password or the phone went through for an account with an authenticator, or
    /// on opening when a signed-in account still owes its code (Account's "Finish two-step sign-in").
    @State private var askCode = false
    /// The password request in flight (2026-12-11): Menu cancels it, so a reply that arrives after
    /// the viewer has left cannot sign them in.
    @State private var passwordTask: Task<Void, Never>?

    private var codeOwed: Bool { model.auth.isSignedIn && model.auth.pendingFactorId != nil }

    var body: some View {
        ZStack {
            palette.ground.ignoresSafeArea()
            if askCode {
                codeForm
            } else if withPassword {
                passwordForm
            } else {
                PhoneSignInPanel(signedIn: {
                    if codeOwed { askCode = true } else { await finish() }
                }, usePassword: { unavailable in
                    phoneNote = unavailable ? "Signing in with a phone is not available right now." : nil
                    withPassword = true
                })
                .padding(KJLayout.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .foregroundStyle(palette.ink)
        .onChange(of: errorLine) { _, line in
            if let line { UIAccessibility.post(notification: .announcement, argument: line) }
        }
        .onAppear { if codeOwed { askCode = true } }
        // During the code step the viewer is signed in already: leaving is "Not now".
        .onExitCommand { if askCode { if !busy { Task { await finish() } } } else { passwordTask?.cancel(); dismiss() } }
    }

    private var passwordForm: some View {
            VStack(alignment: .leading, spacing: 32) {
                Text("Khajistan account")
                    .kjDisplay(KJType.headline, tracking: -0.055)
                Text("The email and password you use on the website.")
                    .kjBody()
                HouseInputField("Email", text: email) {
                    // username + password is the pair AutoFill looks for: an iPhone offering
                    // the Apple TV keyboard can then fill the saved Khajistan login.
                    TextField("", text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                HouseInputField("Password", text: password, secure: true) {
                    SecureField("", text: $password)
                        .textContentType(.password)
                }
                // Always focusable: a dimmed button that focus skipped gave no reason. A press with
                // a field empty says which.
                Button(kicker: "Sign in") {
                    if email.isEmpty || password.isEmpty {
                        errorLine = email.isEmpty ? "Type the email first." : "Type the password first."
                    } else {
                        passwordTask = Task { await submit() }
                    }
                }
                .buttonStyle(HouseButtonStyle())
                .padding(.leading, -26)
                .disabled(busy)
                if let line = errorLine {
                    Text(line).kjBody()
                }
                if let phoneNote {
                    Text(phoneNote).kjSmall(faint: true).accessibilityIdentifier("tvSignInPhoneNote")
                } else {
                    Button(kicker: "Sign in with your phone instead") { withPassword = false }
                        .buttonStyle(HouseButtonStyle())
                        .padding(.leading, -26)
                        // Not while the password is out: its answer would land on the other panel.
                        .disabled(busy)
                        .accessibilityIdentifier("tvSignInUsePhone")
                }
            }
            .kjBody()
            .padding(KJLayout.inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func submit() async {
        busy = true
        errorLine = nil
        do {
            try await model.auth.signIn(
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password
            )
            if Task.isCancelled { busy = false; return }
            if codeOwed { askCode = true } else { await finish() }
        } catch {
            if Task.isCancelled { busy = false; return }
            errorLine = message(for: error)
        }
        busy = false
    }

    private func finish() async {
        await onSignedIn()
        dismiss()
    }

    /// kj-mfa.js's words: the code from the authenticator finishes the sign-in.
    private var codeForm: some View {
        VStack(alignment: .leading, spacing: 32) {
            Text("Two-step sign-in")
                .kjDisplay(KJType.headline, tracking: -0.055)
            Text("Enter the six-digit code from your authenticator to finish signing in.")
                .kjBody()
            HouseInputField("Six-digit code", text: code) {
                TextField("", text: $code)
                    .textContentType(.oneTimeCode)
                    .keyboardType(.numberPad)
                    .accessibilityIdentifier("tvSignInCode")
            }
            Button(kicker: "Finish signing in") {
                Task { await submitCode() }
            }
            .buttonStyle(HouseButtonStyle())
            .padding(.leading, -26)
            .disabled(busy)
            if let line = errorLine {
                Text(line).kjBody()
            }
            // Signed in already, at the lower level: everything but staff films works.
            Button(kicker: "Not now") { Task { await finish() } }
                .buttonStyle(HouseButtonStyle())
                .padding(.leading, -26)
                .disabled(busy)
        }
        .kjBody()
        .padding(KJLayout.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func submitCode() async {
        busy = true
        errorLine = nil
        do {
            try await model.auth.verifyCode(code)
            await finish()
        } catch {
            code = ""
            errorLine = message(for: error)
            // Signed out under it: the password form, which shows the reason; the phone panel does not.
            if !codeOwed { askCode = false; withPassword = true }
        }
        busy = false
    }

    private func message(for error: Error) -> String {
        guard let failure = error as? AuthError else { return error.localizedDescription }
        switch failure {
        case .server(let text): return text
        case .anonymous: return "This account cannot watch Khajistan Transmission."
        default: return "Sign-in failed. Check the email and password and try again."
        }
    }
}

/// The house text field, used wherever the app asks for text: the label as a kicker, the entry in
/// body type, and one 2pt rule under it. The rule is the only border the house allows, because a
/// viewer must see where to aim. Focus is the band plate, as on a button.
struct HouseInputField<Entry: View>: View {
    let label: String
    private let shown: String
    /// Said in faint type while the field is empty: what to type.
    private let hint: String?
    private let entry: Entry
    @Environment(\.palette) private var palette
    @FocusState private var isFocused: Bool

    /// `entry` is the TextField or SecureField itself, with its own title left empty: the kicker is
    /// the label, and a title would print as a second one inside the field. `text` is what it
    /// holds, drawn by this view; `secure` draws it as bullets.
    init(_ label: String, text: String, secure: Bool = false, hint: String? = nil, @ViewBuilder entry: () -> Entry) {
        self.label = label
        self.hint = text.isEmpty ? hint : nil
        self.shown = secure ? String(repeating: "\u{2022}", count: text.count) : text
        self.entry = entry()
    }

    var body: some View {
        let ink = isFocused ? palette.onFocus : palette.ink
        VStack(alignment: .leading, spacing: 10) {
            Kicker(label, color: isFocused ? palette.onFocus : nil)
                .accessibilityHidden(true)
            // tvOS draws the field as a pill that turns white under focus, and neither the focus
            // effect nor UITextField's appearance takes it away. So the field is kept, focusable
            // and selectable, nearly transparent (UIKit stops focusing a view below 0.01) and
            // covered, and its text is drawn over it in the house ink.
            entry
                .textFieldStyle(.plain)
                .focusEffectDisabled()
                .kjBody()
                .opacity(0.02)
                .focused($isFocused)
                .accessibilityLabel(label)
                .overlay(alignment: .leading) {
                    // Opaque, in the colour under it, so what is left of the pill does not show.
                    Text(hint ?? shown)
                        .kjBody()
                        // The hint is the skin's faint tone, or the focus plate's.
                        .foregroundStyle(hint == nil ? ink : (isFocused ? palette.onFocus.opacity(0.85) : palette.faint))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .background(isFocused ? palette.focusPlate : palette.ground)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 12)
            Rectangle()
                .fill(ink)
                .frame(height: 2)
        }
        .padding(EdgeInsets(top: 12, leading: 26, bottom: 12, trailing: 26))
        .frame(maxWidth: 900, alignment: .leading)
        .background(isFocused ? palette.focusPlate : Color.clear)
        // The plate's padding is pulled back so the label and the entry sit on the page margin.
        .padding(.leading, -26)
    }
}
