# Stardive

<p align="center">
  <strong>Tell your iPhone what to do, and watch it happen.</strong>
</p>

<p align="center">
  <a href="#getting-started">Getting started</a> ·
  <a href="#runner-and-session-controls">Controls</a> ·
  <a href="#model-setup">Model setup</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#privacy-and-safety">Privacy and safety</a>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache_2.0-blue?style=flat" alt="Apache 2.0 license"></a>
  <a href="#getting-started"><img src="https://img.shields.io/badge/iOS-27%2B-555?style=flat" alt="iOS 27 or newer"></a>
  <a href="#getting-started"><img src="https://img.shields.io/badge/status-experimental-555?style=flat" alt="Experimental"></a>
</p>

---

Stardive is a voice agent that operates an iPhone in real time, running on the phone itself. Say "open the calculator and multiply twelve by twelve" and it taps, types and swipes through your apps while the Dynamic Island shows what it's doing. Think OpenAI's Skydive, for iPhone.

## Features

- **Starts before you finish.** A turn begins two words into your sentence. Safe steps, like opening an app, run at once; typing and anything risky wait for the whole sentence.
- **Model choice.** Start with GPT-6.3 Astra at high reasoning effort or choose a faster model in Setup. Latency and cost depend on the selected route.
- **Acts as the answer streams.** The model replies in plain action lines that run as they arrive, and consecutive taps reach the phone in one request.
- **Interruptible.** Speak to change course. "Stop", "home" and "scroll down" never wait for a model.
- **A countdown before anything risky.** Sending, posting, paying and deleting wait three seconds, with Cancel in the island.
- **Dynamic Island.** See what Stardive heard, cancel a countdown or end the session.
- **No Stardive account.** Provider keys and the runner pairing stay in the iPhone Keychain.

## Getting started

Stardive is built from source and installed with your own developer signing. You need:

