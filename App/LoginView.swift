import SwiftUI

/// Device Flow 登录页：显示验证码 + 一键跳转授权页，然后后台轮询 token
struct LoginView: View {
    @EnvironmentObject private var model: AppModel

    @State private var auth: DeviceAuthSession?
    @State private var isRequesting = false
    @State private var errorText: String?
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(.green)
                        .padding(.top, 40)

                    Text("授权长桥 OpenAPI")
                        .font(.title3.weight(.semibold))

                    Text("完成后 App 会自动开始订阅行情")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let auth {
                        VStack(spacing: 14) {
                            Text("在授权页输入此验证码")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Text(auth.userCode)
                                .font(.system(size: 30, weight: .bold, design: .monospaced))
                                .tracking(3)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 22)
                                .padding(.vertical, 13)
                                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                                .textSelection(.enabled)

                            Button {
                                openVerification(auth)
                            } label: {
                                Label("打开授权页", systemImage: "safari.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(.green, in: RoundedRectangle(cornerRadius: 12))
                                    .foregroundStyle(.black)
                            }

                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small).tint(.secondary)
                                Text("等待授权完成…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Button {
                            Task { await requestCode() }
                        } label: {
                            HStack {
                                if isRequesting { ProgressView().tint(.black) }
                                Text(isRequesting ? "获取验证码…" : "获取验证码")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(.green, in: RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(.black)
                        }
                        .disabled(isRequesting)
                    }

                    if let errorText {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 8)
                    }

                    Divider().overlay(Color.white.opacity(0.1)).padding(.vertical, 6)

                    VStack(alignment: .leading, spacing: 6) {
                        Label("提示", systemImage: "info.circle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("• 行情权限需先在长桥 App → 我的 → 行情商店开通 OpenAPI 行情\n• 美股 LV1 通常随账户免费提供\n• 授权有效期约 14 天，到期 App 会自动刷新")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineSpacing(3)
                    }
                    .padding(.horizontal, 4)
                }
                .padding(.horizontal, 26)
                .padding(.bottom, 40)
            }
        }
        .onDisappear { pollTask?.cancel() }
        .task {
            // 进页面就自动申请验证码，省一次点击
            if auth == nil { await requestCode() }
        }
    }

    private func openVerification(_ auth: DeviceAuthSession) {
        if let url = URL(string: auth.verificationURL) {
            UIApplication.shared.open(url)
        }
    }

    private func requestCode() async {
        guard !isRequesting else { return }
        isRequesting = true
        errorText = nil
        do {
            let session = try await model.client.requestDeviceCode()
            auth = session
            isRequesting = false
            openVerification(session)
            startPolling(session)
        } catch {
            isRequesting = false
            errorText = error.localizedDescription
        }
    }

    private func startPolling(_ session: DeviceAuthSession) {
        pollTask?.cancel()
        pollTask = Task {
            do {
                _ = try await model.client.pollForToken(session)
                if !Task.isCancelled {
                    await model.login()
                }
            } catch {
                if !Task.isCancelled {
                    errorText = error.localizedDescription
                    auth = nil
                }
            }
        }
    }
}
