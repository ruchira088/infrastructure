#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp ./jwks.json.XXXXXX)
trap 'rm -f "$tmp"' EXIT
kubectl --context home --request-timeout=15s get --raw=/openid/v1/jwks |
  jq -eS '
    if (.keys | length > 0) and
       all(.keys[]; .kty == "RSA" and .alg == "RS256" and .use == "sig" and
         ([.kid, .n, .e] | all(type == "string" and test("^[A-Za-z0-9_-]+$"))))
    then {keys: [.keys[] | {kid, use, alg, kty, n, e}] | sort_by(.kid)}
    else error("Expected public RSA signing keys from home") end' > "$tmp"
if [[ -f jwks.json && ${1:-} != --allow-removal ]]; then
  jq -e -s '([.[0].keys[].kid] - [.[1].keys[].kid]) == []' jwks.json "$tmp" >/dev/null ||
    { echo "Refusing key removal. Review rotation instructions." >&2; exit 1; }
fi
mv "$tmp" jwks.json
jq -r '.keys[].kid' jwks.json
