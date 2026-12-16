"""Install lab controller: plays one installation through the wizard API, then checks the result from outside.

Runs in the Playwright image (network of the lab), with the run file written by lab.sh:
  {"scenario", "wizard_url", "app_url", "plan", "drive"}  → results appended to the steps file (JSON)
« drive »: « screens » (default) plays the wizard by its screens in a browser; « api » calls its API directly.
Every step is recorded (name, ok, seconds, detail) even when an earlier one failed, so the report says how far it got.
"""
from __future__ import annotations

import json
import ssl
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

run = json.loads(Path(sys.argv[1]).read_text())
out = Path(sys.argv[2])
steps: list[dict] = json.loads(out.read_text()) if out.exists() else []
CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE  # lab certificates are self-signed


def save() -> None:
    out.write_text(json.dumps(steps, indent=2, ensure_ascii=False))


def step(name: str, fn) -> object:
    started = time.monotonic()
    try:
        detail, ok = fn(), True
    except Exception as exc:  # the report says why
        detail, ok = f"{type(exc).__name__}: {exc}"[:800], False
    steps.append({"step": name, "ok": ok, "seconds": round(time.monotonic() - started, 1), "detail": detail, "by": "controller"})
    save()
    print(("OK  " if ok else "KO  ") + name, "·", str(detail)[:160], flush=True)
    return detail if ok else None


def http(method: str, url: str, body: dict | None = None, timeout: int = 60) -> tuple[int, object]:
    data = json.dumps(body).encode() if body is not None else None
    headers = {"content-type": "application/json"}
    if url.startswith(run["wizard_url"]):  # the wizard answers only who has its link (make wizard)
        headers["X-Wizard-Token"] = run.get("wizard_token", "")
    request = urllib.request.Request(url, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=timeout, context=CTX) as response:
            raw = response.read()
            return response.status, (json.loads(raw) if raw[:1] in (b"{", b"[") else raw.decode("utf-8", "replace"))
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read().decode("utf-8", "replace")[:500]


wizard, app, plan = run["wizard_url"], run["app_url"], run["plan"]


def wizard_up():
    for _ in range(60):
        try:
            if http("GET", f"{wizard}/health", timeout=5)[0] == 200:
                return "le wizard répond"
        except OSError:
            pass
        time.sleep(3)
    raise RuntimeError("le wizard ne répond pas en 3 min")


def database_check():
    code, body = http("POST", f"{wizard}/api/server/check", plan["server"])
    if code != 200 or not body.get("ready"):
        raise RuntimeError(f"HTTP {code} : {body}")
    return f"{body['version']}, {body['latency_ms']} ms, droits complets"


def install():
    code, body = http("POST", f"{wizard}/api/install", plan, timeout=600)
    if code != 200 or not body.get("ok"):
        raise RuntimeError(f"HTTP {code} : {json.dumps(body, ensure_ascii=False)[:600]}")
    return "bases, comptes, paquets SQL, administrateur : " + ", ".join(s.get("label", "?") for s in body.get("steps", []))[:400]


def deploy():
    last, deadline = None, time.monotonic() + 1800
    while time.monotonic() < deadline:
        _code, status = http("GET", f"{wizard}/api/deploy", timeout=10)
        if isinstance(status, dict):
            if status.get("phase") != (last or {}).get("phase"):
                print("    ·", status.get("state"), status.get("phase"), flush=True)
            last = status
            if status.get("state") == "done":
                return {"phases": status.get("phases"), "app_url": status.get("app_url")}
            if status.get("state") == "failed":
                raise RuntimeError(f"phase {status.get('phase')} : " + " | ".join(status.get("log") or [])[-700:])
        time.sleep(5)
    raise RuntimeError(f"déploiement non terminé en 30 min (dernier état : {last})")


def login_page():
    for _ in range(40):
        code, _body = http("GET", f"{app}/login", timeout=10)
        if code == 200:
            return f"{app}/login → 200"
        time.sleep(3)
    raise RuntimeError(f"{app}/login → {code}")


def first_sign_in():
    from playwright.sync_api import sync_playwright

    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_context(ignore_https_errors=True).new_page()
        errors: list[str] = []
        page.on("console", lambda m: m.type == "error" and errors.append(m.text[:120]))
        page.goto(f"{app}/login", wait_until="load")
        page.fill("input[name=username]", plan["admin"]["username"])
        page.fill("input[name=password]", plan["admin"]["password"])
        page.click(".lg__submit")
        page.wait_for_timeout(4000)
        path = page.url.split("//", 1)[-1].split("/", 1)[-1]
        browser.close()
        # A temporary password: the application asks for a new one first (/password); any other page is signed in
        if path.startswith("login"):
            raise RuntimeError(f"toujours sur /login ({errors[:2]})")
        return f"connecté, redirigé vers /{path}" + (f" · erreurs console : {errors[:2]}" if errors else "")


