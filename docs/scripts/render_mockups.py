#!/usr/bin/env python3
"""Render the interface illustrations in docs/mockups/ui.html to PNGs.

    pip install playwright && playwright install chromium
    python3 docs/scripts/render_mockups.py docs/images
"""
import sys
from pathlib import Path

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[2]
HTML = ROOT / "docs" / "mockups" / "ui.html"
SHOTS = {"panel": "ui-panel", "onboarding": "ui-onboarding", "settings": "ui-settings"}


def main():
    out = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "docs" / "images")
    out.mkdir(parents=True, exist_ok=True)
    with sync_playwright() as p:
        launch = {"executable_path": "/usr/bin/google-chrome"} if Path("/usr/bin/google-chrome").exists() else {}
        browser = p.chromium.launch(**launch)
        page = browser.new_page(viewport={"width": 800, "height": 2000}, device_scale_factor=2)
        page.goto(HTML.as_uri())
        for theme in ("light", "dark"):
            page.evaluate(f"document.body.className = '{theme}'")
            for element_id, name in SHOTS.items():
                page.locator(f"#{element_id}").screenshot(path=str(out / f"{name}-{theme}.png"),
                                                          omit_background=True)
        browser.close()


if __name__ == "__main__":
    main()
