import Foundation
import AVFoundation
import CoreGraphics
import ApplicationServices

// --- DATA STRUCTURES ---
struct SongStep {
    let pitches: [UInt8]
    let velocity: UInt8
}

enum PlayMode {
    case defaultMode
    case midiMode
}

// --- GLOBAL STATE ---
var playMode: PlayMode = .defaultMode
var midiFilePath: String? = nil
var songQueue: [SongStep] = []
var currentStepIndex = 0

// --- CHECK ACCESSIBILITY PERMISSIONS ---
func checkAccessibility() {
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
    let isTrusted = AXIsProcessTrustedWithOptions(options as CFDictionary)
    
    if !isTrusted {
        print("\n" + String(repeating: "=", count: 64))
        print("⚠️  ACCESSIBILITY PERMISSIONS REQUIRED  ⚠️")
        print(String(repeating: "=", count: 64))
        print("ZenTyping needs Accessibility permissions to listen to keyboard events.")
        print("\nSteps to enable:")
        print("1. Go to System Settings -> Privacy & Security -> Accessibility.")
        print("2. Enable the checkbox/switch for your Terminal application.")
        print("3. Re-run this program.")
        print(String(repeating: "=", count: 64) + "\n")
        
        // Open System Settings to the Accessibility pane automatically
        let process = Process()
        process.launchPath = "/usr/bin/open"
        process.arguments = ["x-apple.systempreferences:com.apple.preference.universalaccess"]
        try? process.run()
        
        exit(1)
    }
}

// --- MIDI FILE PARSER ---
func loadMIDIFile(url: URL) -> [SongStep] {
    var sequence: MusicSequence? = nil
    var status = NewMusicSequence(&sequence)
    guard status == noErr, let seq = sequence else { return [] }
    
    status = MusicSequenceFileLoad(seq, url as CFURL, .midiType, MusicSequenceLoadFlags())
    guard status == noErr else {
        print("❌ Error loading MIDI file: \(status)")
        DisposeMusicSequence(seq)
        return []
    }
    
    var trackCount: UInt32 = 0
    MusicSequenceGetTrackCount(seq, &trackCount)
    
    struct RawNoteEvent {
        let time: MusicTimeStamp
        let pitch: UInt8
        let velocity: UInt8
    }
    var rawEvents: [RawNoteEvent] = []
    
    for i in 0..<trackCount {
        var track: MusicTrack? = nil
        MusicSequenceGetIndTrack(seq, i, &track)
        guard let trk = track else { continue }
        
        var iterator: MusicEventIterator? = nil
        NewMusicEventIterator(trk, &iterator)
        guard let iter = iterator else { continue }
        
        var hasEvent: DarwinBoolean = false
        MusicEventIteratorHasCurrentEvent(iter, &hasEvent)
        
        while hasEvent.boolValue {
            var time: MusicTimeStamp = 0
            var eventType: MusicEventType = 0
            var eventData: UnsafeRawPointer? = nil
            var dataSize: UInt32 = 0
            
            MusicEventIteratorGetEventInfo(iter, &time, &eventType, &eventData, &dataSize)
            
            if eventType == kMusicEventType_MIDINoteMessage {
                if let noteMsg = eventData?.assumingMemoryBound(to: MIDINoteMessage.self).pointee {
                    // Check if it's a Note On (velocity > 0)
                    if noteMsg.velocity > 0 {
                        rawEvents.append(RawNoteEvent(time: time, pitch: noteMsg.note, velocity: noteMsg.velocity))
                    }
                }
            }
            
            MusicEventIteratorNextEvent(iter)
            MusicEventIteratorHasCurrentEvent(iter, &hasEvent)
        }
        DisposeMusicEventIterator(iter)
    }
    
    DisposeMusicSequence(seq)
    
    // Sort all note events chronologically
    rawEvents.sort { $0.time < $1.time }
    
    var steps: [SongStep] = []
    var currentPitches: [UInt8] = []
    var currentVelocity: UInt8 = 70
    var lastTime: MusicTimeStamp = -1.0
    
    // Notes within 0.05 beats are grouped together as a chord
    let groupingThreshold: MusicTimeStamp = 0.05
    
    for event in rawEvents {
        if lastTime == -1.0 {
            lastTime = event.time
            currentPitches.append(event.pitch)
            currentVelocity = event.velocity
        } else if event.time - lastTime <= groupingThreshold {
            currentPitches.append(event.pitch)
            currentVelocity = max(currentVelocity, event.velocity)
        } else {
            let uniquePitches = Array(Set(currentPitches)).sorted()
            if !uniquePitches.isEmpty {
                steps.append(SongStep(pitches: uniquePitches, velocity: currentVelocity))
            }
            lastTime = event.time
            currentPitches = [event.pitch]
            currentVelocity = event.velocity
        }
    }
    
    if !currentPitches.isEmpty {
        let uniquePitches = Array(Set(currentPitches)).sorted()
        steps.append(SongStep(pitches: uniquePitches, velocity: currentVelocity))
    }
    
    return steps
}

