import Foundation
import AVFoundation
import UIKit

/// 后台保活。
///
/// Live Activity 的实时刷新只有两条路：
///  1. APNs push-to-update —— 需要推送证书，免费开发者账号无法申请
///  2. App 在后台保持运行，继续轮询 REST 并 update()
///
/// 免费账号只能走第 2 条。iOS 会在 App 进入后台几十秒后挂起进程，
/// 唯一被系统允许长期驻留的合法通道是「音频」后台模式
/// （Info.plist 的 UIBackgroundModes 含 audio）。
/// 这里循环播放静音音频把进程挂住，行情轮询才能持续。
///
/// 长按灵动岛、下拉通知中心、来电都会**中断音频会话**。三条铁律（真机日志踩出来的）：
///  1. 中断期间调 setActive(true) 必抛 "Session activation failed"，
///     此时不要重试 —— 白费；等中断结束再抢。
///  2. 中断可持续 20~30 秒，且 **.ended 通知不一定送达**。
///     不能只依赖通知，必须有持续看护（watchdog）周期恢复。
///  3. 千万别像早期版本那样只重试 7 秒就放弃 ——
///     那会让 App 被挂起，灵动岛彻底停止刷新。
///
/// 代价：耗电明显增加。因此做成开关，由用户决定是否常驻。
@MainActor
final class BackgroundKeepAlive {
    static let shared = BackgroundKeepAlive()

    private var player: AVAudioPlayer?
    private var observer: NSObjectProtocol?
    private var watchdog: Task<Void, Never>?
    private(set) var isActive = false
    /// 用户是否希望保活（受开关控制）
    private var wantsActive = false
    /// 当前是否处于音频中断期（长按/来电）
    private var isInterrupted = false

    /// 音频中断时申请的后台宽限任务：音频被中断后系统可能很快挂起 app，
    /// watchdog 的 Task 就没机会跑了。beginBackgroundTask 能多争取 ~30 秒，
    /// 正好覆盖 20~30 秒的中断恢复窗口。
    private var recoveryTask: UIBackgroundTaskIdentifier = .invalid

    /// 连续 N 个看护周期都抢不回来 → 判定保活彻底失效
    private var failedCycles = 0
    /// 保活彻底失效时的回调（由 AppModel 处理，比如结束灵动岛避免显示假数据）
    var onUnrecoverable: (() -> Void)?

    /// 看护周期：每 5 秒尝试一次恢复。
    private static let watchdogInterval: UInt64 = 5_000_000_000
    /// 连续 6 个周期（约 30 秒）抢不回来，就认定保活失效
    private static let unrecoverableCycles = 6

