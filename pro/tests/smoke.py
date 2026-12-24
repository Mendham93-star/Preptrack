"""Run with python pro/tests/smoke.py (Playwright + Chromium installed). Demo only."""
from pathlib import Path
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
from threading import Thread
from functools import partial
from playwright.sync_api import sync_playwright
root=Path(__file__).resolve().parents[1]
server=ThreadingHTTPServer(("127.0.0.1",0),partial(SimpleHTTPRequestHandler,directory=str(root)))
Thread(target=server.serve_forever,daemon=True).start()
base=f"http://127.0.0.1:{server.server_port}"
with sync_playwright() as pw:
    browser=pw.chromium.launch(executable_path="/usr/bin/chromium",headless=True,args=["--no-sandbox"])
    page=browser.new_page(viewport={"width":1440,"height":900})
    errors=[]
    page.on("pageerror",lambda err: errors.append(str(err)))
    page.on("dialog",lambda d:d.accept())
    page.goto(base)
    page.get_by_role("heading",name="Overview",exact=True).wait_for()
    assert page.get_by_text("Open jobs",exact=True).count()==1
    def nav(name): page.locator("#nav").get_by_role("button",name=name,exact=True).click()
    def save(): 
        page.locator("#save-dialog").click()
        page.locator("#dialog").wait_for(state="hidden")
    nav("Stock");page.locator("#main-action").click()
    page.locator('[name=registration]').fill("TEST01")
    page.locator('[name=make]').fill("Test")
    page.locator('[name=model]').fill("Vehicle")
    save()
    assert page.get_by_text("TEST01",exact=True).count()==1
    page.locator(".vehicle-card").filter(has_text="TEST01").get_by_role("button",name="Open",exact=True).click()
    page.get_by_role("button",name="QR label").click()
    assert page.locator("#qr-canvas").evaluate("(c)=>c.width>100")
    page.locator("#cancel-dialog").click()
    nav("Jobs");page.locator("#main-action").click()
    page.locator('[name=vehicle_id]').select_option(label="TEST01 · Test Vehicle")
    page.locator('[name=title]').fill("Test check")
    page.locator('[name=assigned_to]').select_option(label="Workshop team")
    save()
    assert page.get_by_text("Test check",exact=True).count()==1
    nav("Costs");page.locator("#main-action").click()
    page.locator('[name=vehicle_id]').select_option(label="TEST01 · Test Vehicle")
    page.locator('[name=description]').fill("Test repair")
    page.locator('[name=amount]').fill("25.50")
    save()
    assert page.get_by_text("Test repair",exact=True).count()==1
    nav("Diary");page.locator("#main-action").click()
    page.locator('[name=vehicle_id]').select_option(label="TEST01 · Test Vehicle")
    page.locator('[name=title]').fill("Test booking")
    save()
    assert page.get_by_text("Test booking",exact=True).count()>=1
    nav("Billing settings");page.locator("#main-action").click()
    page.locator('[name=business_name]').fill("Demo issuer")
    save()
    assert page.get_by_text("Demo issuer",exact=True).count()==1
    nav("Dealerships");page.locator("#main-action").click()
    page.locator('[name=name]').fill("Test dealer")
    page.locator('[name=email]').fill("billing@example.invalid, second@example.invalid")
    page.locator('[name=start_month]').fill("2027-02")
    save()
    nav("Invoices")
    def cycle(date):
        page.locator("#main-action").click(); page.locator('[name=date]').fill(date);save()
    cycle("2027-01-20");cycle("2027-01-20")
    out=page.evaluate("JSON.parse(localStorage.getItem('preptrack-blueprint-demo-v1')).outbox")
    assert len([x for x in out if x["client_name"]=="Test dealer" and x["kind"]=="reminder"])==2
    cycle("2027-02-01");cycle("2027-02-01")
    state=page.evaluate("JSON.parse(localStorage.getItem('preptrack-blueprint-demo-v1'))")
    assert len([i for i in state["invoices"] if i["client_name"]=="Test dealer"])==1
    assert len([o for o in state["outbox"] if o["client_name"]=="Test dealer" and o["kind"]=="invoice"])==2
    row=page.locator("tr").filter(has_text="Test dealer")
    row.get_by_role("button",name="View").click()
    assert page.get_by_text("Print / save PDF",exact=True).count()==1
    page.locator("#cancel-dialog").click()
    row.get_by_role("button",name="Mark paid").click()
    page.locator('[name=reference]').fill("DEMO-PAYMENT")
    save()
    assert row.get_by_text("Paid",exact=True).count()==1
    nav("Notification queue")
    assert page.get_by_text("second@example.invalid",exact=True).count()==2
    nav("Overview");page.screenshot(path="/tmp/preptrack-pro-desktop.png",full_page=True)
    page.set_viewport_size({"width":390,"height":844})
    nav("Stock");page.screenshot(path="/tmp/preptrack-pro-mobile.png",full_page=True)
    assert page.evaluate("document.documentElement.scrollWidth <= innerWidth+1"),"mobile overflow"
    page.reload();page.get_by_role("heading",name="Overview",exact=True).wait_for()
    nav("Stock");assert page.get_by_text("TEST01",exact=True).count()==1
    assert not errors,errors
    browser.close()
server.shutdown()
print("PASS: vehicle, QR, job assignment, cost, booking, billing settings, reminders, duplicate prevention, invoices, payment, mobile, persistence")
