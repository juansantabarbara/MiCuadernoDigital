"""Optional Chromium end-to-end rendering test for the read-only Mac panel."""
import pathlib
import tempfile
import os
import uuid
from attendance_demo import AttendanceStore, start_dashboard
from playwright.sync_api import sync_playwright, expect

def main():
    with tempfile.TemporaryDirectory() as work:
        store=AttendanceStore(pathlib.Path(work)/"attendance-fictional.sqlite3")
        server,thread=start_dashboard(store)
        try:
            with sync_playwright() as pw:
                browser=pw.chromium.launch(headless=True,executable_path=os.environ.get("SIDECAR_CHROMIUM_PATH"))
                page=browser.new_page(viewport={"width":1000,"height":750})
                errors=[];page.on("pageerror",lambda e: errors.append(str(e)))
                page.goto(f"http://127.0.0.1:{server.server_port}")
                page.locator("#day").fill("2027-01-08")
                expect(page.locator("#rows .row")).to_have_count(6)
                expect(page.locator("#rows .row").first.locator(".tag")).to_have_text("Sin registrar")
                device=str(uuid.uuid4())
                result=store.change(device,{"day":"2027-01-08","student":"demo-01","state":"F","expected":"0","operation":str(uuid.uuid4())})
                assert result["ok"]
                expect(page.locator("#rows .row").first.locator(".tag")).to_have_text("Falta",timeout=6000)
                expect(page.locator("#counts .stat").nth(1).locator("b")).to_have_text("1")
                page.locator("#day").fill("2027-01-09")
                expect(page.locator("#rows .row").first.locator(".tag")).to_have_text("Sin registrar")
                page.locator("#day").fill("2027-01-08")
                expect(page.locator("#rows .row").first.locator(".tag")).to_have_text("Falta")
                assert not errors,errors
                browser.close()
        finally:server.shutdown();server.server_close();thread.join(3)
    print("OK: live panel renders six pupils, updates without reload, counts and date filters")

if __name__=="__main__":main()