// --- PARSE ARGUMENTS ---
func parseArguments() {
    let args = CommandLine.arguments
    if args.count > 1 {
        if args[1] == "--default" {
            playMode = .defaultMode
        } else if args[1] == "--midi" && args.count > 2 {
            playMode = .midiMode
            midiFilePath = args[2]
        } else if args[1] == "--help" || args[1] == "-h" {
            print("Usage:")
            print("  ./zentyping                 (Runs in default satisfying Pentatonic scale mode)")
            print("  ./zentyping --default       (Runs in default satisfying Pentatonic scale mode)")
            print("  ./zentyping --midi <path>   (Plays the specified MIDI file note-by-note)")
            print("\nExample:")
            print("  ./zentyping --midi moonlight.mid")
            exit(0)
        } else {
            print("❌ Error: Invalid arguments. Use -h or --help for usage.")
            exit(1)
        }
    }
}

parseArguments()
checkAccessibility()

// --- AUDIO SYNTHESIZER ENGINE ---
print("🎹 Initializing ZenTyping Sound Engine...")
let audioEngine = AVAudioEngine()
let sampler = AVAudioUnitSampler()
let eq = AVAudioUnitEQ(numberOfBands: 1)
let reverb = AVAudioUnitReverb()

audioEngine.attach(sampler)
audioEngine.attach(eq)
audioEngine.attach(reverb)

if playMode == .midiMode {
    // Connect Sampler DIRECTLY to MainMixer (Pure, raw sound with absolutely zero effects in MIDI mode)
    audioEngine.connect(sampler, to: audioEngine.mainMixerNode, format: nil)
} else {
    // Connect Sampler -> EQ (Low-Pass Filter) -> Reverb -> MainMixer for lofi felt-piano mode
    audioEngine.connect(sampler, to: eq, format: nil)
    audioEngine.connect(eq, to: reverb, format: nil)
    audioEngine.connect(reverb, to: audioEngine.mainMixerNode, format: nil)
    
    // Configure Low-Pass Filter to cut off harsh high frequencies (above 2.0 kHz)
    let filterBand = eq.bands[0]
    filterBand.filterType = .lowPass
    filterBand.frequency = 2000.0
    filterBand.bypass = false
    
    // Configure Reverb for soft, smooth decay volume transitions
    reverb.loadFactoryPreset(.mediumRoom)
    reverb.wetDryMix = 25.0 // 25% wet mix
}

do {
    try audioEngine.start()
    print("✅ Sound Engine Ready!")
} catch {
    print("❌ Error starting Audio Engine: \(error)")
    exit(1)
}

// --- DEFAULT MODE C PENTATONIC MAJOR SCALE CONFIGURATION ---
// Mellow register (shifted down 1 octave): C2 to A5
let pentatonicScale: [UInt8] = [
    36, 38, 40, 43, 45, // C2, D2, E2, G2, A2
    48, 50, 52, 55, 57, // C3, D3, E3, G3, A3
    60, 62, 64, 67, 69, // C4, D4, E4, G4, A4
    72, 74, 76, 79, 81  // C5, D5, E5, G5, A5
]

// Keyboard layout mappings from virtual keycode to Pentatonic note index (0-19)
let keyIndexMap: [UInt16: Int] = [
    // Bottom row (ZXCV...) -> Low octave (notes 0-6)
    6: 0,   // Z
    7: 1,   // X
    8: 2,   // C
    9: 3,   // V
    11: 4,  // B
    45: 5,  // N
    46: 6,  // M
    43: 5,  // ,
    47: 4,  // .
    44: 3,  // /

    // Home row (ASDF...) -> Mid octave (notes 5-11)
    0: 5,   // A
    1: 6,   // S
    2: 7,   // D
    3: 8,   // F
    5: 9,   // G
    4: 10,  // H
    38: 11, // J
    40: 10, // K
    37: 9,  // L
    41: 8,  // ;

    // Top letter row (QWERTY...) -> High octave (notes 10-16)
    12: 10, // Q
    13: 11, // W
    14: 12, // E
    15: 13, // R
    17: 14, // T
    16: 15, // Y
    32: 16, // U
    34: 15, // I
    31: 14, // O
    35: 13, // P

    // Number row -> Highest octave (notes 13-19)
    18: 13, // 1
    19: 14, // 2
    20: 15, // 3
    21: 16, // 4
    23: 17, // 5
    22: 18, // 6
    26: 19, // 7
    28: 18, // 8
    25: 17, // 9
    29: 16  // 0
]

