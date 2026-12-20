# Lento

A Mac practice player that slows music down without changing its pitch.
Uses the Rubber Band Library (R3 "finer" engine) for the stretching.

- Speed 25% to 150%, pitch shift in semitones plus cents (shows the resulting concert A)
- A-B loop, optionally speeding up a few percent each pass up to a target
- Waveform: click to jump, drag across to loop a passage
- Named markers; "Loop" on a marker loops to the next one
- Export the track or the loop at the current speed/pitch (.m4a AAC or .wav 24-bit), rendered offline at best quality
- Speed, pitch, loop and markers are remembered per file (~/Library/Application Support/Lento)

Keys: Space play, Return back to start/A, `[` `]` set A/B, L loop, M marker,
Up/Down speed 5% (Shift 1%), Left/Right 5 s (Shift 1 s).

## Build

    ./scripts/build-app.sh            # build/Lento.app
    ./scripts/build-app.sh --install  # also copies to ~/Applications
    swift test                        # engine + app-logic tests

## Layout

- `Sources/LentoCore` - C++ real-time player around Rubber Band, with a C API (`lento_core.h`)
- `Sources/LentoKit` - decoding, AVAudioEngine graph, waveform, settings store, export, session model
- `Sources/Lento` - SwiftUI app
- `vendor/rubberband` - Rubber Band Library 4.0.0 sources (GPL v2 or later, see its COPYING)

## License

Lento links the Rubber Band Library under the GPL, so Lento as built is GPL v2 or later.
