"""Offline host test: compile the production iOS worker against an in-memory transport."""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

src = Path("src-tauri/src")
providers = (src / "providers.rs").read_text(encoding="utf-8")
storage = (src / "storage.rs").read_text(encoding="utf-8")


def definition(text, name):
    start = text.index(name)
    end = text.index("\n}", start) + 2
    return text[start:end] + "\n"


def record(name):
    start = storage.index(name)
    return storage[storage.rindex("#[derive", 0, start):start] + definition(storage, name)


model = "use serde::{Deserialize, Serialize}; use uuid::Uuid;\n"
model += providers[providers.index("#[derive"):providers.index("impl ProviderId")]
model += definition(providers, "impl ProviderId")
model += definition(providers, "pub fn is_valid_plugin_id")
model += definition(storage, "pub fn normalize_uuid")
for item in ("pub struct AccountKey {", "pub enum AuthState {", "pub struct AccountRecord {"):
    model += record(item)
model += definition(storage, "fn is_zero_u8")

with TemporaryDirectory() as root:
    d = Path(root)
    (d / "src").mkdir()
    (d / "src/model.rs").write_text(model, encoding="utf-8")
    (d / "src/lib.rs").write_bytes(Path("scripts/profile-test/native-accounts.rs").read_bytes())
    (d / "src/native_accounts.rs").write_bytes((src / "session_manager/native_accounts.rs").read_bytes())
    (d / "Cargo.toml").write_text('''[package]
name="native-accounts-test"
version="0.1.0"
edition="2021"
[dependencies]
serde={version="1",features=["derive"]}
serde_json="1"
uuid={version="1",features=["v4"]}
tokio={version="1",features=["rt","time","sync","test-util"]}
''', encoding="utf-8")
    run(["cargo", "test", "--offline", "--lib"], cwd=d, check=True)
