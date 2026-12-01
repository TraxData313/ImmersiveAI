
#!/usr/bin/env bash

#Used by deploy.sh and package.sh
#Built based on the powershell scripts but instead assume a project local copy of dotnet, keeping the environment contained.
set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

export DOTNET_ROOT="$REPO_ROOT/.dotnet"
export PATH="$DOTNET_ROOT:$PATH"
export DOTNET_CLI_HOME="$REPO_ROOT/.dotnet-home"
export NUGET_PACKAGES="$REPO_ROOT/.nuget/packages"

if [[ ! -x "$DOTNET_ROOT/dotnet" ]]; then
    echo "ERROR: Project-local .NET SDK not found at:"
    echo "  $DOTNET_ROOT/dotnet"
    echo
    echo "Install the .NET 8 SDK into the repository's .dotnet directory first."
    exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
    echo "ERROR: python3 is required by the build/deploy/package scripts."
    exit 1
fi

DOTNET="$DOTNET_ROOT/dotnet"

resolve_game_folder() {
    local supplied="${1:-}"
    local candidate=""

    if [[ -n "$supplied" ]]; then
        candidate="$supplied"
    else
        local props_file

        for props_file in \
            "$REPO_ROOT/Directory.Build.props.user" \
            "$REPO_ROOT/Directory.Build.props"; do

            [[ -f "$props_file" ]] || continue

            candidate="$(
                python3 - "$props_file" <<'PY'
import sys
import xml.etree.ElementTree as ET

path = sys.argv[1]
root = ET.parse(path).getroot()

for element in root.iter():
    if element.tag.split("}")[-1] == "GameFolder":
        value = (element.text or "").strip()
        if value:
            print(value)
            break
PY
            )"

            [[ -n "$candidate" ]] && break
        done
    fi

    if [[ -z "$candidate" ]]; then
        echo "ERROR: Could not determine the Bannerlord game folder."
        echo "Set GameFolder in Directory.Build.props.user or pass it as an argument."
        return 1
    fi

    if [[ ! -d "$candidate" ]]; then
        echo "ERROR: Game folder does not exist:"
        echo "  $candidate"
        return 1
    fi

    if [[ ! -d "$candidate/Modules" ||
          ! -d "$candidate/bin/Win64_Shipping_Client" ]]; then
        echo "ERROR: The supplied path does not look like a Bannerlord installation:"
        echo "  $candidate"
        echo "Expected to find Modules/ and bin/Win64_Shipping_Client/."
        return 1
    fi

    GAME_FOLDER="$(realpath "$candidate")"
    export GAME_FOLDER
}

build_mod() {
    local configuration="${1:-Release}"

    echo "Building Immersive AI ($configuration)..."

    "$DOTNET" build \
        "$REPO_ROOT/src/ImmersiveAI.Module/ImmersiveAI.Module.csproj" \
        -c "$configuration"
}

copy_optional() {
    local source="$1"
    local destination="$2"

    if [[ -f "$source" ]]; then
        cp -f "$source" "$destination"
    fi
}

copy_directory_contents() {
    local source="$1"
    local destination="$2"

    if [[ -d "$source" ]]; then
        mkdir -p "$destination"
        cp -a "$source/." "$destination/"
    fi
}