SETUP_ZONE = "Zone du labo"


def first_setup():
    """The first start (/setup) played as an administrator does it: modules, a zone, the directory and the file server
    left for later (local accounts; a lab has neither), then « ready » and the dashboard, which no longer sends to
    /setup. In French (Accept-Language), the language of the documentation."""
    from playwright.sync_api import sync_playwright

    shots = Path(sys.argv[2]).parent / "screens"
    shots.mkdir(exist_ok=True)
    done: list[str] = []
    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_context(ignore_https_errors=True, locale="fr-FR").new_page()
        try:
            page.goto(f"{app}/login", wait_until="load")
            page.fill("input[name=username]", plan["admin"]["username"])
            page.fill("input[name=password]", plan["admin"]["password"])
            page.click(".lg__submit")
            # Signed in: sent to /password (a temporary password) or to /setup (a new installation)
            page.wait_for_url(lambda url: any(f"/{path}" in url for path in ("password", "setup", "dashboard")), timeout=30000)
            # A temporary password (native installation): changed first, as a person does; kept for what follows
            if "/password" in page.url:
                renewed = plan["admin"]["password"] + "-1"
                page.fill("#pw-current", plan["admin"]["password"])
                page.fill("#pw-next", renewed)
                page.fill("#pw-confirm", renewed)
                page.click("button.b2s-btn-primary")
                page.wait_for_url(lambda url: "/password" not in url, timeout=30000)
                plan["admin"]["password"] = renewed
                done.append("mot de passe provisoire changé")
            page.wait_for_url("**/setup", timeout=30000)
            heading = page.locator(".sp h2")
            cont = page.get_by_role("button", name="Continuer", exact=True)

            heading.first.wait_for(timeout=30000)
            page.screenshot(path=str(shots / "setup-1-debut.png"), full_page=True)
            # The modules chosen in the wizard already: /setup resumes at the zone; else they are confirmed here
            if heading.filter(has_text="BornToShare").count():
                cont.click()
                done.append("modules : gouvernance")
            else:
                done.append("modules déjà choisis au wizard")

            heading.filter(has_text="zone").wait_for(timeout=30000)
            page.fill("#sp-zone-name", SETUP_ZONE)
            cont.click()
            done.append(f"zone « {SETUP_ZONE} »")

            heading.filter(has_text="annuaire").wait_for(timeout=30000)
            page.get_by_role("button", name="Passer : comptes locaux").click()
            done.append("annuaire passé (comptes locaux)")

            heading.filter(has_text="serveur de fichiers").wait_for(timeout=30000)
            page.get_by_role("button", name="Passer : plus tard").click()
            done.append("serveur de fichiers passé")

            # Without directory nor server, identities, roles and folders are skipped: the last step comes next
            heading.filter(has_text="BornToShare est prêt").wait_for(timeout=30000)
            page.screenshot(path=str(shots / "setup-2-pret.png"), full_page=True)
            page.get_by_role("button", name="Aller au tableau de bord").click()
            page.wait_for_url("**/dashboard", timeout=30000)
            # The first start is over: the console opens directly, never sent back to /setup
            page.goto(f"{app}/dashboard", wait_until="load")
            page.wait_for_timeout(2000)
            if "/setup" in page.url:
                raise RuntimeError("renvoyé vers /setup après « BornToShare est prêt »")
            page.screenshot(path=str(shots / "setup-3-tableau-de-bord.png"), full_page=True)
            done.append("tableau de bord, plus de renvoi vers /setup")
            # Settings › Installation: the way it was installed, as the administrator reads it afterwards
            page.goto(f"{app}/admin/advanced-settings/installation", wait_until="load")
            page.locator("h3", has_text="Cette installation").wait_for(timeout=30000)
            scheme = "HTTPS" if app.startswith("https://") else "HTTP"
            badge = page.locator(".badge").first.inner_text().strip()
            if badge != scheme:
                raise RuntimeError(f"Réglages › Installation montre {badge}, l'interface est en {scheme}")
            if not page.get_by_text("Terminé", exact=False).count():
                raise RuntimeError("Réglages › Installation : premier démarrage non terminé")
            page.screenshot(path=str(shots / "setup-4-installation.png"), full_page=True)
            done.append(f"Réglages › Installation : {scheme}, premier démarrage terminé")
        except Exception as exc:
            page.screenshot(path=str(shots / "setup-echec.png"), full_page=True)
            # What the page showed instead: its headings and the start of its text
            shown = " | ".join(page.locator("h1, h2").all_inner_texts())[:200]
            text = " ".join(page.locator("body").inner_text().split())[:300]
            raise RuntimeError(f"après [{' ; '.join(done)}], sur /{page.url.split('/', 3)[-1]} : {str(exc).splitlines()[0]} "
                               f"· titres : {shown} · page : {text}") from exc
        finally:
            browser.close()
    return " ; ".join(done)


