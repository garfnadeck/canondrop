import AVFoundation
import CoreLocation
import Foundation
import Observation
import UIKit

@Observable
final class BackgroundKeeper: NSObject, CLLocationManagerDelegate {
    private var audioPlayer: AVAudioPlayer?
    private let locationManager = CLLocationManager()
    private var activeMode: BackgroundKeepAliveMode = .off
    private var isServerRunning = false

    private(set) var isAudioKeepAliveActive = false
    private(set) var isLocationKeepAliveActive = false
    private(set) var latestLocation: CLLocation?
    private(set) var locationAuthorizationStatus: CLAuthorizationStatus = .notDetermined

    var onLog: ((String) -> Void)?

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        locationManager.distanceFilter = 15
        locationManager.pausesLocationUpdatesAutomatically = false
        locationAuthorizationStatus = locationManager.authorizationStatus

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance()
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance()
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        stopAll()
    }

    func update(serverRunning: Bool, mode: BackgroundKeepAliveMode, geotagEnabled: Bool) {
        self.isServerRunning = serverRunning
        self.activeMode = mode

        guard serverRunning else {
            stopAll()
            return
        }

        if mode.usesAudio {
            startSilentAudio()
        } else {
            stopSilentAudio()
        }

        if mode.usesLocation || geotagEnabled {
            startLocationUpdates(allowBackground: mode.usesLocation)
        } else {
            stopLocationUpdates()
        }
    }

    func requestAlwaysLocationPermission() {
        locationManager.requestAlwaysAuthorization()
    }

    func stopAll() {
        stopSilentAudio()
        stopLocationUpdates()
    }

    // MARK: - Silent Audio Keep-Alive

    private func startSilentAudio() {
        if isAudioKeepAliveActive, let player = audioPlayer, player.isPlaying {
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playback,
                mode: .default,
                options: [.mixWithOthers]
            )
            try session.setActive(true)

            let wavData = Self.makeSilentWAVData(durationSeconds: 1.0, sampleRate: 8000)
            let player = try AVAudioPlayer(data: wavData)
            player.numberOfLoops = -1
            player.volume = 0.01
            player.prepareToPlay()
            player.play()

            self.audioPlayer = player
            self.isAudioKeepAliveActive = true
            onLog?("Keep-Alive em segundo plano (Áudio Silencioso) ativado")
        } catch {
            self.isAudioKeepAliveActive = false
            onLog?("Erro ao iniciar Keep-Alive de áudio: \(error.localizedDescription)")
        }
    }

    private func stopSilentAudio() {
        guard audioPlayer != nil || isAudioKeepAliveActive else { return }
        audioPlayer?.stop()
        audioPlayer = nil
        isAudioKeepAliveActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    @objc private func handleAudioInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
            return
        }

        if type == .ended && isServerRunning && activeMode.usesAudio {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.startSilentAudio()
            }
        }
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        if isServerRunning && activeMode.usesAudio {
            if audioPlayer?.isPlaying != true {
                startSilentAudio()
            }
        }
    }

    /// Generates an in-memory 16-bit PCM mono WAV buffer containing pure digital silence (all zero samples).
    private static func makeSilentWAVData(durationSeconds: Double, sampleRate: UInt32) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let numSamples = UInt32(Double(sampleRate) * durationSeconds)
        let dataSize = numSamples * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let chunkSize = 36 + dataSize
        let byteRate = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)

        var data = Data(capacity: Int(44 + dataSize))
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: "RIFF".utf8)
        appendLE(chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))       // PCM subchunk size
        appendLE(UInt16(1))        // AudioFormat = 1 (PCM)
        appendLE(numChannels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }

    // MARK: - Location Keep-Alive & Geotagging

    private func startLocationUpdates(allowBackground: Bool) {
        let status = locationManager.authorizationStatus
        locationAuthorizationStatus = status

        if status == .notDetermined {
            locationManager.requestAlwaysAuthorization()
        }

        if status == .authorizedAlways || status == .authorizedWhenInUse {
            if allowBackground && status == .authorizedAlways {
                locationManager.allowsBackgroundLocationUpdates = true
                locationManager.showsBackgroundLocationIndicator = false
            }
            locationManager.startUpdatingLocation()
            isLocationKeepAliveActive = true
            onLog?("GPS em segundo plano / Geotagging ativado")
        }
    }

    private func stopLocationUpdates() {
        guard isLocationKeepAliveActive else { return }
        locationManager.stopUpdatingLocation()
        locationManager.allowsBackgroundLocationUpdates = false
        isLocationKeepAliveActive = false
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.locationAuthorizationStatus = status
            if self.isServerRunning && (status == .authorizedAlways || status == .authorizedWhenInUse) {
                if self.activeMode.usesLocation {
                    self.startLocationUpdates(allowBackground: true)
                }
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let loc = locations.last {
            latestLocation = loc
        }
    }
}