    /// 生成 1 秒静音 PCM 数据（避免引入音频资源文件）
    private func silentWAV() -> Data? {
        let sampleRate = 8000
        let duration = 1
        let sampleCount = sampleRate * duration
        let dataSize = sampleCount * 2   // 16-bit mono

        var d = Data()
        func append<T: FixedWidthInteger>(_ v: T) {
            withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
        }

        d.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + dataSize))
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16))              // fmt chunk size
        append(UInt16(1))               // PCM
        append(UInt16(1))               // mono
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))  // byte rate
        append(UInt16(2))               // block align
        append(UInt16(16))              // bits per sample
        d.append(contentsOf: Array("data".utf8))
        append(UInt32(dataSize))
        d.append(Data(count: dataSize)) // 全 0 = 静音

        return d
    }

    private func installObservers() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }

            Task { @MainActor in
                switch type {
                case .began:
                    IslandLog.info("音频会话被中断（长按灵动岛/来电等）")
                    self.isInterrupted = true
                    self.isActive = false
                    self.beginRecoveryWindow()
                case .ended:
                    IslandLog.info("音频中断结束，立即尝试恢复")
                    self.isInterrupted = false
                    self.tryActivate()
                @unknown default:
                    break
                }
            }
        }
    }

    /// 开始后台保活
    func start() {
        wantsActive = true
        installObservers()
        startWatchdog()
        tryActivate()
    }

    /// 尝试激活。失败不设上限、不放弃 —— 由看护循环持续重试。
    private func tryActivate() {
        guard wantsActive, !isActive else { return }
        guard let wav = silentWAV() else { return }

        // 先试带 .mixWithOthers 的混音模式。
        // 实测不加这个选项时，进后台调 setActive(true) 常常直接
        // "Session activation failed"（要求独占会话，系统不放行）。
        // 混音模式虽然优先级低、更易被长按音效顶掉，但至少能激活成功；
        // 被顶掉后由看护循环重新抢，比完全激不活强得多。
        if activateSession(options: [.mixWithOthers], wav: wav) { return }
        // 兜底：换不带选项的方式再试一次
        if activateSession(options: [], wav: wav) { return }
    }

    private func activateSession(options: AVAudioSession.CategoryOptions, wav: Data) -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: options)
            try session.setActive(true)

            let p = try AVAudioPlayer(data: wav)
            p.numberOfLoops = -1
            p.volume = 0
            p.prepareToPlay()
            guard p.play() else { return false }

            player = p
            isActive = true
            failedCycles = 0
            endRecoveryWindow()
            IslandLog.info("后台保活已启动（options=\(options.rawValue)）")
            return true
        } catch {
            isActive = false
            isInterrupted = false
            IslandLog.error("保活激活失败(options=\(options.rawValue)): \(error.localizedDescription)")
            return false
        }
    }

    /// 持续看护：每 5 秒检查，掉线就抢回来。
    /// 这是长按后能恢复的关键 —— 不能依赖一次性重试或 .ended 通知。
    private func startWatchdog() {
        guard watchdog == nil else { return }
        watchdog = Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: Self.watchdogInterval)
                guard !Task.isCancelled else { return }
                guard let self else { return }
                guard self.wantsActive else { return }

                // 光看 isActive 还不够：长按灵动岛后系统可能把 AVAudioPlayer 悄悄暂停，
                // 却不发 .began 通知 → isActive 还是 true → 看护永远不重试
                // → app 被挂起 → 价格不动。这里再确认播放器真的还在播。
                if self.isActive, let p = self.player, !p.isPlaying {
                    IslandLog.info("看护：播放器已停但 isActive=true，强制重启保活")
                    self.isActive = false
                    self.player = nil
                }

                if !self.isActive {
                    self.beginRecoveryWindow()
                    self.failedCycles += 1
                    IslandLog.info("看护：保活掉线，尝试恢复（第 \(self.failedCycles) 次）")
                    self.isInterrupted = false
                    self.tryActivate()

                    // 旧逻辑：连续 6 次（~30 秒）抢不回来就 onUnrecoverable → 结束灵动岛。
                    // 实测长按灵动岛后音频会话要 20~30 秒才还回来，很容误触发 → 岛还在旧价。
                    // 现在不放弃：只要用户还要保活就继续试（失败只打日志，不留假数据）。
                    if self.failedCycles >= Self.unrecoverableCycles, !self.isActive {
                        IslandLog.error("保活仍被占用（连续 \(self.failedCycles) 次），继续重试…")
                        self.failedCycles = 0
                    }
                } else {
                    self.failedCycles = 0
                }
            }
        }
    }

    /// 音频中断时申请后台宽限时间（~30 秒），让 watchdog 有机会继续重试；
    /// 不申请的话音频一断可能立刻被挂起，后续重试根本没机会执行。
    private func beginRecoveryWindow() {
        guard recoveryTask == .invalid else { return }
        recoveryTask = UIApplication.shared.beginBackgroundTask(withName: "island.keepalive.recovery") { [weak self] in
            Task { @MainActor in
                IslandLog.info("保活恢复宽限时间用完")
                self?.endRecoveryWindow()
            }
        }
        if recoveryTask != .invalid {
            IslandLog.info("申请后台恢复宽限时间（beginBackgroundTask）")
        }
    }

    private func endRecoveryWindow() {
        guard recoveryTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(recoveryTask)
        recoveryTask = .invalid
    }

    /// 中断后恢复（供外部轮询调用）
    func restartIfNeeded() {
        tryActivate()
    }

    func stop() {
        wantsActive = false
        watchdog?.cancel()
        watchdog = nil
        let wasActive = isActive
        player?.stop()
        player = nil
        isActive = false
        failedCycles = 0
        endRecoveryWindow()
        IslandLog.info("后台保活已停止")
        if wasActive {
            try? AVAudioSession.sharedInstance().setActive(false,
                                                           options: [.notifyOthersOnDeactivation])
        }
    }
}
