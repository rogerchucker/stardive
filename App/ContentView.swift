import ActionModels
import AgentLoop
import RunnerClient
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var session: SessionController
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingSetup = false
    @State private var confirmingShutdown = false

    private var runner: RunnerLifecycle { session.runner }
    private var idle: Bool { session.lifecycle.state == .idle }
    private var hasModel: Bool { session.modelChoice.map(session.hasKeys) == true }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    sessionSummary
                    if !session.problem.isEmpty {
                        Label(session.problem, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .textSelection(.enabled)
                    }
                    VStack(spacing: 16) {
                        runnerControls
                        Divider()
                        modelRow
                    }
                    .padding(18)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 22))
                    if !session.utterances.isEmpty {
                        transcript
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .navigationTitle("Stardive")
            .safeAreaInset(edge: .bottom) { sessionControls }
            .toolbar {
                Button("Setup", systemImage: "slider.horizontal.3") { showingSetup = true }
                    .disabled(!idle)
                    .accessibilityIdentifier("setup-button")
            }
            .sheet(isPresented: $showingSetup) { ModelSetupView(selection: session.modelChoice) }
            .onChange(of: session.lifecycle.state) { _, state in
                if state != .idle { showingSetup = false }
            }
            .onChange(of: session.countdown) { _, seconds in
                if seconds != nil { confirmingShutdown = false }
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                session.refreshSetup()
                await session.refreshRunner()
            }
            .onOpenURL { url in
                // Incoming links never start listening or change the runner address.
                guard url.scheme == "stardive", url.host == "runner" else { return }
                Task { await session.refreshRunner() }
            }
            .confirmationDialog("Stop the iCTRL runner?", isPresented: $confirmingShutdown, titleVisibility: .visible) {
                Button("Stop runner", role: .destructive) { Task { await session.stopRunner() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This ends your session and disconnects every client using this runner. Pairings are kept. If unpaired, confirm Stop Server in the iCTRL notification.")
            }
        }
    }

    private var sessionSummary: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(.cyan.opacity(0.09))
                if session.isRunning {
                    Circle()
                        .stroke(.cyan.opacity(0.5), lineWidth: 2)
                        .scaleEffect(0.80 + 0.20 * CGFloat(session.level))
                        .animation(.linear(duration: 0.1), value: session.level)
                    Image(systemName: session.phase.symbol)
                        .foregroundStyle(session.countdown == nil ? Color.cyan : .orange)
                        .contentTransition(.symbolEffect(.replace))
                } else if idle {
                    Image(systemName: "mic.slash").foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.large)
                }
            }
            .frame(width: 86, height: 86)
            .font(.largeTitle)
            .accessibilityHidden(true)
            Text(idle ? "Microphone off" : session.label)
                .font(.title2.bold())
            Text(sessionHint)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private var sessionHint: String {
        switch session.lifecycle.state {
        case .idle:
            if !hasModel { return "Choose a model in Setup and check its API key." }
            if runner.state != .reachable { return "Start the iCTRL runner before you start listening." }
            return "Start listening, then speak in any app."
        case .starting:
            return session.heard.isEmpty ? "Preparing your session…" : session.heard
        case .running:
            if !session.heard.isEmpty { return session.heard }
            return session.label == "Test session" ? "Speech recognition is off." : "Say what you want done."
        case .stopping:
            return "Finishing the session…"
        }
    }

    private var runnerControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "iphone")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("iCTRL runner").font(.headline)
                    Text(runnerStatus)
                        .foregroundStyle(runner.state == .reachable ? Color.green : .secondary)
                        .font(.subheadline)
                }
                Spacer()
                if runner.isBusy || runner.isChecking {
                    ProgressView()
                } else {
                    Button("Refresh runner status", systemImage: "arrow.clockwise") {
                        Task { await session.refreshRunner() }
                    }
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
                }
            }
            if !runner.message.isEmpty {
                Text(runner.message).font(.footnote).foregroundStyle(.secondary)
            }
            if runner.canCancelWait {
                Button("Stop checking") { runner.cancelWait() }
                    .buttonStyle(.bordered)
            } else if !runner.isBusy {
                if runner.state == .reachable {
                    Button(role: .destructive) { confirmingShutdown = true } label: {
                        Label("Stop runner", systemImage: "power")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(runner.isChecking || session.lifecycle.state == .stopping || session.countdown != nil)
                    .accessibilityIdentifier("stop-runner")
                } else {
                    Button { Task { await session.startRunner() } } label: {
                        Label("Start runner", systemImage: "power")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!idle || runner.isChecking)
                    .accessibilityIdentifier("start-runner")
                    Text("Opens the installed runner. After a reboot you may need to reconnect to Xcode.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .controlSize(.large)
    }

    private var runnerStatus: String {
        if runner.isChecking && !runner.isBusy { return "Checking…" }
        switch runner.state {
        case .unknown: return "Status unknown"
        case .unreachable: return "Not reachable"
        case .starting: return "Starting…"
        case .reachable: return "Reachable on this iPhone"
        case .stopping: return "Stopping…"
        case .stopped: return "Server stopped"
        }
    }

    private var modelRow: some View {
        Button { showingSetup = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "cpu").font(.title2).frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.modelChoice?.title ?? "Choose a model")
                        .foregroundStyle(.primary).font(.headline)
                    if let choice = session.modelChoice {
                        Text(choice.providerTitle + (hasModel ? "" : " · Key needed"))
                            .font(.subheadline)
                            .foregroundStyle(hasModel ? Color.secondary : .orange)
                    }
                }
                Spacer()
                if idle { Image(systemName: "chevron.right").foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!idle)
        .accessibilityLabel("Model, \(session.modelChoice?.title ?? "Choose a model")")
        .accessibilityIdentifier("model-setup")
    }

    private var sessionControls: some View {
        VStack(spacing: 10) {
            if let seconds = session.countdown, session.isRunning {
                Button { Task { await session.cancelConfirmation() } } label: {
                    Label("Cancel action (\(seconds))", systemImage: "xmark")
                        .frame(maxWidth: .infinity)
                }
                .tint(.orange)
                .accessibilityIdentifier("cancel-confirmation")
            }
            switch session.lifecycle.state {
            case .idle:
                Button { Task { await session.start() } } label: {
                    Label("Start listening", systemImage: "waveform").frame(maxWidth: .infinity)
                }
                .disabled(!hasModel || runner.state != .reachable || runner.isChecking)
                .accessibilityIdentifier("talk-button")
            case .starting, .running, .stopping:
                Button(role: .destructive) { Task { await session.stop() } } label: {
                    Label(endTitle, systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
                .disabled(session.lifecycle.state == .stopping)
                .accessibilityIdentifier("talk-button")
            }
            Text("Ending the session turns off listening. Stopping iCTRL disconnects all clients.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .font(.headline)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var endTitle: String {
        switch session.lifecycle.state {
        case .starting: "Cancel startup"
        case .stopping: "Ending session…"
        default: "End session"
        }
    }

    private var transcript: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            Text("Recent instructions").font(.headline)
            ForEach(Array(session.utterances.enumerated().reversed()), id: \.offset) { _, text in
                Text(text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}