def fives_page():
    """The 5S module working after the installation: its page shows the folders (from fives-analytics), no error page."""
    from playwright.sync_api import sync_playwright

    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_context(ignore_https_errors=True).new_page()
        answers: dict[str, int] = {}
        page.on("response", lambda r: "/api/modules/fives/" in r.url and answers.setdefault(r.url.split("/api/modules/fives/")[1].split("?")[0], r.status))
        page.goto(f"{app}/login", wait_until="load")
        page.fill("input[name=username]", plan["admin"]["username"])
        page.fill("input[name=password]", plan["admin"]["password"])
        page.click(".lg__submit")
        page.wait_for_timeout(4000)
        # A temporary password (native installation): changed first, as a person does; the new one kept for what follows
        if "/password" in page.url:
            renewed = plan["admin"]["password"] + "-5S"
            page.fill("#pw-current", plan["admin"]["password"])
            page.fill("#pw-next", renewed)
            page.fill("#pw-confirm", renewed)
            page.click("button.b2s-btn-primary")
            page.wait_for_timeout(4000)
            plan["admin"]["password"] = renewed
        # A new installation has no storage root yet: the pages lead to /setup, so the module is asked as they ask it,
        # through the BFF with the session — its health, then a search that reads the inventory (fives-analytics)
        for route in ("health", "files/search?q=x"):
            answers[route.split("?")[0]] = page.request.get(f"{app}/api/modules/fives/{route}").status
        page.goto(f"{app}/five-s/explore", wait_until="load")
        page.wait_for_timeout(3000)
        failed = page.get_by_text("Une erreur est survenue").count()
        where = page.url.split("/", 3)[-1]
        browser.close()
        if failed or any(code >= 400 for code in answers.values()):
            raise RuntimeError(f"page 5S : /{where}, réponses du module {answers}")
        return f"/{where}, réponses du module : {answers}"


