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
# The versions are read from the repository's git tags (git smart HTTP protocol)
# rather than the GitHub REST API, as the unauthenticated API rate limit
# (60 requests per hour per IP address) is easily hit on shared CI runners.
#
# Environment variables:
#   FLOWS_REPO      GitHub repository (default: thin-edge/tedge-flows-examples)
#   FLOWS_MAPPER    Mapper the flows are installed for (default: c8y)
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

CURL_OPTS="-fsSL --retry 5 --retry-delay 2 --retry-connrefused"

# Print the released versions of a flow (newest first), from the repository's tags.
# Only plain <major>.<minor>.<patch> versions are considered (no pre-releases)
flow_versions() {
    if [ ! -f "$TMP_DIR/tags" ]; then
        # shellcheck disable=SC2086
        curl $CURL_OPTS --retry-all-errors \
            "https://github.com/$FLOWS_REPO.git/info/refs?service=git-upload-pack" \
            | tr -c '[:print:]' '\n' \
            | sed -n 's|.*refs/tags/\([^^]*\)$|\1|p' \
            | sort -u > "$TMP_DIR/tags"
    fi
    sed -n "s/^$1-v\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$/\1/p" "$TMP_DIR/tags" \
        | sort -t. -k1,1nr -k2,2nr -k3,3nr
}

# Download a flow release, return non-zero if the release (asset) does not exist
download_flow() {
    # The '/' of the flow name ("<mapper>/<flow>") is encoded as "%2F" in the file
    # name, which GitHub stores as ".2F"
    url="https://github.com/$FLOWS_REPO/releases/download/$1-v$2/${FLOWS_MAPPER}.2F$1_$2.tar.gz"
    echo "Downloading flow $FLOWS_MAPPER/$1 ($2) from $url"
    # shellcheck disable=SC2086
    curl $CURL_OPTS -o "$3" "$url"
}

for item in "$@"; do
    name="${item%@*}"
    version=""
    case "$item" in
        *@*) version="${item#*@}" ;;
    esac
    file="$TMP_DIR/${name}.tar.gz"

    if [ -n "$version" ] && [ "$version" != "latest" ]; then
        download_flow "$name" "$version" "$file"
    else
        # Try the newest versions first, but fall back to an older one in case the
        # newest tag was pushed before its release assets were published
        candidates=$(flow_versions "$name" | head -n 3)
        if [ -z "$candidates" ]; then
            echo "Could not find a release of the flow: $name" >&2
            exit 1
        fi
        version=""
        for candidate in $candidates; do
            if download_flow "$name" "$candidate" "$file"; then
                version="$candidate"
                break
            fi
            echo "Could not download flow $name ($candidate), trying an older version" >&2
        done
        if [ -z "$version" ]; then
            echo "Could not download any release of the flow: $name" >&2
            exit 1
        fi
    fi

    echo "Installing flow $FLOWS_MAPPER/$name ($version)"
    "$FLOW_PLUGIN" install "$FLOWS_MAPPER/$name" --module-version "$version" --file "$file"
done
