# ZenTyping

A native macOS command-line utility that runs in the background, intercepts keyboard inputs globally, and synthesizes satisfying, low-latency grand piano notes.

## Features
- **Low-Latency Audio**: Powered by Apple CoreAudio and AVAudioEngine for zero lag.
- **Warm Default Mode**: Features a low-pass filtered felt piano playing a C Pentatonic scale with soft ambient room reverb.
- **Pure MIDI Mode**: Sequential, note-by-note playback of custom MIDI files, bypassing audio effects to preserve exact pitches.
- **Lightweight**: Zero external dependencies, built entirely using native macOS frameworks.

## Installation

Install ZenTyping via Homebrew:

```bash
brew tap Rismaonee/tap
brew install zentyping
```

## Usage

### Default Mode
Start typing with a warm, ambient pentatonic piano:
```bash
zentyping
```

### MIDI Mode
Provide a custom MIDI file to play its notes sequentially with each keystroke:
```bash
zentyping --midi /path/to/song.mid
```

## Requirements
- macOS 14.0 or newer
- Accessibility permissions (needed to listen to global keystrokes)
