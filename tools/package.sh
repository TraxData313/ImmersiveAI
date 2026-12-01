
#!/usr/bin/env bash
set -Eeuo pipefail

#Built based on package.ps1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

CONFIGURATION="${1:-Release}"

SOURCE_MODULE="$REPO_ROOT/module"
BUILD_DIR="$REPO_ROOT/src/ImmersiveAI.Module/bin/$CONFIGURATION"
DIST_DIR="$REPO_ROOT/dist"

FINAL_MODULE="$DIST_DIR/ImmersiveAI"

STAGE_ROOT=""
BACKUP_MODULE=""
BACKUP_ZIP=""
FINAL_ZIP=""

NEW_MODULE_INSTALLED=0
NEW_ZIP_INSTALLED=0

cleanup() {
    local status=$?

    if (( status != 0 )); then
        # Roll back any newly installed output.
        if (( NEW_ZIP_INSTALLED )) && [[ -n "$FINAL_ZIP" ]]; then
            rm -f "$FINAL_ZIP"
        fi

        if (( NEW_MODULE_INSTALLED )); then
            rm -rf "$FINAL_MODULE"
        fi

        # Restore previous outputs.
        if [[ -n "$BACKUP_MODULE" && -e "$BACKUP_MODULE" ]]; then
            mv "$BACKUP_MODULE" "$FINAL_MODULE" || {
                echo "ERROR: Could not restore previous package directory:"
                echo "  $BACKUP_MODULE"
            }
        fi

        if [[ -n "$BACKUP_ZIP" && -e "$BACKUP_ZIP" ]]; then
            mv "$BACKUP_ZIP" "$FINAL_ZIP" || {
                echo "ERROR: Could not restore previous ZIP:"
                echo "  $BACKUP_ZIP"
            }
        fi
    fi

    if [[ -n "$STAGE_ROOT" && -d "$STAGE_ROOT" ]]; then
        rm -rf "$STAGE_ROOT"
    fi

    return "$status"
}
trap cleanup EXIT

echo "Building release ($CONFIGURATION)..."
build_mod "$CONFIGURATION"

# Check required build outputs.
for file in \
    "$BUILD_DIR/ImmersiveAI.dll" \
    "$BUILD_DIR/ImmersiveAI.Core.dll"; do

    if [[ ! -f "$file" ]]; then
        echo "ERROR: Required build output not found:"
        echo "  $file"
        exit 1
    fi
done

if [[ ! -f "$SOURCE_MODULE/SubModule.xml" ]]; then
    echo "ERROR: Source manifest not found:"
    echo "  $SOURCE_MODULE/SubModule.xml"
    exit 1
fi

mkdir -p "$DIST_DIR"

# All new package content is assembled separately from existing output.
STAGE_ROOT="$(mktemp -d "$DIST_DIR/.ImmersiveAI.package.XXXXXX")"
STAGE_MODULE="$STAGE_ROOT/ImmersiveAI"
STAGE_BIN="$STAGE_MODULE/bin/Win64_Shipping_Client"

mkdir -p "$STAGE_BIN"

# Release manifest retains the normal Workshop identity.
cp -f "$SOURCE_MODULE/SubModule.xml" "$STAGE_MODULE/SubModule.xml"

# Copy required and optional assemblies.
cp -f "$BUILD_DIR/ImmersiveAI.dll" "$STAGE_BIN/"
cp -f "$BUILD_DIR/ImmersiveAI.Core.dll" "$STAGE_BIN/"

copy_optional "$BUILD_DIR/Newtonsoft.Json.dll" "$STAGE_BIN/"
copy_optional "$BUILD_DIR/0Harmony.dll" "$STAGE_BIN/"
copy_optional "$SOURCE_MODULE/lib/0Harmony.LICENSE.txt" "$STAGE_BIN/"

# Copy GUI contents.
copy_directory_contents "$SOURCE_MODULE/GUI" "$STAGE_MODULE/GUI"

# Validate and copy voice content.
if [[ -d "$SOURCE_MODULE/Voices" ]]; then

    python3 - "$SOURCE_MODULE/Voices" <<'PY'
import json
import pathlib
import sys

root = pathlib.Path(sys.argv[1])

# Add prohibited voice names or IDs here when required.
never_ship = []

never_ship_mark = "NOT FOR RELEASE"

# Symlinks in release voice content are not permitted.
symlinks = [path for path in root.rglob("*") if path.is_symlink()]
if symlinks:
    for path in symlinks:
        print(f"ERROR: Symlink found in voice source: {path}", file=sys.stderr)
    sys.exit(1)

# Pocket model files must never be shipped.
pocket_files = list(root.rglob("pocket.safetensors"))
if pocket_files:
    for path in pocket_files:
        print(f"ERROR: pocket.safetensors must not be packaged: {path}", file=sys.stderr)
    sys.exit(1)

voice_files = sorted(root.rglob("voice.json"))

