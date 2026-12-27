// TeslaCastApp.swift — Minimal host app for starting/configuring ReplayKit Broadcast Extension

import SwiftUI
import ReplayKit
import UIKit

@main
struct TeslaCastApp: App {
    init() {
        UIApplication.shared.isIdleTimerDisabled = true
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
    }
}

struct BroadcastPicker: UIViewRepresentable {
    let preferredExtension: String

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 72, height: 72))
        picker.preferredExtension = preferredExtension
        picker.showsMicrophoneButton = false
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}

struct ContentView: View {
    private let appGroupID = "group.com.teslacast.shared"
    @State private var targetFPS: Int = 24
    @State private var targetBitrateMbps: Double = 1.8
    @State private var includeMic: Bool = false

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Transmisión ReplayKit")) {
                    HStack {
                        Spacer()
                        BroadcastPicker(preferredExtension: "com.teslacast.app.broadcast")
                            .frame(width: 72, height: 72)
                        Spacer()
                    }
                    Text("Pulsa el botón superior para iniciar la captura de pantalla + audio interno hacia el servidor local (127.0.0.1:47100).")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Section(header: Text("Calidad (optimizada para iPhone 8)")) {
                    Picker("FPS objetivo", selection: $targetFPS) {
                        Text("15 FPS (más frío)").tag(15)
                        Text("24 FPS (recomendado)").tag(24)
                        Text("30 FPS").tag(30)
                    }
                    VStack(alignment: .leading) {
                        Text(String(format: "Bitrate H.264: %.1f Mbps", targetBitrateMbps))
                        Slider(value: $targetBitrateMbps, in: 0.6...4.0, step: 0.2)
                    }
                    Toggle("Incluir micrófono (.audioMic)", isOn: $includeMic)
                }

                Section(header: Text("Estado y advertencias")) {
                    Label("Pantalla siempre encendida activa en esta app", systemImage: "sun.max.fill")
                    Label("Límite extensión ReplayKit: ~50 MB RAM", systemImage: "memorychip")
                    Label("Contenido con DRM (FairPlay) aparecerá negro/silencioso", systemImage: "lock.shield")
                }
            }
            .navigationTitle("TeslaCast")
            .onAppear(perform: loadPrefs)
            .onChange(of: targetFPS) { _ in savePrefs() }
            .onChange(of: targetBitrateMbps) { _ in savePrefs() }
            .onChange(of: includeMic) { _ in savePrefs() }
        }
    }

    private func loadPrefs() {
        let d = UserDefaults(suiteName: appGroupID)
        let fps = d?.integer(forKey: "targetFPS") ?? 0
        targetFPS = fps > 0 ? fps : 24
        let br = d?.integer(forKey: "targetBitrate") ?? 0
        targetBitrateMbps = br > 0 ? Double(br) / 1_000_000.0 : 1.8
        includeMic = d?.bool(forKey: "includeMicAudio") ?? false
    }

    private func savePrefs() {
        let d = UserDefaults(suiteName: appGroupID)
        d?.set(targetFPS, forKey: "targetFPS")
        d?.set(Int(targetBitrateMbps * 1_000_000.0), forKey: "targetBitrate")
        d?.set(includeMic, forKey: "includeMicAudio")
    }
}
