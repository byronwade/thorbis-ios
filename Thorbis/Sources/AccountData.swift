import SwiftUI

// MARK: - Account and data (Paper v2: 67 Account and data). Deleting the account is at its foot, in
// AccountDeletionViews.swift.

/// 67 · Account and data: the person, their data, and the danger zone at the foot.
struct AccountAndDataView: View {
    @EnvironmentObject private var session: SessionController
    @Environment(\.openURL) private var openURL
    @State private var editingProfile = false
    @State private var changingPassword = false

    private var name: String { session.user?.name ?? session.user?.email ?? "Account" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                AccountPageTitle(title: "Account and data")

                AccountGroup(title: "Your account") {
                    Button { editingProfile = true } label: {
                        AccountPersonRow(name: name, email: session.user?.name == nil ? nil : session.user?.email)
                    }
                    .buttonStyle(RowPressStyle())
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Edit your name")
                    .accessibilityIdentifier("account-edit-profile")
                    WellDivider(leading: AccountRow<EmptyView>.dividerInset)
                    Button { changingPassword = true } label: {
                        AccountRow(glyph: .acctKey, title: "Change password")
                    }
                    .buttonStyle(RowPressStyle())
                    .accessibilityIdentifier("account-change-password")
                }
                .padding(.top, 20)

                // Paper 67 also draws Two-step verification and Download my data; the server has
                // neither yet, so they are left out rather than shown as dead rows.
                AccountGroup(title: "Your data") {
                    NavigationLink { PrivacyPermissionsView(payments: PushNotifications.receivesPaymentAlerts(session)).thorbisBackButton() } label: {
                        AccountRow(glyph: .acctPerson, title: "Privacy and permissions", subtitle: "What we collect and why")
                    }
                    .buttonStyle(RowPressStyle())
                    .accessibilityIdentifier("account-privacy")
                    WellDivider(leading: AccountRow<EmptyView>.dividerInset)
                    Button { openURL(LegalLinks.privacy) } label: {
                        AccountRow(symbol: "hand.raised", title: "Privacy policy", subtitle: "Opens thorbis.com")
                    }
                    .buttonStyle(RowPressStyle())
                    .accessibilityIdentifier("account-privacy-policy")
                    WellDivider(leading: AccountRow<EmptyView>.dividerInset)
                    Button { openURL(LegalLinks.terms) } label: {
                        AccountRow(symbol: "doc.text", title: "Terms of service", subtitle: "Opens thorbis.com")
                    }
                    .buttonStyle(RowPressStyle())
                    .accessibilityIdentifier("account-terms")
                }
                .padding(.top, 22)

                AccountDeletionSection(name: name)
                    .padding(.top, 22)
            }
            .padding(.horizontal, 16).padding(.bottom, 32)
        }
        .background(Theme.background.ignoresSafeArea())
        .foregroundStyle(Theme.foreground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $editingProfile) {
            EditProfileSheet(name: session.user?.name ?? "", onSaved: { saved in session.applySavedName(saved) })
        }
        .sheet(isPresented: $changingPassword) {
            ChangePasswordSheet(onChanged: {})
        }
    }
}