func playDefaultNote(for keyCode: UInt16) {
    let velocity = UInt8.random(in: 60...80) // Humanized dynamics
    
    // Spacebar: Rich, low grounding C-G fifth interval chord (mellowed)
    if keyCode == 49 {
        sampler.startNote(36, withVelocity: 65, onChannel: 0) // C2
        sampler.startNote(43, withVelocity: 65, onChannel: 0) // G2
        
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.8) {
            sampler.stopNote(36, onChannel: 0)
            sampler.stopNote(43, onChannel: 0)
        }
        return
    }
    
    // Backspace: Soft, damp lower note
    if keyCode == 51 {
        sampler.startNote(28, withVelocity: 45, onChannel: 0) // Low E1
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) {
            sampler.stopNote(28, onChannel: 0)
        }
        return
    }
    
    // Return: Bright high chime chord (lowered to avoid harshness)
    if keyCode == 36 {
        sampler.startNote(72, withVelocity: 70, onChannel: 0) // C5
        sampler.startNote(79, withVelocity: 70, onChannel: 0) // G5
        
        DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) {
            sampler.stopNote(72, onChannel: 0)
            sampler.stopNote(79, onChannel: 0)
        }
        return
    }
    
    // Alphanumeric keys: Scale notes
    let note: UInt8
    if let index = keyIndexMap[keyCode] {
        note = pentatonicScale[index]
    } else {
        let fallbackIndex = Int(keyCode) % pentatonicScale.count
        note = pentatonicScale[fallbackIndex]
    }
    
    sampler.startNote(note, withVelocity: velocity, onChannel: 0)
    
    DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
        sampler.stopNote(note, onChannel: 0)
    }
}

// --- MIDI MODE PLAYBACK LOOP ---
func playMIDINote() {
    guard !songQueue.isEmpty else { return }
    let step = songQueue[currentStepIndex]
    
    // Humanized velocity
    let velocityOffset = Int.random(in: -6...6)
    let velocity = UInt8(max(30, min(120, Int(step.velocity) + velocityOffset)))
    
    for pitch in step.pitches {
        sampler.startNote(pitch, withVelocity: velocity, onChannel: 0)
        
        // Stop note after 2.0 seconds
        DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) {
            sampler.stopNote(pitch, onChannel: 0)
        }
    }
    
    currentStepIndex = (currentStepIndex + 1) % songQueue.count
}

// --- LOAD SONG IF IN MIDI MODE ---
if playMode == .midiMode, let path = midiFilePath {
    let fileManager = FileManager.default
    if !fileManager.fileExists(atPath: path) {
        print("❌ Error: MIDI file not found at path: \(path)")
        exit(1)
    }
    
    let url = URL(fileURLWithPath: path)
    print("🎼 Loading MIDI File: \(url.lastPathComponent)...")
    let steps = loadMIDIFile(url: url)
    if steps.isEmpty {
        print("❌ Error: Failed to load or parse MIDI file. Make sure it's a valid piano-solo .mid file.")
        exit(1)
    }
    songQueue = steps
    print("✅ Loaded \(songQueue.count) note/chord steps successfully!")
}

// --- CG EVENT TAP CALLBACK ---
func eventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if type == .keyDown {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        
        DispatchQueue.global().async {
            if playMode == .midiMode {
                playMIDINote()
            } else {
                playDefaultNote(for: UInt16(keyCode))
            }
        }
    }
    return Unmanaged.passRetained(event)
}

// --- INITIALIZE KEYBOARD EVENT TAP ---
print("🎹 Starting Keyboard Listener...")
let eventMask = (1 << CGEventType.keyDown.rawValue)
guard let eventTap = CGEvent.tapCreate(
    tap: .cgSessionEventTap,
    place: .headInsertEventTap,
    options: .defaultTap,
    eventsOfInterest: CGEventMask(eventMask),
    callback: eventTapCallback,
    userInfo: nil
) else {
    print("❌ Error: Failed to create event tap.")
    print("Please verify your Terminal has Accessibility permissions enabled.")
    exit(1)
}

let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .defaultMode)
CGEvent.tapEnable(tap: eventTap, enable: true)

if playMode == .midiMode {
    print("\n✨ ZenTyping is running in MIDI Mode!")
    print("🎼 Press any key to step through the notes of the loaded song.")
} else {
    print("\n✨ ZenTyping is running in Default Mode!")
    print("🎹 Play satisfying, harmonious Pentatonic scales as you type.")
}
print("💡 Press Ctrl+C in this terminal to stop.")
print(String(repeating: "-", count: 64))

CFRunLoopRun()