def drive_screens() -> None:
    """The wizard played by its screens, as a person would: mode, modules (the 5S license), placement (the server of
    PostgreSQL, the annex), prerequisites, PostgreSQL (a wrong password first), bases, interface, network (annex),
    administrator (a weak password first), summary, then both stages."""
    from playwright.sync_api import sync_playwright

    deploy_plan = plan["deploy"]
    annex = deploy_plan["mode"] != "containers" and deploy_plan["web"].get("location") == "annex"
    shots = Path(sys.argv[2]).parent / "screens"
    shots.mkdir(exist_ok=True)
    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_context(viewport={"width": 1440, "height": 1000}).new_page()
        page.set_default_timeout(30000)
        shown = lambda sid: page.locator(f'section[data-id="{sid}"]:not([hidden])')  # noqa: E731
        can_go = lambda: page.locator("#f_next").is_enabled()  # noqa: E731

        def text(sid: str) -> str:
            return " ".join(shown(sid).inner_text().split())[:500]

        def next_to(sid: str) -> None:
            if not can_go():
                raise RuntimeError(f"« Suivant » bloqué ({page.locator('#f_note').inner_text()[:200]})")
            page.click("#f_next")
            shown(sid).wait_for()

        def choose_mode():
            # The link make wizard printed: the token, then a cookie
            page.goto(f"{wizard}/?token={run.get('wizard_token', '')}", wait_until="load")
            page.click(f'button.mode[data-mode="{deploy_plan["mode"]}"]')
            shown("modules").wait_for()
            return page.locator("#w_mode").inner_text()

        def placement():
            # The server of PostgreSQL in the table; the annex: one field (resolved by the host), its account, its check
            server = plan["server"]
            page.fill("#s_host", server["host"]); page.fill("#s_port", str(server["port"]))
            checked = f"PostgreSQL {server['host']}:{server['port']}"
            if annex:
                net = deploy_plan["network"]
                page.click('section[data-id="placement"] [data-web="annex"]')
                page.locator("#p_annex:not([hidden])").wait_for()
                page.fill("#n_host", net["web_host"])
                page.locator("#n_addr:has-text('→')").wait_for(timeout=30000)
                page.fill("#n_user", net["ssh_user"])
                # The key of the annex is the one of the lab (B2S_WEB_SSH_KEY): no password to type
                page.click("#n_check")
                page.wait_for_function("() => document.querySelector('#n_check_hint').textContent.startsWith('Lu')", timeout=60000)
                checked += f" · annexe {net['web_host']} → {page.input_value('#n_ip')}, vérifiée"
            page.wait_for_timeout(300)
            next_to("prereq")
            return checked

        def prerequisites():
            page.wait_for_timeout(500)
            rows = page.locator("#p_list .row").all_inner_texts()
            bad = [" ".join(r.split()) for r in page.locator("#p_list .row:has(.dot.is-bad)").all_inner_texts()]
            if not can_go():
                raise RuntimeError(f"« Suivant » bloqué aux prérequis : {bad[:3]}")
            detail = text("prereq")
            next_to("db")
            return detail[:300] + (" · annexe : " + "; ".join(" ".join(r.split())[:70] for r in rows if "(annexe)" in r) if annex else "")

        def wrong_db_password():
            server = plan["server"]
            page.fill("#s_user", server["user"])
            page.fill("#s_password", "not-the-password")
            page.click("#s_test")
            page.locator("#s_result.is-error").wait_for()
            if can_go():
                raise RuntimeError("« Suivant » ouvert malgré une connexion refusée")
            return "refusé : " + " ".join(page.locator("#s_result").inner_text().split())[:200] + " · Suivant bloqué"

        def database():
            page.fill("#s_password", plan["server"]["password"])
            page.click("#s_test")
            page.locator("#s_result.stats").wait_for()
            detail = " ".join(page.locator("#s_result").inner_text().split())[:200]
            next_to("bases")
            return detail

        def bases():
            app_plan = plan["app"]
            for field, key in (("a_db", "db_name"), ("a_log", "logging_db_name"), ("a_user", "user"), ("a_migrate", "migrate_user")):
                page.fill(f"#{field}", app_plan[key])
            fives = plan.get("fives")
            detail = ", ".join(app_plan.values())
            if fives:
                # The database, the account and the inventory of the 5S module: on this step since the modules come first
                page.locator("#m_fields:not([hidden])").wait_for(timeout=15000)
                page.fill("#m_db", fives["db_name"])
                page.fill("#m_user", fives["user"])
                analytics = fives.get("analytics") or {"where": "here"}
                page.select_option("#m_where", analytics["where"])
                if analytics["where"] == "database":
                    page.fill("#m_ssh_user", analytics["ssh_user"])
                    page.fill("#m_ssh_key", analytics["ssh_key"])
                detail += f" · 5S {fives['db_name']}, inventaire " + ("serveur de la base" if analytics["where"] == "database" else "ce serveur")
            next_to("web")
            return detail

        def web_screen():
            web = deploy_plan["web"]
            if deploy_plan["mode"] == "containers":
                page.fill("#c_origin", web["origin"]); page.fill("#c_port", str(web["published_port"]))
            else:
                page.fill("#h_name", web["server_name"]); page.fill("#h_port", str(web["https_port"]))
                page.fill("#h_cert", web["cert"]); page.fill("#h_key", web["key"])
            next_to("network" if annex else "admin")
            return json.dumps(web, ensure_ascii=False)

        def network():
            net = deploy_plan["network"]
            # The annex itself (server, address, SSH) was given and checked in the prerequisites
            for field, key in (("n_api", "api_host"), ("n_auth", "auth_port"), ("n_core", "core_port"), ("n_fives", "fives_port")):
                # The port of the 5S module shows only when the module is chosen
                if page.locator(f"#{field}").is_visible():
                    page.fill(f"#{field}", str(net[key]))
            page.wait_for_timeout(300)
            if can_go():
                raise RuntimeError("« Suivant » ouvert avant la vérification depuis l'annexe")
            # Certificate and key on the annex, its IP, the name of this server seen from it (scripts/web/check-annex.sh)
            page.click("#n_check2")
            page.locator("#n_list").get_by_text("Ce serveur, vu de l’annexe").wait_for(timeout=60000)
            page.wait_for_timeout(500)
            rows = [" ".join(r.split())[:90] for r in page.locator("#n_list .row").all_inner_texts()]
            if not can_go():
                raise RuntimeError(f"« Suivant » bloqué après la vérification depuis l'annexe : {rows}")
            next_to("admin")
            return f"annexe {net['web_host']} ({net['web_ip']}), API {net['api_host']} · " + "; ".join(rows)

        def modules():
            fives = plan.get("fives")
            if not fives:
                next_to("placement")
                return "gouvernance des accès"
            # The 5S module: its license checked here (offline), then its database, its account, where its inventory is
            page.click('button.mod[data-mod="fives"]')
            page.fill("#l_key", plan["license"])
            page.click("#l_check")
            page.locator("#l_result.is-ok").wait_for(timeout=15000)
            page.screenshot(path=str(shots / "modules-5s.png"), full_page=True)
            next_to("placement")
            return "gouvernance + 5S (licence vérifiée)"

        def weak_admin_password():
            admin = plan["admin"]
            page.fill("#u_name", admin["username"]); page.fill("#u_email", admin.get("email") or "")
            page.fill("#u_password", "court"); page.fill("#u_confirm", "court")
            if can_go():
                raise RuntimeError("« Suivant » ouvert avec un mot de passe faible")
            return "Suivant bloqué ; règles : " + " ".join(page.locator("#u_rules").inner_text().split())[:200]

        def administrator():
            page.fill("#u_password", plan["admin"]["password"]); page.fill("#u_confirm", plan["admin"]["password"])
            next_to("ready")
            return plan["admin"]["username"]

        def summary():
            page.wait_for_timeout(500)
            page.screenshot(path=str(shots / "recapitulatif.png"), full_page=True)
            return text("ready")

        def stage_one():
            page.click("#f_next")  # « Préparer »
            page.locator('section[data-id="done1"]:not([hidden]), #f_next:has-text("Relancer")').first.wait_for(timeout=600000)
            detail = " ".join(page.locator("#p1_list").inner_text().split())[:500]
            if not shown("done1").count():
                raise RuntimeError("préparation arrêtée : " + detail)
            return detail

        def stage_two():
            page.click("#f_next")  # « Suivre le déploiement »
            page.locator('section[data-id="done2"]:not([hidden]), #p2_failed:not([hidden])').first.wait_for(timeout=1800000)
            phases = " ".join(page.locator("#p2_list").inner_text().split())[:400]
            page.screenshot(path=str(shots / "fin.png"), full_page=True)
            if not shown("done2").count():
                raise RuntimeError("déploiement arrêté : " + " ".join(page.locator("#p2_log").inner_text().split())[-500:])
            return f"{phases} · {page.locator('#d2_url').inner_text()}"

        sequence = [("écran : choix du mode", choose_mode), ("écran Modules", modules), ("écran Placement", placement),
                    ("écran Prérequis : aucun point bloquant", prerequisites),
                    ("écran PostgreSQL : mauvais mot de passe refusé", wrong_db_password), ("écran PostgreSQL : connexion testée", database),
                    ("écran Bases et comptes SQL", bases), ("écran Interface", web_screen)]
        if annex:
            sequence.append(("écran Réseau entre serveurs (SSH)", network))
        sequence += [("écran Administrateur : mot de passe faible refusé", weak_admin_password),
                     ("écran Administrateur", administrator), ("écran Récapitulatif", summary),
                     ("étape 1 Préparer (bases, comptes, administrateur)", stage_one),
                     ("étape 2 Déploiement suivi à l'écran", stage_two)]
        for name, fn in sequence:
            if step(name, fn) is None:
                page.screenshot(path=str(shots / "echec.png"), full_page=True)
                break
        browser.close()


step("wizard: démarré", wizard_up)
if run.get("drive", "screens") == "screens":
    drive_screens()
elif step("wizard: serveur PostgreSQL vérifié", database_check) is not None and step("wizard: installation", install) is not None:
    step("déploiement automatique (after-wizard + deploy.sh)", deploy)
step("interface: page de connexion", login_page)
step("parcours: première connexion de l'administrateur", first_sign_in)
if run.get("first_setup"):
    step("parcours: premier démarrage (/setup) jusqu'au tableau de bord", first_setup)
if plan.get("fives"):
    step("parcours: page 5S (fives-analytics)", fives_page)
