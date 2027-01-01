"""Offline host test: compile the production iOS worker against an in-memory transport."""
import plistlib
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

# Inspect the exact Settings bundle that goes into the unsigned test app.
build = Path("scripts/build-ios-ipa.sh").read_text(encoding="utf-8")
settings = build.split("<<'PLIST'\n", 1)[1].split("\nPLIST", 1)[0]
toggles = [item for item in plistlib.loads(settings.encode())["PreferenceSpecifiers"]
           if item.get("Key") == "native_ui_enabled"]
assert len(toggles) == 1 and toggles[0]["Type"] == "PSToggleSwitchSpecifier"
assert toggles[0]["DefaultValue"] is False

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

# Compile the original iOS notification cache and lookup against a temporary
# app cache directory; no notification is sent and no real profile is opened.
manager = (src / "session_manager/mod.rs").read_text(encoding="utf-8")
start = manager.index("pub struct NotificationClickTarget {")
routes = manager[manager.rindex("#[derive", 0, start):start] + definition(manager, "pub struct NotificationClickTarget {")
routes += definition(manager, "impl NotificationClickTarget {")
routes += "impl SessionManager {\n"
for signature in ("pub(crate) fn restore_notification_routes(", "fn save_notification_routes(", "pub fn take_notification_target("):
    start = manager.index(signature)
    routes += manager[start:manager.index("\n  }", start)] + "\n  }\n"
routes += "}\n"
routes += definition((src / "lib.rs").read_text(encoding="utf-8"), "async fn deliver_manager_notifications(")

with TemporaryDirectory() as root:
    d = Path(root)
    (d / "src").mkdir()
    (d / "src/model.rs").write_text(model, encoding="utf-8")
    (d / "src/routes.rs").write_text(routes, encoding="utf-8")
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
sha2="0.10"
tokio={version="1",features=["rt","time","sync","test-util"]}
''', encoding="utf-8")
    run(["cargo", "test", "--offline", "--lib"], cwd=d, check=True)
