
#!/usr/bin/env bash
set -Eeuo pipefail

#Built based on the deploy.ps1 script. Will delete and overwrite any old ImmersiveAI.dev module.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

CONFIGURATION="${1:-Release}"
SUPPLIED_GAME_FOLDER="${2:-}"

resolve_game_folder "$SUPPLIED_GAME_FOLDER"

MODULES_DIR="$GAME_FOLDER/Modules"
DEV_DIR="$MODULES_DIR/ImmersiveAI.Dev"

BUILD_DIR="$REPO_ROOT/src/ImmersiveAI.Module/bin/$CONFIGURATION"
SOURCE_MODULE="$REPO_ROOT/module"

STAGE_DIR=""
BACKUP_DIR=""

cleanup() {
    local status=$?

    # If promotion failed after moving the old module aside,
    # restore it when the target directory is absent.
    if [[ -n "$BACKUP_DIR" && -d "$BACKUP_DIR" ]]; then
        if [[ ! -e "$DEV_DIR" ]]; then
            echo "Restoring previous development module..."
            mv "$BACKUP_DIR" "$DEV_DIR" || {
                echo "ERROR: Could not restore previous module from:"
                echo "  $BACKUP_DIR"
                echo "Please restore it manually."
            }
        else
            rm -rf "$BACKUP_DIR"
        fi
    fi

    if [[ -n "$STAGE_DIR" && -d "$STAGE_DIR" ]]; then
        rm -rf "$STAGE_DIR"
    fi

    return "$status"
}
trap cleanup EXIT

echo "Game folder:"
echo "  $GAME_FOLDER"
echo
echo "Development module target:"
echo "  $DEV_DIR"
echo

build_mod "$CONFIGURATION"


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

# Assemble the complete new module away from the live target.
STAGE_DIR="$(mktemp -d "$MODULES_DIR/.ImmersiveAI.Dev.stage.XXXXXX")"
BIN_DIR="$STAGE_DIR/bin/Win64_Shipping_Client"

mkdir -p "$BIN_DIR"

# Create a development-specific manifest.
python3 - "$SOURCE_MODULE/SubModule.xml" "$STAGE_DIR/SubModule.xml" <<'PY'
import pathlib
import sys
import xml.etree.ElementTree as ET

source = pathlib.Path(sys.argv[1])
destination = pathlib.Path(sys.argv[2])

parser = ET.XMLParser(
    target=ET.TreeBuilder(insert_comments=True)
)
tree = ET.parse(source, parser=parser)
root = tree.getroot()

def local_name(tag):
    return tag.rsplit("}", 1)[-1]

if local_name(root.tag) != "Module":
    sys.exit("ERROR: SubModule.xml root element is not Module.")

def get_direct_child(name):
    matches = [
        element for element in root
        if local_name(element.tag) == name
    ]

    if len(matches) != 1:
        sys.exit(
            f"ERROR: Expected exactly one top-level {name} element; "
            f"found {len(matches)}."
        )

    return matches[0]

module_id = get_direct_child("Id")
module_name = get_direct_child("Name")

if module_id.get("value") != "ImmersiveAI":
    sys.exit(
        "ERROR: Unexpected top-level module ID: "
        f"{module_id.get('value')!r}"
    )

if module_name.get("value") != "Immersive AI":
    sys.exit(
        "ERROR: Unexpected top-level module name: "
        f"{module_name.get('value')!r}"
    )

module_id.set("value", "ImmersiveAI.Dev")
module_name.set("value", "Immersive AI (dev)")

ET.register_namespace(
    "xsi",
    "http://www.w3.org/2001/XMLSchema-instance"
)

tree.write(
    destination,
    encoding="UTF-8",
    xml_declaration=True
)
PY

# Copy required and optional assemblies.
cp -f "$BUILD_DIR/ImmersiveAI.dll" "$BIN_DIR/"
cp -f "$BUILD_DIR/ImmersiveAI.Core.dll" "$BIN_DIR/"

copy_optional "$BUILD_DIR/Newtonsoft.Json.dll" "$BIN_DIR/"
copy_optional "$BUILD_DIR/0Harmony.dll" "$BIN_DIR/"
copy_optional "$SOURCE_MODULE/lib/0Harmony.LICENSE.txt" "$BIN_DIR/"

# Copy GUI contents.
copy_directory_contents "$SOURCE_MODULE/GUI" "$STAGE_DIR/GUI"

# Copy voices into the new development module.
if [[ -d "$SOURCE_MODULE/Voices" ]]; then
    mkdir -p "$STAGE_DIR/Voices"
    copy_directory_contents "$SOURCE_MODULE/Voices" "$STAGE_DIR/Voices"

    # pocket.safetensors is intentionally not deployed.
    find "$STAGE_DIR/Voices" -type f -name "pocket.safetensors" \
        -print -delete
fi

VOICE_COUNT=0
if [[ -d "$STAGE_DIR/Voices" ]]; then
    VOICE_COUNT="$(find "$STAGE_DIR/Voices" -type f -name "voice.json" | wc -l)"
fi

# Replace the old dev deployment only after the new one is ready.
if [[ -e "$DEV_DIR" ]]; then
    BACKUP_DIR="$MODULES_DIR/.ImmersiveAI.Dev.backup.$$"
    if [[ -e "$BACKUP_DIR" ]]; then
        echo "ERROR: Backup path already exists:"
        echo "  $BACKUP_DIR"
        exit 1
    fi

    mv "$DEV_DIR" "$BACKUP_DIR"
fi

if ! mv "$STAGE_DIR" "$DEV_DIR"; then
    echo "ERROR: Could not install the new development module."
    exit 1
fi
STAGE_DIR=""

# New deployment is in place; the previous copy is no longer needed.
if [[ -n "$BACKUP_DIR" && -d "$BACKUP_DIR" ]]; then
    rm -rf "$BACKUP_DIR"
    BACKUP_DIR=""
fi

echo
echo "Development deployment complete."
echo "  Module: $DEV_DIR"
echo "  Voices: $VOICE_COUNT"
echo
echo "In the Bannerlord launcher:"
echo "  Enable:  Immersive AI (dev)"
echo "  Disable: Workshop version of Immersive AI"
