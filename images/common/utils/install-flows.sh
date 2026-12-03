#!/bin/sh
# Install thin-edge.io flows from the GitHub releases of the tedge-flows-examples repository
#
# Usage:
#   install-flows.sh <flow>[@<version>] ...
#
# Examples:
#   install-flows.sh c8y-deploy-poll c8y-deploy-status c8y-deploy-operation
#   install-flows.sh c8y-deploy-poll@0.6.1
#
# Each flow is released with the tag "<flow>-v<version>". Without a version, the
# latest release of the flow is installed. The flows are installed via the flow
# software management plugin, so they are listed in the device's software list
# and can be updated or removed from Cumulocity like any other flow.
#
# Environment variables:
#   FLOWS_REPO      GitHub repository (default: thin-edge/tedge-flows-examples)
#   FLOWS_MAPPER    Mapper the flows are installed for (default: c8y)
#   GITHUB_TOKEN    Optional token, to avoid the rate limit of the GitHub API
set -e

FLOWS_REPO="${FLOWS_REPO:-thin-edge/tedge-flows-examples}"
FLOWS_MAPPER="${FLOWS_MAPPER:-c8y}"
FLOW_PLUGIN="${FLOW_PLUGIN:-/etc/tedge/sm-plugins/flow}"

if [ $# -eq 0 ]; then
    echo "Usage: $0 <flow>[@<version>] ..." >&2
    exit 1
fi

if [ ! -x "$FLOW_PLUGIN" ]; then
    echo "The flow software management plugin is not installed: $FLOW_PLUGIN" >&2
    exit 1
fi

# The mapper creates its flows directory when it starts for the first time, which
# has not happened yet when building an image
FLOWS_DIR="${TEDGE_CONFIG_DIR:-/etc/tedge}/mappers/$FLOWS_MAPPER/flows"
if [ ! -d "$FLOWS_DIR" ]; then
    mkdir -p "$FLOWS_DIR"
    if id tedge >/dev/null 2>&1; then
        chown tedge:tedge "$(dirname "$FLOWS_DIR")" "$FLOWS_DIR"
    fi
fi

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

github_api() {
    if [ -n "$GITHUB_TOKEN" ]; then
        curl -fsSL --retry 3 -H "Authorization: Bearer $GITHUB_TOKEN" "https://api.github.com/$1"
    else
        curl -fsSL --retry 3 "https://api.github.com/$1"
    fi
}

# Print the latest version of a flow, from the list of releases (newest first)
latest_version() {
    if [ ! -f "$TMP_DIR/releases.json" ]; then
        github_api "repos/$FLOWS_REPO/releases?per_page=100" > "$TMP_DIR/releases.json"
    fi
    grep -o "\"tag_name\": *\"$1-v[^\"]*\"" "$TMP_DIR/releases.json" \
        | head -n1 \
        | sed "s/.*\"$1-v\([^\"]*\)\"/\1/"
}

for item in "$@"; do
    name="${item%@*}"
    version=""
    case "$item" in
        *@*) version="${item#*@}" ;;
    esac
    if [ -z "$version" ] || [ "$version" = "latest" ]; then
        version=$(latest_version "$name")
        if [ -z "$version" ]; then
            echo "Could not find a release of the flow: $name" >&2
            exit 1
        fi
    fi

    # The '/' of the flow name ("<mapper>/<flow>") is encoded as "%2F" in the file
    # name, which GitHub stores as ".2F"
    file="$TMP_DIR/${name}_${version}.tar.gz"
    url="https://github.com/$FLOWS_REPO/releases/download/${name}-v${version}/${FLOWS_MAPPER}.2F${name}_${version}.tar.gz"
    echo "Installing flow $FLOWS_MAPPER/$name ($version) from $url"
    curl -fsSL --retry 3 -o "$file" "$url"
    "$FLOW_PLUGIN" install "$FLOWS_MAPPER/$name" --module-version "$version" --file "$file"
done
