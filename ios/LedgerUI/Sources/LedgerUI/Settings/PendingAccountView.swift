import LedgerCore
import SwiftUI

struct PendingAccountView: View {
    let model: LedgerHomeModel
    @State private var form = LoginForm()
    @State private var working = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("本机有尚未同步的数据", systemImage: "lock.icloud")
                        .font(.headline)
                    Text("登录已失效。账本和待上传的图片已锁定保留。请用原账号重新登录，联网后会继续同步。")
                        .foregroundStyle(.secondary)
                }
                Section {
                    TextField("用户名", text: $form.username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("密码", text: $form.password)
                        .textContentType(.password)
                        .submitLabel(.done)
                        .onSubmit(signIn)
                } footer: {
                    if let message { Text(message).foregroundStyle(Color.negative) }
                }
                Section {
                    Button(action: signIn) {
                        HStack {
                            Spacer()
                            if working { ProgressView() }
                            Text(working ? "正在登录…" : "登录并继续同步")
                            Spacer()
                        }
                    }.disabled(form.username.isEmpty || form.password.isEmpty)
                }
            }
            .disabled(working)
            .navigationTitle("重新登录")
        }
    }

    private func signIn() {
        guard !working else { return }
        working = true
        message = nil
        Task {
            defer {
                form.password = ""
                working = false
            }
            do {
                try await model.resumePendingAccount(form)
            } catch {
                message = (error as? TransferFailure)?.message ?? "暂时无法登录。数据已保留，请检查网络后重试。"
            }
        }
    }
}
