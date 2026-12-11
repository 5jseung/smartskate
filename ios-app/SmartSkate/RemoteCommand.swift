import Foundation

/// A button on the IR remote (the "Car MP3" one). The stand's IR receiver picks it up
/// and passes it to the app over Bluetooth as one code (see firmware/stand-pan).
///   >|| play/pause    CH mark          CH- repeat section   CH+ restart song
///   |<< previous      >>| next         1-7 play that section
///   0 follow me (person nearest the middle)               100+ stop following
/// (8 / 9, - / + and EQ move the stand directly and never reach the app.)
enum RemoteCommand: Equatable {
    case playPause, mark, repeatSection, previousSection, nextSection, restartSong
    case followMe, stopFollowing
    case section(Int)   // 1...9

    init?(code: UInt8) {
        switch code {
        case 1: self = .playPause
        case 2: self = .mark
        case 3: self = .repeatSection
        case 4: self = .previousSection
        case 5: self = .nextSection
        case 6: self = .restartSong
        case 7: self = .followMe
        case 8: self = .stopFollowing
        case 11...19: self = .section(Int(code) - 10)
        default: return nil
        }
    }
}
