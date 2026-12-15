#!/bin/sh
# Shared helper, sourced by the install scripts. Finds your Apple Development signing identity and
# its team ID. It reads only public certificate details, never a private key.
#
# Sets SIGN_IDENTITY (certificate SHA-1) and TEAM_ID, or leaves them empty.
# Override with SIGN_IDENTITY and/or TEAM_ID in the environment. With several identities,
# TEAM_ID alone picks the one from that team.

# Prints the team ID (certificate OU) of the certificate with this SHA-1.
team_of_identity() {
    security find-certificate -a -Z -p 2>/dev/null \
        | awk -v want="$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')" '
            /^SHA-1 hash:/ { keep = ($3 == want) }
            keep && /BEGIN CERTIFICATE/ { on = 1 }
            on && keep { print }
            /END CERTIFICATE/ { on = 0; if (keep) exit }' \
        | openssl x509 -noout -subject 2>/dev/null \
        | sed -n 's/.*OU *= *\([A-Z0-9]*\).*/\1/p'
}

valid_team_id() {
    case "$1" in ""|*[!A-Z0-9]*) return 1 ;; *) return 0 ;; esac
}

find_signing_identity() {
    SIGN_IDENTITY="${SIGN_IDENTITY:-}"
    TEAM_ID="${TEAM_ID:-}"
    if [ -n "$TEAM_ID" ] && ! valid_team_id "$TEAM_ID"; then
        echo "TEAM_ID must be capital letters and digits only (got: $TEAM_ID)." >&2
        return 1
    fi
    if [ -z "$SIGN_IDENTITY" ]; then
        _shas=$(security find-identity -v -p codesigning 2>/dev/null \
            | grep '"Apple Development: ' | awk '{print $2}' || true)
        _match=""
        _count=0
        for _sha in $_shas; do
            if [ -z "$TEAM_ID" ] || [ "$(team_of_identity "$_sha")" = "$TEAM_ID" ]; then
                _match="$_sha"
                _count=$((_count + 1))
            fi
        done
        if [ "$_count" -gt 1 ]; then
            echo "Several Apple Development identities found${TEAM_ID:+ for team $TEAM_ID}." >&2
            echo "Pick one with SIGN_IDENTITY=<SHA-1> (list: security find-identity -v -p codesigning)," >&2
            [ -n "$TEAM_ID" ] || echo "or choose a team with TEAM_ID=<team ID>." >&2
            return 1
        fi
        SIGN_IDENTITY="$_match"
    fi
    if [ -n "$SIGN_IDENTITY" ]; then
        _team=$(team_of_identity "$SIGN_IDENTITY")
        if [ -n "$TEAM_ID" ] && [ -n "$_team" ] && [ "$_team" != "$TEAM_ID" ]; then
            echo "SIGN_IDENTITY belongs to team $_team, not TEAM_ID $TEAM_ID." >&2
            return 1
        fi
        [ -n "$TEAM_ID" ] || TEAM_ID="$_team"
    fi
    return 0
}
