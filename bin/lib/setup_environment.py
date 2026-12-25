"""Create private local secrets once; existing user configuration is authoritative."""
import base64
import os
from pathlib import Path
import secrets
import tempfile
from setup_preflight import SetupError


def initialize_environment(root):
    marker = root / ".vxpipe" / "environment-initialized"
    if marker.exists() and not (root / ".env").exists():
        raise SetupError("missing .env, restore the original installation secrets from backup")
    create_if_missing(root)
    marker.touch(mode=0o600)


def create_if_missing(root):
    path = root / ".env"
    if path.exists() or path.is_symlink():
        print("Preserved existing .env", flush=True)
        return
    contents = ("# Local platform secrets generated once by bin/setup. Do not commit.\n"
                f"VXPIPE_ENCRYPTION_KEY={secrets.token_hex(32)}\n"
                f"SECRET_KEY_BASE={base64.b64encode(secrets.token_bytes(64)).decode()}\n")
    descriptor, temporary = tempfile.mkstemp(prefix=".env.setup.", dir=root / ".vxpipe")
    try:
        with os.fdopen(descriptor, "w") as stream:
            stream.write(contents)
            stream.flush()
            os.fsync(stream.fileno())
        try:
            os.link(temporary, path)
        except FileExistsError:
            print("Preserved existing .env", flush=True)
        else:
            print("Created private .env with local platform secrets", flush=True)
    finally:
        Path(temporary).unlink(missing_ok=True)
