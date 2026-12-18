import SwiftUI
import Combine

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var newSymbol = ""
    @State private var showLogoutConfirm = false
    @State private var selectedSymbol: String?
    @State private var editMode: EditMode = .inactive
    /// 让「当前交易时段」标签随时间自己刷新（之前只有行情变化才会重算 body，
    /// 休市期间不轮询 → 时段标签就一直停在旧时段）
    @State private var clock = Date()

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                List {
                    headerSection
                    if model.isLoggedIn {
                        liveActivitySection
                        primarySection
                        othersSection
                        addSection
                    } else {
                        loginSection
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.editMode, $editMode)
            }
            .navigationTitle("长桥岛")
            .navigationBarTitleDisplayMode(.inline)
            .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { now in
                clock = now
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if model.isLoggedIn {
                        Menu {
                            Button(editMode == .active ? "完成排序" : "拖动排序") {
                                withAnimation {
                                    editMode = (editMode == .active) ? .inactive : .active
                                }
                            }
                            Button("重新订阅") { Task { await model.restartSubscription() } }
                            Button("退出登录", role: .destructive) { showLogoutConfirm = true }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .confirmationDialog("确定退出登录？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
                Button("退出", role: .destructive) { model.logout() }
                Button("取消", role: .cancel) {}
            }
            .sheet(isPresented: $model.showingLogin) {
                LoginView()
                    .environmentObject(model)
                    .interactiveDismissDisabled()
            }
            .sheet(item: Binding(
                get: { selectedSymbol.map { SymbolBox(symbol: $0) } },
                set: { selectedSymbol = $0?.symbol }
            )) { box in
                QuoteDetailView(symbol: box.symbol)
                    .environmentObject(model)
            }
            .overlay(alignment: .bottom) {
                if let toast = model.toast {
                    Text(toast)
                        .font(.footnote)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 20)
                        .onAppear {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                                withAnimation { model.toast = nil }
                            }
                        }
                }
            }
        }
    }

    // MARK: - 连接状态

    private var headerSection: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
            Text(statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            // 当前交易时段（按 23×5 规则，自动跟随夏令时）
            let phase = MarketCalendar.phase(at: clock)
            Text(phase.rawValue)
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(phaseColor(phase).opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(phaseColor(phase))
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func phaseColor(_ phase: MarketCalendar.Phase) -> Color {
        switch phase {
        case .regular: return QuoteColor.up
        case .overnight: return Color(red: 0.55, green: 0.55, blue: 1.0)
        case .preMarket, .postMarket: return .orange
        case .weekend: return .gray
        }
    }

    private var statusColor: Color {
        if !model.isLoggedIn { return .orange }
        if model.client.lastError != nil { return .red }
        return model.isConnected ? .green : .yellow
    }

    private var statusText: String {
        if model.bootstrapping { return "初始化…" }
        if !model.isLoggedIn { return "未登录" }
        if let err = model.client.lastError { return err }
        return model.isConnected ? "行情推送已连接" : "正在连接…"
    }

    // MARK: - 登录引导

    private var loginSection: some View {
        VStack(spacing: 14) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.system(size: 40))
                .foregroundStyle(QuoteColor.up)
            Text("连接长桥账号")
                .font(.headline)
            Text("完成一次授权即可订阅美股实时行情并显示在灵动岛")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                model.showingLogin = true
            } label: {
                Text("立即登录")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(QuoteColor.up, in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.white)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    // MARK: - 灵动岛开关

    private var liveActivitySection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.black)
                        .frame(width: 58, height: 34)
                        .overlay(
                            Capsule()
                                .fill(Color.white.opacity(0.14))
                                .frame(width: 38, height: 13)
                        )
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("灵动岛实时行情")
                        .font(.subheadline.weight(.semibold))
                    Text(model.liveActivityOn ? "已开启 · 显示第一行标的" : "开启后在灵动岛显示代码与实时价")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { model.liveActivityOn },
                    set: { on in
                        if on {
                            Task { await model.startLiveActivity() }
                        } else {
                            model.stopLiveActivity()
                        }
                    }
                ))
                .labelsHidden()
                .tint(QuoteColor.up)
            }

            // 后台保活：没有它，锁屏后灵动岛就不刷新
            if model.liveActivityOn {
                Divider().overlay(Color.white.opacity(0.08)).padding(.vertical, 10)

                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("后台持续刷新")
                            .font(.subheadline.weight(.semibold))
                        Text(model.keepAliveEnabled
                             ? "锁屏/切走后继续更新（会多耗电）"
                             : "锁屏后停止更新，价格会停在最后值")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.keepAliveEnabled },
                        set: { model.setKeepAliveEnabled($0) }
                    ))
                    .labelsHidden()
                    .tint(QuoteColor.up)
                }

                Divider().overlay(Color.white.opacity(0.08)).padding(.vertical, 10)

                // 推送频率：用户自己权衡实时性 vs 耗电
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("推送频率")
                            .font(.subheadline.weight(.semibold))
                        Text("越短越接近实时，但更费电")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu {
                        ForEach(AppModel.intervalChoices, id: \.seconds) { choice in
                            Button {
                                model.setUpdateInterval(choice.seconds)
                            } label: {
                                if abs(model.islandUpdateInterval - choice.seconds) < 0.1 {
                                    Label(choice.label, systemImage: "checkmark")
                                } else {
                                    Text(choice.label)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(intervalLabel(model.islandUpdateInterval))
                                .font(.system(size: 13, weight: .semibold))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9))
                        }
                        .foregroundStyle(QuoteColor.up)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(QuoteColor.up.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    // MARK: - 主标的（灵动岛显示的那只）

    private var primarySection: some View {
        Group {
            if let main = model.primaryQuote {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 9))
                            .foregroundStyle(QuoteColor.up)
                        Text("灵动岛显示")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }

                    MainQuoteCard(
                        quote: main,
                        intraday: model.intraday[main.symbol] ?? []
                    )
                    .onTapGesture { selectedSymbol = main.symbol }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
            }
        }
    }

    // MARK: - 全部标的（可拖动排序）

    private var othersSection: some View {
        Group {
            if model.watchlist.symbols.count > 1 {
                Section {
                    ForEach(Array(model.watchlist.symbols.enumerated()), id: \.element) { idx, symbol in
                        quoteRow(symbol, index: idx)
                            .listRowBackground(Color.white.opacity(0.05))
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
                    }
                    .onMove { source, dest in
                        model.moveSymbol(from: source, to: dest)
                    }
                } header: {
                    Text(editMode == .active
                         ? "拖动调整顺序，第一行决定灵动岛显示"
                         : "全部标的（右上角可拖动排序）")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                }
            }
        }
    }

    private func quoteRow(_ symbol: String, index: Int) -> some View {
        let snap = model.quotes[symbol]
        let isPrimary = index == 0

        return HStack(spacing: 10) {
            if isPrimary {
                Image(systemName: "1.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(QuoteColor.up)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(snap?.ticker ?? symbol.split(separator: ".").first.map(String.init) ?? symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                if let snap, snap.session != 0 {
                    Text(snap.sessionLabel)
                        .font(.system(size: 8, weight: .bold))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.2), in: RoundedRectangle(cornerRadius: 3))
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(snap?.priceText ?? "—")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                if let snap {
                    Text(snap.changeText)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(QuoteColor.forChange(snap.change))
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { selectedSymbol = symbol }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                model.removeSymbol(symbol)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    // MARK: - 添加标的

    private var addSection: some View {
        HStack(spacing: 10) {
            TextField("代码，如 NVDA / 700.HK", text: $newSymbol)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))

            Button {
                model.addSymbol(newSymbol)
                newSymbol = ""
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: 42, height: 42)
                    .background(QuoteColor.up, in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(.white)
            }
            .disabled(newSymbol.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.vertical, 8)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

/// sheet(item:) 需要 Identifiable
struct SymbolBox: Identifiable {
    let symbol: String
    var id: String { symbol }
}