- **A Mac with Xcode 27,** signed in with your Apple ID under Xcode → Settings → Accounts.
- **An iPhone on iOS 27** with Developer Mode on (Settings → Privacy & Security → Developer Mode), connected by cable, unlocked and trusting the Mac. Open Xcode → Window → Devices and Simulators once so Xcode prepares it for development.
- **[XcodeGen](https://github.com/yonaskolb/XcodeGen) and `iproxy`:** `brew install xcodegen libusbmuxd`. The scripts use the Python 3 that comes with Xcode, with no extra packages.
- **An [OpenRouter key](https://openrouter.ai/settings/keys)** for the default model. A [Soniox key](https://console.soniox.com/) enables streaming speech recognition. Without it Stardive requests Apple Speech access. Provider charges apply.

Then:

1. **Get the code.**

   ```sh
   git clone https://github.com/DanielOu1208/stardive.git
   cd stardive
   ```

2. **Install and start the runner,** the on-phone service that performs the touches. Find your connected iPhone's **UDID**. The default `Identifier` column shows a CoreDevice UUID that `iproxy` can't use.

   ```sh
   xcrun devicectl list devices --filter "connectionProperties.transportType == 'wired'" \
     --hide-default-columns --columns Name UDID
   ```

   Replace `<udid>` with your iPhone's UDID and `com.yourname` with your own bundle prefix. Keep using this terminal through step 4. The build finds your signing team in the keychain and downloads about 215 MB the first time.

   ```sh
   export STARDIVE_DEVICE='<udid>'
   cd vendor/iCTRL
   ICTRL_BUNDLE_PREFIX=com.yourname.stardive make ipa
   xcrun devicectl device install app --device "$STARDIVE_DEVICE" iCTRLUITests-Runner.ipa
   xcrun devicectl device process launch --device "$STARDIVE_DEVICE" com.yourname.stardive.ictrl.uitests.xctrunner
   cd ../..
   ```

   On the phone, allow its notifications, and Local Network if asked. If iOS says the developer is untrusted, trust it under Settings → General → VPN & Device Management and launch again.

3. **Connect your Mac to the runner.** Forward the runner port (8200) and the app port (8201) over USB, then pair. Long-press the "Authorization Request" notification on the phone and choose Allow if the fingerprint matches the one in your terminal.

   ```sh
   iproxy -s 127.0.0.1 -u "$STARDIVE_DEVICE" 8200:8200 8201:8201 &
   python3 vendor/iCTRL/Scripts/ictrl_rpc.py --host 127.0.0.1:8200 pair --name my-mac
   ```

   If pairing reports `Connection reset by peer`, check that the runner is running and that `STARDIVE_DEVICE` holds the UDID from step 2. Stop any old `iproxy` jobs on these ports before restarting the forward. Even before pairing, `curl --max-time 5 http://127.0.0.1:8200/whoami` should return a `device_id`.

4. **Sign and install the app, then give it your keys.** In `Config/Local.xcconfig`, set `STARDIVE_BUNDLE_PREFIX` to your prefix and `DEVELOPMENT_TEAM` to the team the runner build found.

   ```sh
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   grep DEVELOPMENT_TEAM vendor/iCTRL/Config/Local.xcconfig    # your team
   tools/run_on_phone.sh --setup
   tools/push_keys.sh
   ```

   `--setup` leaves Stardive open with the microphone off. Before running `tools/push_keys.sh`, supply `OPENROUTER_API_KEY` and optionally `SONIOX_API_KEY` through your environment or password manager. The script uses the debug app’s loopback port over USB. Keep keys out of source control.

5. **Choose a model and listen.** Tap the model row or **Setup**, review your choice and tap **Save**. When iCTRL is reachable, tap **Start listening**. Grant microphone access and approve only the pairing request you just initiated for Stardive. This pairing is separate from the Mac’s. Once the app says **Listening**, leave the app and speak.

## Runner and session controls

The **iCTRL runner** is a separate on-device automation service shared by paired clients. The **Stardive session** uses it to carry out instructions. Reachability is the result of the last check on this iPhone, independent of microphone access, pairing and model availability.

| Control | Effect |
|---|---|
| **Start runner** | Opens the installed runner using `ictrl://start`. Return to Stardive if needed. The app checks `/whoami` on loopback port 8200 before showing **Reachable**. The microphone stays off. |
| **Start listening** | Uses the saved model, connects or pairs, then starts speech recognition. The Start Stardive shortcut also needs iCTRL to be reachable. |
| **Cancel startup** | Cancels the pending session, including pairing or speech setup. iOS may still show a permission sheet or pairing notification. Dismiss it and decline any abandoned pairing request. |
| Say **stop** or tap **Cancel action** | Interrupts the current task or countdown. Listening continues. During a countdown the Live Activity prioritizes Cancel. |
| **End session** | Stops listening, cancels pending work and dismisses the Live Activity. iCTRL remains available to other paired clients. |
| **Stop runner** | After confirmation, ends the session and requests shutdown for **all clients**. Pairings survive. Without a pairing, confirm **Stop Server** in the iCTRL notification. |
| **Stop checking** | Ends the wait for verification. A launch or shutdown already sent to iCTRL may still happen. Use the refresh button to check again. |

The paired shutdown uses the [runner’s encrypted `config` call](vendor/iCTRL/iCTRLUITests/iCTRLUITests.swift) with `stop_server: true` once. **Server stopped** requires both an acknowledgement and a subsequent connection refusal. An unpaired `ictrl://stop` only requests on-device confirmation. **Not reachable** or **Status unknown** alone cannot prove termination. If a foreground or manual refresh finds the connection refused, Stardive ends listening. If in doubt, long-press the iCTRL notification and choose **Stop Server**. A touch or group of taps already sent to the runner can still finish.

The launch link requires the runner IPA from step 2. iOS can require an unlock, developer trust or a passcode. A reboot stops the runner and can require reconnecting to Xcode to prepare the device again. If necessary, repeat the launch command in step 2. See [iCTRL launch requirements](vendor/iCTRL/README.md#step-3--launch-the-runner). If the Dynamic Island stays empty, check Live Activities under Settings → Apps → Stardive.

## Model setup

An installation without a saved model selects **GPT-6.3 Astra (high)**. The [OpenRouter model page](https://openrouter.ai/openai/gpt-6.3-astra) and [public catalog](https://openrouter.ai/api/v1/models) list `openai/gpt-6.3-astra`, image input and high effort. The [preset](Core/ActionModels/Sources/ActionModels/Presets.swift) streams chat completions with [`reasoning.effort` set to `high`](https://openrouter.ai/docs/guides/best-practices/reasoning-tokens) and [`provider.require_parameters` enabled](https://openrouter.ai/docs/guides/routing/provider-selection). The 8,192-token cap covers reasoning and output together. High effort can increase latency and cost, including on early calls while you speak.

**Save** stores only a [choice identifier](Core/ActionModels/Sources/ActionModels/ModelChoice.swift) in app preferences. **Cancel** leaves it alone. Change the model between sessions. A missing key, unrecognized saved choice or unavailable Astra route surfaces an error. No other model is substituted. A saved key does not establish account access or available credit.

Choose DeepSeek V4.1 Flash or GPT-6.1 Terra individually, or select **DeepSeek with Terra fallback** for the previous OpenRouter behavior. The direct choices use `CEREBRAS_API_KEY` for Inkling or `GMI_API_KEY` for Terra and Gemini. **Inkling with Terra fallback** uses both keys. Only the two named fallback options can change models, and only before the first action. Cancellation never triggers fallback.

For existing Mac workflows, `tools/run_on_phone.sh` without `--setup` still requests a session and goes Home on success. `STARDIVE_SPEECH=off` selects scripted mode, which keeps the microphone active for background execution without speech recognition. Debug `POST /stop` ends the session only. `GET /status` reports `session_state`, `runner_state`, `model_choice` and the active `model` separately.

## How it works

Soniox or Apple Speech returns words as you say them. The loop reads the screen through the runner (a screenshot and a numbered list of what's on it), and the selected vision model answers with action lines such as `tap 12`, `type "hello"` or `open "Maps"`.

| Folder | What's in it |
|---|---|
| [`App/`](App), [`Widgets/`](Widgets) | The iPhone app and its Live Activity |
| [`Core/AgentLoop/`](Core/AgentLoop) | The turn logic: early start, interruption, the risk check |
| [`Core/ActionModels/`](Core/ActionModels) | The prompt, the streaming parser and the model presets |
| [`Core/RunnerClient/`](Core/RunnerClient) | The encrypted connection to the runner |
| [`Core/SonioxSpeech/`](Core/SonioxSpeech) | Streaming speech recognition |
| [`tools/`](tools) | Scripts for running tasks and timing them from a Mac |
| [`vendor/iCTRL/`](vendor/iCTRL) | The on-phone runner |

### Offline verification

Run the package tests with live suites excluded, then build the app and widget without signing or launching a simulator.

```sh
for package in StardiveProtocol ActionModels AgentLoop RunnerClient SonioxSpeech; do
  swift test --package-path "Core/$package" --skip 'LiveModelTests|LiveRunnerTests|SonioxLiveTests' || exit 1
done
xcodegen generate
xcodebuild -project Stardive.xcodeproj -scheme Stardive -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData \
  -disableAutomaticPackageResolution CODE_SIGNING_ALLOWED=NO build
```

The tests use stub model responses, fake speech sockets and a local mock iCTRL server. They exercise cancellation, late callbacks, countdowns, model selection and runner acknowledgements. Actual URL handoff, permissions, microphone input, Dynamic Island layout and device shutdown require separate on-device verification.

## Privacy and safety

- **A model decides the taps.** It can do anything you can do by touching the phone, it makes mistakes, and text on screen can mislead it. The countdown is a check on control names, not a guarantee. Don't leave it unattended.
- **What leaves the phone.** Speech goes to Soniox when configured. Apple Speech uses on-device recognition when supported and may otherwise contact Apple. Your instructions, screenshots and screen text go through OpenRouter or to the direct providers you select. An explicit fallback may send the same request to a second model.
- **The runner** gives full control of the phone to whoever holds a paired key. Approve only the pairing requests you started.

## Known limits

- The iOS “Automation Running” banner and screen dimming belong to the runner. Ending listening cannot dismiss them. Stardive can request service shutdown but cannot force-quit another app or control iOS’s banner.
- Everything it hears is an instruction, so people talking nearby will interrupt it.
- No sound cues yet, and a locked phone isn't handled.

## License

Stardive's source code uses the [Apache License 2.0](LICENSE). Touch input and screen reading on the phone are provided by [iCTRL](https://github.com/OpenMinis/iCTRL) by OpenMinis, also Apache 2.0, included in `vendor/iCTRL` with one method added for fast grouped taps; see [`vendor/VENDORED.md`](vendor/VENDORED.md). Stardive isn't affiliated with or endorsed by OpenAI.
