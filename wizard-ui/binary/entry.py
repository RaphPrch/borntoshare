"""Entry point of the wizard as a single executable (PyInstaller): the same application as the container, its pages
and its SQL packs inside. Started by scripts/wizard-native.sh; WIZARD_PORT and SECRETS_DIR as with the container.
« b2s-wizard db … » runs the database tool of the scripts instead (backend/app/db_tool.py)."""
import os
import sys

if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "db":
        from backend.app.db_tool import main

        raise SystemExit(main(sys.argv[2:]))

    import uvicorn

    from backend.app.main import app

    uvicorn.run(app, host=os.environ.get("WIZARD_HOST", "0.0.0.0"), port=int(os.environ.get("WIZARD_PORT", "8080")), log_level="info")
