"""Check gesture conflicts on the bundled Canvas using a fresh browser profile."""
from pathlib import Path
import os
from playwright.sync_api import sync_playwright

URL = (Path(__file__).resolve().parents[1] / "Kanso/Web/index.html").as_uri()


def check(page, width, initial):
    page.set_viewport_size({"width": width, "height": 844})
    page.goto(URL)
    page.get_by_text("Canvas", exact=True).filter(visible=True).first.click()
    board = page.locator(".space")
    meter = page.locator(".footerbar")

    def expect_zoom(value):
        page.wait_for_timeout(180)
        actual = meter.inner_text().strip()
        assert actual == f"{value}%", (value, actual)
        assert page.evaluate("visualViewport.scale") == 1

    def sequence(events):
        board.evaluate("""(board, events) => {
            for (const [name, n] of events) {
                const event = new Event(name, {bubbles: true, cancelable: true});
                const data = name.startsWith("gesture")
                    ? {scale: n, clientX: 180, clientY: 300}
                    : {touches: n === null ? [] : [
                        {clientX: 180 - n / 2, clientY: 300},
                        {clientX: 180 + n / 2, clientY: 300}
                    ]};
                board.dispatchEvent(Object.assign(event, data));
            }
        }""", events)

    expect_zoom(initial)
    # WebKit can emit both gesture and touch events for one finger movement.
    sequence([("gesturestart", 1), ("touchstart", 100), ("touchmove", 101),
              ("touchend", None), ("gestureend", 1)])
    expect_zoom(initial)
    sequence([("touchstart", 100), ("gesturestart", 1), ("touchmove", 150),
              ("gesturechange", 1.5), ("gestureend", 1.5), ("touchend", None)])
    expect_zoom(round(initial * 1.5))
    sequence([("touchstart", 150), ("touchmove", 100), ("touchend", None)])
    expect_zoom(initial)
    page.close()


if __name__ == "__main__":
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=os.getenv("CHROMIUM_PATH"))
        try:
            for width, zoom in [(402, 76), (1440, 90)]:
                check(browser.new_page(has_touch=True), width, zoom)
                print(f"Passed at {width}px")
        finally:
            browser.close()
