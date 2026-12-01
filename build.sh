#!/usr/bin/env bash

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

#Assumes a correctly set up project environment.

export DOTNET_ROOT="$PROJECT_ROOT/.dotnet"
export PATH="$DOTNET_ROOT:$PATH"
export DOTNET_CLI_HOME="$PROJECT_ROOT/.dotnet-home"
export NUGET_PACKAGES="$PROJECT_ROOT/.nuget/packages"

case "${1:-build}" in
    build)
        dotnet build "$PROJECT_ROOT" -c Release
        ;;
    test)
        dotnet test "$PROJECT_ROOT" -c Release
        ;;
    clean)
        dotnet clean "$PROJECT_ROOT" -c Release
        ;;
    *)
        echo "Usage: $0 [build|test|clean]"
        exit 1
        ;;
esac
