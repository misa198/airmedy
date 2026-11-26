import Foundation

nonisolated struct EQProfile: Sendable, Codable, Equatable, Identifiable {
    let id: String
    var name: String
    var gains: [Double]
    var builtIn: Bool
}

nonisolated enum EQPreset {
    static let frequencies: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let builtIns: [EQProfile] = [
        .init(id: "flat", name: "Flat", gains: [0,0,0,0,0,0,0,0,0,0], builtIn: true),
        .init(id: "classical", name: "Classical", gains: [0,0,0,0,0,0,-7,-7,-7,-9.5], builtIn: true),
        .init(id: "club", name: "Club", gains: [0,0,8,5.5,5.5,5.5,3,0,0,0], builtIn: true),
        .init(id: "dance", name: "Dance", gains: [9.5,7,2.5,0,0,-5.5,-7,-7,0,0], builtIn: true),
        .init(id: "full_bass", name: "Full Bass", gains: [-8,9.5,9.5,5.5,1.5,-4,-8,-10.5,-11,-11], builtIn: true),
        .init(id: "full_treble", name: "Full Treble", gains: [-9.5,-9.5,-9.5,-4,2.5,11,12,12,12,12], builtIn: true),
        .init(id: "full_bass_treble", name: "Full Bass & Treble", gains: [7,5.5,0,-7,-5,1.5,8,11,12,12], builtIn: true),
        .init(id: "headphones", name: "Headphones", gains: [5,11,5.5,-3,-2.5,1.5,5,9.5,12,12], builtIn: true),
        .init(id: "large_hall", name: "Large Hall", gains: [10.5,10.5,5.5,5.5,0,-5,-5,-5,0,0], builtIn: true),
        .init(id: "live", name: "Live", gains: [-5,0,4,5.5,5.5,5.5,4,2.5,2.5,2.5], builtIn: true),
        .init(id: "party", name: "Party", gains: [7,7,0,0,0,0,0,0,7,7], builtIn: true),
        .init(id: "pop", name: "Pop", gains: [-1.5,5,7,8,5.5,0,-2.5,-2.5,-1.5,-1.5], builtIn: true),
        .init(id: "reggae", name: "Reggae", gains: [0,0,0,-5.5,0,6.5,6.5,0,0,0], builtIn: true),
        .init(id: "rock", name: "Rock", gains: [8,5,-5.5,-8,-3,4,9,11,11,11], builtIn: true),
        .init(id: "jazz", name: "Jazz", gains: [3,2,1,2,-1,-1,0,1,2,3], builtIn: true),
        .init(id: "hip_hop", name: "Hip-Hop", gains: [5,4,3,1,-1,-1,0,-1,1,2], builtIn: true),
        .init(id: "ska", name: "Ska", gains: [-2.5,-5,-4,0,4,5.5,9,9.5,11,9.5], builtIn: true),
        .init(id: "soft", name: "Soft", gains: [5,1.5,0,-2.5,0,4,8,9.5,11,12], builtIn: true),
        .init(id: "soft_rock", name: "Soft Rock", gains: [4,4,2.5,0,-4,-5.5,-3,0,2.5,9], builtIn: true),
        .init(id: "techno", name: "Techno", gains: [8,5.5,0,-5.5,-5,0,8,9.5,9.5,9], builtIn: true),
        .init(id: "bass_booster", name: "Bass Booster", gains: [5.5,4.5,3,1.5,0,0,0,0,0,0], builtIn: true),
        .init(id: "treble_booster", name: "Treble Booster", gains: [0,0,0,0,0,0,1.5,3,4.5,5.5], builtIn: true),
        .init(id: "acoustic_vocal", name: "Acoustic / Vocal", gains: [2.5,1.5,0.5,0,1,2,2.5,2,1.5,1], builtIn: true),
        .init(id: "electronic_dance", name: "Electronic / Dance", gains: [4.5,3.5,1.5,-0.5,-1.5,0,1.5,2.5,3.5,4], builtIn: true),
        .init(id: "rnb_soul", name: "R&B / Soul", gains: [4.5,3.5,1.5,0,1,1.5,2,1.5,2.5,3], builtIn: true),
        .init(id: "vocal_booster", name: "Vocal Booster", gains: [-2,-1,0,1,2,3,2.5,1.5,1,0], builtIn: true),
        .init(id: "loudness", name: "Loudness", gains: [5,3.5,1.5,0,-1,0,1,2,3.5,4.5], builtIn: true),
        .init(id: "spoken_word_podcast", name: "Spoken Word / Podcast", gains: [-3,-2,-1,1,2.5,3.5,3,2,1,0], builtIn: true),
        .init(id: "harman_target", name: "Harman Target", gains: [3.5,3,1.5,0,0,0.5,1.5,2.5,3.5,4], builtIn: true),
        .init(id: "sony_excited", name: "Sony Excited", gains: [4,3,1,0,0,1,2,3,4,5], builtIn: true),
        .init(id: "sony_mellow", name: "Sony Mellow", gains: [2,1.5,1,0,-1,-1,0,1,1.5,2], builtIn: true)
    ]

    static func valid(_ profile: EQProfile) -> Bool {
        profile.gains.count == 10 && profile.gains.allSatisfy { $0.isFinite && (-12...12).contains($0) }
    }
}
