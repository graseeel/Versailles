import CoreGraphics
import Testing
@testable import VersaillesMac

struct TargetClipTests {
    let window = CGRect(x: 100, y: 100, width: 400, height: 300)
    let screen = CGRect(x: 0, y: 0, width: 800, height: 600)

    @Test func oversized() {
        #expect(TargetClip.panel(screen, window: window, screens: [screen]) == window.insetBy(dx: 2, dy: 2))
    }

    @Test func partialColumn() {
        let column = CGRect(x: 150, y: 60, width: 100, height: 300)
        #expect(TargetClip.panel(column, window: window, screens: [screen])
                == CGRect(x: 142, y: 102, width: 116, height: 266))
    }

    @Test func outsideOrBarelyVisible() {
        for x in [486, 510] {
            let frame = CGRect(x: x, y: 200, width: 150, height: 50)
            #expect(TargetClip.panel(frame, window: window, screens: [screen]) == nil)
        }
    }

    @Test func secondaryScreenWithGap() {
        let secondary = screen.offsetBy(dx: -900, dy: 100)
        let frame = CGRect(x: -250, y: 150, width: 200, height: 80)
        #expect(TargetClip.panel(frame, window: frame, screens: [screen, secondary])
                == CGRect(x: -248, y: 152, width: 146, height: 76))
    }
}