for voice_file in voice_files:
    try:
        data = json.loads(voice_file.read_text(encoding="utf-8"))
    except Exception as exc:
        print(
            f"ERROR: Could not parse voice metadata {voice_file}: {exc}",
            file=sys.stderr,
        )
        sys.exit(1)

    if not isinstance(data, dict):
        print(
            f"ERROR: Voice metadata must be a JSON object: {voice_file}",
            file=sys.stderr,
        )
        sys.exit(1)

    folder_name = voice_file.parent.name
    name = str(data.get("Name") or "")
    voice_id = str(data.get("Id") or "")
    source = str(data.get("Source") or "")

    def normalize(value):
        return "".join(char.lower() for char in value if char.isalnum())

    identifiers = {
        normalize(folder_name),
        normalize(name),
        normalize(voice_id),
    }

    prohibited = {normalize(value) for value in never_ship}

    if identifiers & prohibited:
        print(
            f"ERROR: Voice is on the never-ship list: {voice_file.parent}",
            file=sys.stderr,
        )
        sys.exit(1)

    if never_ship_mark.casefold() in source.casefold():
        print(
            f"ERROR: Voice is marked '{never_ship_mark}': {voice_file.parent}",
            file=sys.stderr,
        )
        sys.exit(1)

print(f"Validated {len(voice_files)} voice(s).")
PY

    copy_directory_contents "$SOURCE_MODULE/Voices" "$STAGE_MODULE/Voices"

    if [[ ! -f "$SOURCE_MODULE/Voices/pocket-pack.json" ]]; then
        echo "WARNING: Voices/pocket-pack.json not found."
    fi
else
    echo "No Voices directory found; packaging without voices."
fi

VOICE_COUNT=0
if [[ -d "$STAGE_MODULE/Voices" ]]; then
    VOICE_COUNT="$(find "$STAGE_MODULE/Voices" -type f -name "voice.json" | wc -l)"
fi

# Reject symlinks anywhere in the release module.
SYMLINKS="$(find "$STAGE_MODULE" -type l -print)"
if [[ -n "$SYMLINKS" ]]; then
    echo "ERROR: Symlinks are not permitted in release content:"
    echo "$SYMLINKS"
    exit 1
fi

# Reject the executable extensions prohibited by the original script.
EXECUTABLES="$(
    find "$STAGE_MODULE" -type f \
        \( -iname '*.exe' -o -iname '*.com' -o -iname '*.scr' \
           -o -iname '*.bat' -o -iname '*.cmd' \) \
        -print
)"

if [[ -n "$EXECUTABLES" ]]; then
    echo "ERROR: Prohibited executable files found:"
    echo "$EXECUTABLES"
    exit 1
fi

# Read and sanitize the module version.
VERSION="$(
    python3 - "$STAGE_MODULE/SubModule.xml" <<'PY'
import re
import sys
import xml.etree.ElementTree as ET

root = ET.parse(sys.argv[1]).getroot()

version = "unversioned"

for element in root.iter():
    if element.tag.split("}")[-1] == "Version":
        value = (element.attrib.get("value") or "").strip()
        if value:
            version = value
            break

version = re.sub(r"[^A-Za-z0-9._-]", "", version)
print(version or "unversioned")
PY
)"

FINAL_ZIP="$DIST_DIR/ImmersiveAI_${VERSION}.zip"
STAGE_ZIP="$STAGE_ROOT/ImmersiveAI_${VERSION}.zip"

# Create the ZIP with a top-level ImmersiveAI/ directory.
python3 - "$STAGE_MODULE" "$STAGE_ZIP" <<'PY'
import pathlib
import sys
import zipfile

module = pathlib.Path(sys.argv[1])
archive = pathlib.Path(sys.argv[2])

with zipfile.ZipFile(
    archive,
    "w",
    compression=zipfile.ZIP_DEFLATED,
) as zf:
    for path in sorted(module.rglob("*")):
        if path.is_file():
            relative = pathlib.PurePosixPath("ImmersiveAI") / path.relative_to(module)
            zf.write(path, str(relative))
PY

# Verify the generated archive before touching existing output.
python3 - "$STAGE_ZIP" <<'PY'
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1], "r") as zf:
    bad_file = zf.testzip()

if bad_file:
    print(f"ERROR: ZIP validation failed at {bad_file}", file=sys.stderr)
    sys.exit(1)
PY

echo
echo "Package validation complete."
echo "  Version: $VERSION"
echo "  Voices:  $VOICE_COUNT"
echo "  ZIP:     $FINAL_ZIP"
echo

# Back up existing outputs before promotion.
if [[ -e "$FINAL_MODULE" ]]; then
    BACKUP_MODULE="$STAGE_ROOT/previous-ImmersiveAI"
    mv "$FINAL_MODULE" "$BACKUP_MODULE"
fi

if [[ -e "$FINAL_ZIP" ]]; then
    BACKUP_ZIP="$STAGE_ROOT/previous-package.zip"
    mv "$FINAL_ZIP" "$BACKUP_ZIP"
fi

# Install the staged module and archive.
mv "$STAGE_MODULE" "$FINAL_MODULE"
NEW_MODULE_INSTALLED=1

mv "$STAGE_ZIP" "$FINAL_ZIP"
NEW_ZIP_INSTALLED=1

# Both outputs are now installed successfully; discard backups.
if [[ -n "$BACKUP_MODULE" && -e "$BACKUP_MODULE" ]]; then
    rm -rf "$BACKUP_MODULE"
    BACKUP_MODULE=""
fi

if [[ -n "$BACKUP_ZIP" && -e "$BACKUP_ZIP" ]]; then
    rm -f "$BACKUP_ZIP"
    BACKUP_ZIP=""
fi

NEW_MODULE_INSTALLED=0
NEW_ZIP_INSTALLED=0

echo "Packaging complete."
echo "  Module directory: $FINAL_MODULE"
echo "  ZIP archive:      $FINAL_ZIP"
echo "  Voices:           $VOICE_COUNT"
echo
echo "Upload the ImmersiveAI directory or the ZIP archive as appropriate."
