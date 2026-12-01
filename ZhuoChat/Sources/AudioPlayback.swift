import Foundation
import Combine
import AVFoundation

@MainActor
final class AudioPlayback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var activeID: String?
    @Published private(set) var playing = false
    @Published private(set) var loading = false
    @Published var errorText: String?
    private var player: AVAudioPlayer?

    func toggle(message: ChatMessage, store: ChatStore) async {
        guard let mediaID = message.mediaID, !loading else { return }
        if activeID == message.messageID, let player {
            if player.isPlaying { player.pause(); playing = false }
            else { playing = player.play() }
            return
        }
        player?.stop()
        player = nil
        activeID = message.messageID
        playing = false
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            let data = try await store.audioData(mediaID: mediaID)
            let newPlayer = try AVAudioPlayer(data: data)
            newPlayer.delegate = self
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            guard newPlayer.prepareToPlay(), newPlayer.play() else {
                throw APIError(message: "这段语音暂时无法播放")
            }
            player = newPlayer
            playing = true
        } catch {
            errorText = "语音暂时无法播放，请稍后再试。"
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        playing = false
        if !flag { errorText = "语音播放中断，请稍后再试。" }
    }
}
