#!/usr/bin/env bash
# Shared code-signing defaults and Keychain lookup for Jump build scripts.

JUMP_LOCAL_CERT_NAME="Jump Local Dev"

# Print the first code-signing identity matching a literal substring, or empty.
jump_find_identity() {
    local needle="$1"
    security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' -v needle="$needle" 'index($0, needle) > 0 {print $2; exit}' || true
}

# Resolve signing identity: JUMP_SIGN_IDENTITY -> Apple Development -> Jump Local Dev.
jump_resolve_sign_identity() {
    if [[ -n "${JUMP_SIGN_IDENTITY:-}" ]]; then
        printf '%s\n' "$JUMP_SIGN_IDENTITY"
        return 0
    fi
    local identity
    identity="$(jump_find_identity 'Apple Development:')"
    if [[ -z "$identity" ]]; then
        identity="$(jump_find_identity "$JUMP_LOCAL_CERT_NAME")"
    fi
    printf '%s\n' "$identity"
}
