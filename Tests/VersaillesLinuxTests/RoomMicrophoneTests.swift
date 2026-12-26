import CWinNative
import Foundation
import Testing
@testable import VersaillesLinux

@Suite struct RoomMicrophoneTests {
    /// The real microphone, and what it was asked.
    private final class Real: @unchecked Sendable {
        var opened = 0, closed: [Int] = [], isCurrent = true
        var hear: versailles_linux_audio_compared_callback?, end: versailles_win_audio_error_callback?, context: UnsafeMutableRawPointer?

        var device: RoomMicrophone.Device {
            .init(start: { [self] in
                      (hear, end, context) = ($0, $1, $2)
                      opened += 1
                      return UnsafeMutableRawPointer(bitPattern: opened)
                  },
                  isCurrent: { [self] _ in isCurrent }, stop: { [self] in closed.append(Int(bitPattern: $0)) })
        }

        func hears(_ sample: Int16) { hear?([Int16](repeating: sample, count: PlayedSound.block), nil, nil, 1, 0, context) }
    }

    private final class Ear {
        var heard: [Int16] = [], errors = 0
        var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
    }

    private func listen(_ ear: Ear, to room: RoomMicrophone) -> NativeMicrophone.Handle? {
        room.start(rate: 16_000, channels: 1, onChunk: { samples, count, _, _, _, context in
            #expect(Int(count) == PlayedSound.block)
            Unmanaged<Ear>.fromOpaque(context!).takeUnretainedValue().heard.append(samples![0])
        }, onError: { _, _, context in Unmanaged<Ear>.fromOpaque(context!).takeUnretainedValue().errors += 1 }, context: ear.context)
    }

    @Test func itOpensOnceForAllAndClosesWithTheLast() throws {
        let real = Real(), room = RoomMicrophone(real.device), name = Ear(), request = Ear()
        let one = try #require(listen(name, to: room))
        real.hears(1)
        let other = try #require(listen(request, to: room))
        real.hears(2)
        room.stop(one)
        real.hears(3)
        #expect(name.heard == [1, 2] && request.heard == [2, 3])
        #expect(real.opened == 1 && real.closed.isEmpty)
        room.stop(other)
        #expect(real.closed == [1])
        room.stop(try #require(listen(name, to: room)))
        #expect(real.opened == 2 && real.closed == [1, 2])
    }

    /// Another one was plugged in or chosen, or this one is gone: who comes next gets the one there is now.
    @Test(arguments: [false, true]) func whoComesNextGetsTheOneThereIsNow(isGone: Bool) throws {
        let real = Real(), room = RoomMicrophone(real.device), name = Ear(), request = Ear()
        let one = try #require(listen(name, to: room))
        if isGone { real.end?(1, nil, real.context) } else { real.isCurrent = false }
        #expect(name.errors == (isGone ? 1 : 0))
        let other = try #require(listen(request, to: room))
        #expect(real.opened == 2)
        real.hears(5)
        #expect(name.heard.isEmpty && request.heard == [5])
        room.stop(one)
        room.stop(other)
        #expect(real.closed == [1, 2])
    }
}
