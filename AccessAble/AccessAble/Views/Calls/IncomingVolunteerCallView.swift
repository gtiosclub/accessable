import LiveKit
import SwiftUI

struct IncomingVolunteerCallView: View {
    let model: IncomingCallViewModel
    let video: any VideoCallSession
    /// The volunteer, for their picture in the corner while their camera is off.
    var myID: String?
    var myName = "You"
    @AccessibilityFocusState private var acceptFocused: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    @State private var connectedAt: Date?
    @State private var videoIsBright = false
    @State private var controlsFolded = false

    var body: some View {
        Group {
            if model.phase == .ringing || model.phase == .idle {
                ringingBanner
                    .transition(.opacity)
            } else {
                activeCall
                    .transition(.opacity.combined(with: .scale(scale: 1.04)))
            }
        }
        .animation(.easeInOut(duration: 0.35), value: model.phase == .ringing || model.phase == .idle)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) {
            if model.phase == .ringing { model.decline() } else { model.endCall() }
        }
        .onChange(of: model.phase) { _, phase in
            if phase == .connected, connectedAt == nil { connectedAt = .now }
            if voiceOverEnabled, phase == .accepting || phase == .connecting {
                AccessibilityNotification.Announcement(title).post()
            }
        }
        .onChange(of: model.isMuted) { _, muted in
            if voiceOverEnabled, model.phase == .connected {
                AccessibilityNotification.Announcement(muted ? "Microphone muted" : "Microphone on").post()
            }
        }
        .task(id: model.call?.id) {
            acceptFocused = true
            // Let focus settle, then announce the name once, not on every heartbeat/re-render.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            model.announceIncomingCall()
        }
    }

    /// FaceTime-style: the caller grows in over the blurred home screen, the buttons rise up.
    private var ringingBanner: some View {
        IncomingCallScreen(
            name: model.call?.callerFirstName ?? "Caller",
            accessibilityLabel: title,
            acceptHint: "Answers the call and connects your microphone",
            declineHint: "Declines this call and returns to volunteer home",
            accept: { model.accept() },
            decline: { model.decline() },
            acceptFocus: $acceptFocused
        )
    }

    /// The caller's camera full screen, their name at the top, the volunteer's own face or picture
    /// in the corner, controls down the right.
    private var activeCall: some View {
        let name = model.call?.callerFirstName ?? "Caller"
        let connected = model.phase == .connected
        let session = video as? LiveKitVideoCallSession
        return ZStack {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                CallVideoBackground(
                    track: connected ? session?.remoteVideoTrack : nil,
                    label: "Live video from the caller's camera",
                    isBright: $videoIsBright)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    CallTitleBlock(name: name,
                                   status: connected ? nil : (model.phase == .calling ? "Calling…" : "Connecting…"),
                                   connectedSince: connected ? connectedAt : nil)
                    Spacer(minLength: 8)
                    if connected {
                        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                            CallPictureInPicture(track: model.isCameraOn ? session?.localVideoTrack : nil,
                                                 userID: myID, name: myName)
                        }
                    }
                }
                if let message = model.message {
                    Text(message).font(.callout)
                        .padding(10).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                }
                Spacer(minLength: 16)
                HStack {
                    Spacer()
                    CallControlsColumn(isFolded: $controlsFolded, endLabel: "End call",
                                       onEnd: { model.endCall() }) {
                        if connected { controls }
                    }
                    .disabled(model.phase == .ending)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .environment(\.callBackgroundIsBright, connected && videoIsBright)
    }

    @ViewBuilder private var controls: some View {
        CallControlButton(systemImage: "arrow.triangle.2.circlepath.camera", label: "Flip camera",
                          hint: "Switches between your front and back camera") {
            Task { await model.flipCamera() }
        }
        .disabled(!model.isCameraOn || model.isUpdatingControls)
        CallControlButton(systemImage: model.isMuted ? "mic.slash.fill" : "mic.fill",
                          label: model.isMuted ? "Unmute microphone" : "Mute microphone",
                          hint: "Changes your microphone",
                          value: model.isMuted ? "Muted" : "On",
                          style: model.isMuted ? .toggledOn : .standard) {
            Task { await model.toggleMute() }
        }
        .disabled(model.isUpdatingControls)
        CallControlButton(systemImage: model.isCameraOn ? "video.fill" : "video.slash.fill",
                          label: model.isCameraOn ? "Turn camera off" : "Turn camera on",
                          hint: model.isCameraOn ? "The caller sees your picture instead" : "Lets the caller see your face",
                          value: model.isCameraOn ? "On" : "Off",
                          style: model.isCameraOn ? .standard : .toggledOn) {
            Task { await model.toggleCamera() }
        }
        .disabled(model.isUpdatingControls)
    }

    private var title: String {
        let name = model.call?.callerFirstName ?? "Caller"
        switch model.phase {
        case .idle, .ringing: return "Incoming call from \(name)"
        case .calling: return "Calling \(name)"
        case .accepting: return "Answering \(name)…"
        case .connecting: return "Connecting to \(name)…"
        case .connected: return "Connected to \(name)"
        case .ending: return "Ending call…"
        }
    }
}
