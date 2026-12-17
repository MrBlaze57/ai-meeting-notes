"""Explicit integration test for encrypted disk images, using an empty temporary cache only."""
import os
from pathlib import Path
import secrets
import shutil
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "plugins/ai-meeting-notes/server"))
from core import MeetingError, Store
from storage import Vault

if __name__ == "__main__":
    root = Path(tempfile.mkdtemp(prefix="meeting-vault-test-")).resolve()
    vault = Vault(root / "cache")
    try:
        password = secrets.token_hex(24)
        store = Store(vault.home)
        folder, meta = store.create("Synthetic vault test", "import")
        prior = (folder / "meeting.json").read_bytes()
        backup = Path(vault.create(password))
        assert vault.status() == "unlocked" and (folder / "meeting.json").read_bytes() == prior
        assert (backup / folder.name / "meeting.json").read_bytes() == prior
        (folder / "proof").write_text("fixture only")
        vault.lock()
        assert vault.status() == "locked"
        try:
            Store(vault.home)
        except MeetingError:
            pass
        else:
            raise AssertionError("Closed volume allowed a plaintext fallback")
        vault.unlock(password)
        assert (folder / "proof").read_text() == "fixture only"
        assert not (backup / folder.name / "proof").exists()
        print("Verified encrypted copy, backup preservation, lock, unlock, and no plaintext fallback.")
    finally:
        if vault.mounted:
            vault.hdiutil(["detach", str(vault.mount)])
        if not vault.mounted:
            shutil.rmtree(root)
