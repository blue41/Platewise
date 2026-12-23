"""The entry of the hosted Platewise on a serverless Python host, as with the Sim: the host looks for a callable named
`app` in this file (here ASGI). vercel.json sends every address here. The app itself is
backend/platewise_api/hosted/serverless.py; see backend/HOSTING.md."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "backend"))

from platewise_api.hosted.serverless import app  # noqa: E402,F401
