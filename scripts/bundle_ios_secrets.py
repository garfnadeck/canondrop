#!/usr/bin/env python3
"""
CanonDrop Build-Time OAuth Config Bundler (iOS)
Reads ../secrets.properties (gitignored) and writes an obfuscated binary blob
into the built .app bundle as `oauth_config.dat`.
- Never commits keys to Git.
- Never stores plaintext keys inside the app binary.
- Safe on public clones (writes empty config if secrets.properties is absent).
"""

import json
import os
import secrets
import sys


def load_properties(path: str) -> dict:
    props = {}
    if not os.path.isfile(path):
        return props
    with open(path, "r", encoding="utf-8") as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            props[k.strip()] = v.strip()
    return props


def encode_payload(data: dict) -> bytes:
    raw = json.dumps(data, separators=(",", ":")).encode("utf-8")
    pad = secrets.token_bytes(32)
    # Version 1 header: b"CD01" + 32-byte random pad + XOR-encoded UTF-8 JSON
    encoded = bytes(b ^ pad[i % len(pad)] for i, b in enumerate(raw))
    return b"CD01" + pad + encoded


def main() -> int:
    if len(sys.argv) < 3:
        print("Usage: bundle_ios_secrets.py <secrets.properties> <output_path>", file=sys.stderr)
        return 1

    props_path = sys.argv[1]
    out_path = sys.argv[2]

    props = load_properties(props_path)
    payload = {
        "google_ios_client_id": props.get("GOOGLE_IOS_CLIENT_ID", ""),
        "adobe_lightroom_client_id": props.get("ADOBE_LIGHTROOM_CLIENT_ID", ""),
        "adobe_lightroom_client_secret": props.get("ADOBE_LIGHTROOM_CLIENT_SECRET", ""),
        "adobe_lightroom_redirect_uri": props.get("ADOBE_LIGHTROOM_REDIRECT_URI", ""),
    }

    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    with open(out_path, "wb") as f:
        f.write(encode_payload(payload))

    configured = [k for k, v in payload.items() if v]
    print(f"[CanonDrop] Bundled oauth_config.dat ({len(configured)} keys configured)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
