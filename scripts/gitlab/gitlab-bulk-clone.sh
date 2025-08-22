
#!/usr/bin/env bash
set -euo pipefail

# ---------------------------------------------------------------------------
# MIT License
#
# Copyright (c) 2025 606 (https://github.com/606)
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in
# all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
# THE SOFTWARE.
# ---------------------------------------------------------------------------
# Clone all repositories from a GitLab group (API v4)
#
# Usage:
#   ./gitlab-group-clone-v4.sh [group_path] [token] [clone_method]
#
# Arguments (all optional if env vars are set):
#   group_path   - GitLab group path (e.g. temabit/cap). Default: temabit/cap
#   token        - Personal access token with read_api/read_repository scopes
#                  Alternatively, set GITLAB_TOKEN in the environment.
#   clone_method - ssh (default) | https | https_token
#                  https_token will embed the token into HTTPS clone URLs
#
# Notes:
# - The script paginates through projects using per_page=100.
# - For private repos you can use https_token to avoid SSH keys, but the
#   token will appear in process lists/history while cloning.
# ---------------------------------------------------------------------------

# Default configuration
GROUP_PATH="temabit/cap"
TOKEN=""
GITLAB_URL="https://gitlab.com"

# Allow overrides from positional arguments
if [ -n "${1:-}" ]; then
    GROUP_PATH="$1"
fi
if [ -n "${2:-}" ]; then
    TOKEN="$2"
fi

# Fallback to environment variable if token not provided
if [ -z "${TOKEN:-}" ]; then
    TOKEN="${GITLAB_TOKEN:-}"
fi

if [ -z "${TOKEN:-}" ]; then
    echo "Missing GitLab token. Set GITLAB_TOKEN or pass token as second argument." >&2
    exit 1
fi

# Quick authentication check to fail fast on bad token
HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" -H "PRIVATE-TOKEN: $TOKEN" "$GITLAB_URL/api/v4/user")
if [ "$HTTP_CODE" -ne 200 ]; then
    echo "Authentication failed (HTTP $HTTP_CODE). Check your token and its scopes (read_api, read_repository)." >&2
    exit 1
fi

# Resolve group ID from full group path
GROUP_ID=$(curl -s -H "PRIVATE-TOKEN: $TOKEN" "$GITLAB_URL/api/v4/groups?search=$(basename $GROUP_PATH)" \
    | jq -r ".[] | select(.full_path==\"$GROUP_PATH\") | .id")

if [ -z "$GROUP_ID" ] || [ "$GROUP_ID" = "null" ]; then
    echo "Could not find group ID for path $GROUP_PATH" >&2
    exit 1
fi

echo "Group ID for $GROUP_PATH: $GROUP_ID"

# Pagination and clone method setup
PAGE=1
CLONE_METHOD="${3:-ssh}"

case "$CLONE_METHOD" in
    ssh|https|https_token) : ;;
    *)
        echo "Unknown clone method '$CLONE_METHOD'. Use ssh, https or https_token." >&2
        exit 1
        ;;
esac

if [ "$CLONE_METHOD" = "https_token" ]; then
    echo "WARNING: using https_token will embed the token into clone URLs and may expose it in process lists/history." >&2
fi

# Loop pages until no more repositories are returned
while :; do
    RESPONSE=$(curl -s -H "PRIVATE-TOKEN: $TOKEN" \
        "$GITLAB_URL/api/v4/groups/$GROUP_ID/projects?per_page=100&page=$PAGE&include_subgroups=true&archived=no")

    # Debug output (can be removed once verified)
    echo "DEBUG: API response for page $PAGE: $RESPONSE"

    # Select appropriate clone URL field depending on method
    if [ "$CLONE_METHOD" = "ssh" ]; then
        REPOS=$(echo "$RESPONSE" | jq -r '.[] | .ssh_url_to_repo | select(. != null and . != "")')
    else
        REPOS=$(echo "$RESPONSE" | jq -r '.[] | .http_url_to_repo | select(. != null and . != "")')
    fi

    # If nothing found on this page, stop
    if [ -z "$REPOS" ]; then
        echo "No repositories found on page $PAGE"
        break
    fi

    # Iterate and clone each repository
    echo "$REPOS" | while read -r repo; do
        [ -z "$repo" ] && continue
        [ "$repo" = "null" ] && continue

        if [ "$CLONE_METHOD" = "https_token" ]; then
            # Embed token into HTTPS URL (format: https://oauth2:TOKEN@gitlab.com/namespace/repo.git)
            clone_url=$(echo "$repo" | sed -E "s#https://(.*)#https://oauth2:$TOKEN@\1#")
            git clone "$clone_url" || {
                echo "Failed to clone $repo with embedded token" >&2
                continue
            }
        else
            git clone "$repo" || {
                echo "Failed to clone $repo" >&2
                continue
            }
        fi
    done

    PAGE=$((PAGE+1))
done