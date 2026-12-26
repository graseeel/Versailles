import Foundation
import VersaillesCore
import VersaillesProviders

/// All the person said so far, read where they pause, for a recognizer that hears no pauses itself
/// (`SpeechToTextSession.marksPauses`): what may start at a pause (`Transcript.endsSegment`) starts with it too.
///
/// Its own words come in bursts, up to a second after they are said, and asking it to hurry spoils what it writes in the end.
/// Another session like it reads the same sound from the beginning instead. The one that listens is never touched, so the
/// final, and when it comes, are the same as without this.
struct WordsAtThePause: Sendable {
    /// Of sound. Longer than this it is a dictation, and each pause would cost more than the last.
    static let longest: Duration = .seconds(30)
    /// Kept from before the speech began: enough for a voice too low to be told at once.
    static let before: Duration = .seconds(5)
    /// The sound is handed over in pieces about this long: a recognizer may hold only so many at a time.
    private static let piece: Duration = .seconds(1)

    private var pauses = SpeechPauseDetector()
    private var sound: [AudioChunk] = []
    private var heard: Duration = .zero
    private var hasBegun = false
    private var reading: (id: UUID, task: Task<Void, Never>)?
    /// What was read at the last pause, until the recognizer itself says more.
    private var words: Transcript?
    /// How many words the recognizer itself wrote last.
    private var written = 0

    /// Notes what `session` just got. `speaking`: the speech began. `read` gets the words of a pause, for ``accept(_:of:)``.
    /// Returns what to publish at once: the same words without the mark, when the person goes on.
    mutating func hear(
        _ chunk: AudioChunk, from session: any SpeechToTextSession, speaking: Bool,
        read: @escaping @Sendable (Transcript, UUID) async -> Void
    ) -> Transcript? {
        keep(chunk, speaking: speaking)
        switch pauses.hear(chunk).last {
        case .paused:
            stopReading()
            guard !sound.isEmpty else { return nil }
            let id = UUID()
            reading = (id, Task { [sound] in
                guard let words = await Self.words(of: sound, like: session), !Task.isCancelled else { return }
                await read(words, id)
            })
            return nil
        case .resumed:
            stopReading()
            guard words?.endsSegment == true else { return nil }
            words?.endsSegment = false
            return words
        case nil:
            return nil
        }
    }

    /// The words to publish; nil when the person went on, or finished, before they were read, and when they are not all of
    /// those the recognizer already wrote.
    mutating func accept(_ read: Transcript, of id: UUID) -> Transcript? {
        guard reading?.id == id else { return nil }
        reading = nil
        guard Self.count(read) >= max(written, 1) else { return nil }
        var read = read
        (read.isFinal, read.endsSegment) = (false, true)
        words = read
        return read
    }

    /// Whether a partial of the recognizer itself says something new. The late ones only repeat, word by word, what was
    /// read at the pause, and would undo what started there.
    mutating func isNews(_ partial: Transcript) -> Bool {
        written = Self.count(partial)
        guard let words else { return true }
        guard !words.endsSegment, written > Self.count(words) else { return false }
        self.words = nil
        return true
    }

    /// The person finished: nothing more is read.
    mutating func stopReading() {
        reading?.task.cancel()
        reading = nil
    }

    /// Another speech begins. What the detector knows of the room stays.
    mutating func reset() {
        stopReading()
        (sound, heard, hasBegun, words, written) = ([], .zero, false, nil, 0)
    }

    private static func count(_ transcript: Transcript) -> Int {
        TextNormalizer.words(TextNormalizer.normalize(transcript.text)).count
    }

    private mutating func keep(_ chunk: AudioChunk, speaking: Bool) {
        hasBegun = hasBegun || speaking
        heard += ReplyHeldAudio.duration(of: chunk)
        if var last = sound.last, last.format == chunk.format, ReplyHeldAudio.duration(of: last) < Self.piece {
            last.data.append(chunk.data)
            last.hostTimeNanos = chunk.hostTimeNanos
            sound[sound.count - 1] = last
        } else {
            sound.append(chunk)
        }
        while !hasBegun, sound.count > 1, heard - ReplyHeldAudio.duration(of: sound[0]) > Self.before {
            heard -= ReplyHeldAudio.duration(of: sound.removeFirst())
        }
        if heard > Self.longest { sound = [] }
    }

    /// Nil when there is no other session like it, or it wrote nothing. Never throws: a pause that is not read costs nothing.
    private static func words(of sound: [AudioChunk], like session: any SpeechToTextSession) async -> Transcript? {
        guard let other = try? await session.another() else { return nil }
        return await withTaskCancellationHandler {
            Task {
                do {
                    for chunk in sound { try await other.append(chunk) }
                    try await other.finishInput()
                } catch {}
                // Closing it ends its words: one that writes no final is not waited for.
                await other.cancel()
            }
            do {
                for try await transcript in other.transcripts where transcript.isFinal { return transcript }
            } catch {}
            return nil
        } onCancel: {
            Task { await other.cancel() }
        }
    }
}
