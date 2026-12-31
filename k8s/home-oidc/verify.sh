#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
issuer=https://oidc.home.ruchij.com
kube=(kubectl --context home --request-timeout=15s)

check_discovery() {
  jq -e --arg issuer "$issuer" '
    .issuer == $issuer and .jwks_uri == ($issuer + "/openid/v1/jwks") and
    (.id_token_signing_alg_values_supported | index("RS256") != null)
  ' >/dev/null
}

check_keys() {
  jq -e --slurpfile expected jwks.json '
    (.keys | sort_by(.kid)) == ($expected[0].keys | sort_by(.kid)) and (.keys | length > 0)
  ' >/dev/null
}

"${kube[@]}" get --raw=/openid/v1/jwks | check_keys
echo "Home signing keys match jwks.json"
[[ ${1:-} != local ]] || exit 0
curl -fsS --max-time 15 "$issuer/.well-known/openid-configuration" | check_discovery
curl -fsS --max-time 15 "$issuer/openid/v1/jwks" | check_keys
echo "Public discovery and signing keys match"
[[ ${1:-} != public ]] || exit 0
"${kube[@]}" get --raw=/.well-known/openid-configuration | check_discovery
role=$(terraform output -raw probe_role_arn)
[[ "$role" == arn:aws:iam::*:role/home-k3s-oidc-probe ]]

assume() {
  # Pass the short-lived JWT on stdin. Never print it or the returned AWS credentials.
  "${kube[@]}" -n oidc-test create token "$1" --audience=sts.amazonaws.com --duration=10m |
    tr -d '\r\n' |
    aws sts assume-role-with-web-identity --region ap-southeast-2 --no-sign-request \
      --role-arn "$role" --role-session-name home-oidc-check --duration-seconds 900 \
      --web-identity-token file:///dev/stdin --query AssumedRoleUser.Arn --output text
}
arn=$(assume probe)
[[ "$arn" == "arn:aws:sts::$(cut -d: -f5 <<< "$role"):assumed-role/home-k3s-oidc-probe/home-oidc-check" ]]
echo "Assumed $arn"
if result=$(assume default 2>&1); then
  echo "Unexpected access for the default service account" >&2
  exit 1
fi
[[ "$result" == *"(AccessDenied)"* ]] || { echo "Could not verify the expected STS denial" >&2; exit 1; }
echo "STS denied the default service account"
