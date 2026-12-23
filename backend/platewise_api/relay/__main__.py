"""python -m platewise_api.relay --url https://<the hosted app>

Runs in the foreground until Ctrl-C. Needs the Platewise server running on this Mac with depth on (127.0.0.1:8787)
and the hosted app's API key in the Keychain (service platewise-relay). Not installed as a service: see HOSTING.md."""
import argparse
import logging
import sys

from .relay import HostClient, Relay, read_keychain


def main() -> None:
    parser = argparse.ArgumentParser(prog="python -m platewise_api.relay")
    parser.add_argument("--url", required=True, help="the hosted app's address, https://...")
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")
    key = read_keychain()
    if not key:
        sys.exit("No API key in the Keychain (service platewise-relay). See backend/HOSTING.md, \"The relay\".")
    try:
        relay = Relay(HostClient(args.url, key))
    except ValueError as e:
        sys.exit(str(e))
    try:
        relay.run()
    except KeyboardInterrupt:
        pass
    finally:
        relay.stop()


if __name__ == "__main__":
    main()
