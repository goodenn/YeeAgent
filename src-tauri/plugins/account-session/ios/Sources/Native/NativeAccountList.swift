import SwiftUI

@MainActor
struct NativeAccountList: View {
  typealias Summary = NativeAccountBridge.Summary
  @ObservedObject var model: NativeAccountListModel
  let manage: () -> Void
  let leave: () -> Void
  @State private var explainManager = false
  private let text = AccountSessionLanguage.text
  private let jade = Color(red: 0.10, green: 0.49, blue: 0.39)

  init(model: NativeAccountListModel, manage: @escaping () -> Void, leave: @escaping () -> Void) {
    self.model = model
    self.manage = manage
    self.leave = leave
  }

  var body: some View {
    NavigationStack {
      List {
        switch model.state {
        case .loading:
          ProgressView(text("正在读取本机账号…", "Reading accounts…"))
            .frame(maxWidth: .infinity).padding(.vertical, 36)
        case .failed(let reason):
          ContentUnavailableView {
            Label(text("暂时无法读取账号", "Accounts unavailable"), systemImage: "exclamationmark.triangle")
          } description: {
            Text(errorText(reason))
          } actions: {
            Button(text("重试", "Retry")) { model.start() }.buttonStyle(.borderedProminent)
          }
        case .loaded(let rows, let initial, let changed):
          overview(rows, initial: initial, changed: changed)
          if rows.isEmpty {
            ContentUnavailableView(text("还没有账号", "No accounts yet"), systemImage: "person.crop.circle.badge.plus",
              description: Text(text("前往原管理页添加账号。", "Add an account in the original manager.")))
          } else {
            let groups = Dictionary(grouping: rows, by: \.providerId)
            ForEach(groups.keys.sorted(), id: \.self) { provider in
              let accounts = groups[provider] ?? []
              Section {
                ForEach(accounts.indices, id: \.self) { index in
                  row(accounts[index], index: index + 1)
                }
              } header: {
                HStack {
                  Text(platform(provider)).font(.headline).textCase(nil)
                  Spacer()
                  Text(String(accounts.count)).monospacedDigit()
                }
              }
            }
          }
        }
        Section {
          Button(action: leave) {
            Label(text("关闭原生预览，返回原管理页", "Disable preview and return to manager"), systemImage: "arrow.uturn.backward")
          }
        } footer: {
          Text(text("这里只读。切换账号、聊天和设置请使用原管理页。", "Read only. Use the original manager to switch accounts, chat or change settings."))
        }
      }
      .listStyle(.insetGrouped)
      .navigationTitle(text("账号概览", "Accounts"))
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button(text("管理", "Manage")) { explainManager = true }
        }
      }
      .alert(text("临时前往原管理页", "Open original manager"), isPresented: $explainManager) {
        Button(text("继续", "Continue"), action: manage)
        Button(text("取消", "Cancel"), role: .cancel) {}
      } message: {
        Text(text("在原管理页用两指长按一秒返回概览。操作期间保持同一订阅。", "Hold two fingers on the manager for one second to return. Live updates stay connected."))
      }
    }
    .tint(jade)
  }

  private func overview(_ rows: [Summary], initial: UInt64, changed: UInt64?) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Label(text("原生预览 · 只读", "Native preview · Read only"), systemImage: "lock.shield")
        .font(.subheadline.weight(.medium))
      HStack(spacing: 28) {
        metric(rows.count, text("账号", "Accounts"))
        metric(rows.filter { $0.authState == .authenticated }.count, text("已登录", "Signed in"))
        metric(rows.filter(\.paused).count, text("安全暂停", "Paused"))
      }
      Divider().overlay(.white.opacity(0.35))
      VStack(alignment: .leading, spacing: 5) {
        Label(text("首次读取", "Initial read") + " · v\(initial)", systemImage: "checkmark.circle")
        if let changed {
          Label(text("收到状态变化", "Change received") + " · v\(changed)", systemImage: "bolt.fill")
        } else {
          Label(text("等待账号变化", "Waiting for changes"), systemImage: "waveform.path")
        }
      }.font(.footnote).monospacedDigit()
    }
    .padding(.vertical, 6).foregroundStyle(.white)
    .listRowBackground(LinearGradient(colors: [Color(red: 0.06, green: 0.29, blue: 0.27),
      Color(red: 0.09, green: 0.41, blue: 0.33)], startPoint: .topLeading, endPoint: .bottomTrailing))
  }

  private func metric(_ value: Int, _ title: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(String(value)).font(.title.bold()).monospacedDigit()
      Text(title).font(.caption)
    }
  }

  private func row(_ account: Summary, index: Int) -> some View {
    HStack(spacing: 12) {
      Image(systemName: account.paused ? "pause.circle.fill" : "person.crop.circle.fill")
        .font(.title).foregroundStyle(account.paused ? Color.orange : jade)
      VStack(alignment: .leading, spacing: 5) {
        Text(text("账号 ", "Account ") + String(index) + "  ·  •••• " + String(account.uuid.uuidString.suffix(4)))
          .font(.body.weight(.medium)).monospacedDigit()
        HStack {
          Text(login(account.authState)).foregroundStyle(.secondary)
          if account.paused { Text(text("安全暂停", "Paused")).foregroundStyle(.orange) }
        }.font(.footnote)
      }
      Spacer(minLength: 0)
      if account.active {
        Text(text("当前", "Active")).font(.caption.bold()).foregroundStyle(jade)
          .padding(.horizontal, 9).padding(.vertical, 5).background(jade.opacity(0.12), in: Capsule())
      }
    }.padding(.vertical, 4).accessibilityElement(children: .combine)
  }

  private func platform(_ id: String) -> String {
    switch id {
    case "muse": return "Muse"
    case "dot": return "ChatGPT Dot"
    case "cue": return "Cue"
    case "xiaodou": return text("小豆", "Xiaodou")
    case "hark": return "Hark"
    case "gemini": return "Gemini"
    case "grok": return "Grok"
    case "instinct": return "Instinct"
    default: return text("其他平台", "Other platform")
    }
  }

  private func login(_ state: Summary.AuthState) -> String {
    switch state {
    case .authenticated: return text("已登录", "Signed in")
    case .loggedOut: return text("已退出", "Signed out")
    case .unknown: return text("登录待确认", "Sign-in unverified")
    }
  }

  private func errorText(_ reason: NativeAccountBridge.Failure) -> String {
    switch reason {
    case .storage: return text("本机存储暂不可用。", "Local storage is unavailable.")
    case .unauthorized: return text("读取未获授权。", "Access was denied.")
    case .invalidData: return text("无法识别账号摘要。", "The account summary was invalid.")
    case .timeout: return text("连接超时，请重试或返回原管理页。", "Connection timed out. Retry or return to the manager.")
    default: return text("连接已中断，请重试。", "Connection lost. Please retry.")
    }
  }
}
