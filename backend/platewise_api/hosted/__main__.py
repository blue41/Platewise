"""python -m platewise_api.hosted: the hosted app as one server process, on HOST (0.0.0.0) and PORT (8080).

One process only: the relay's long poll and the waiting depth requests meet in this process's memory."""
import os

import uvicorn

if __name__ == "__main__":
    uvicorn.run("platewise_api.hosted.app:app", factory=True, host=os.environ.get("HOST", "0.0.0.0"),
                port=int(os.environ.get("PORT", "8080")), workers=1, proxy_headers=True, log_level="info")
