# Home K3s federation with AWS

This Terraform root publishes the home cluster's service account discovery document and public signing keys at
`https://oidc.home.ruchij.com`. CloudFront reads only those two objects from a private, versioned S3 bucket.
Route 53 hosts the public DNS records and ACM issues the CloudFront certificate in us-east-1.
The Kubernetes API stays private. AWS IAM trusts the issuer for the `sts.amazonaws.com` audience.
Each workload needs a separate role that restricts both audience and service account subject.

## Review before deployment

Run commands here from the Mac with the home kube context, AWS CLI, jq, Terraform and SSH access to `home`.
The state key is `home-k3s-oidc.tfstate` in `terraform.ruchij.com`. Confirm the AWS account and cluster first.

```bash
aws sts get-caller-identity
kubectl --context home get --raw=/.well-known/openid-configuration | jq
./verify.sh local
terraform init
terraform fmt -check
terraform validate
terraform plan -var=enable_probe=true
```

Review any key mismatch before continuing. Only public key fields belong in `jwks.json`.
Anyone who can replace those keys, the discovery document or the issuer DNS can compromise trusting roles.
Limit access to Terraform state, the deployment principal, DNS, CloudFront and S3 writes accordingly.

## Publish discovery

The probe is disabled by default. Enable it temporarily to create a role with no permissions attached.
It trusts only `system:serviceaccount:oidc-test:probe` with the STS audience.

```bash
terraform apply -var=enable_probe=true
./verify.sh public
```

Wait for DNS, certificate validation and CloudFront propagation. If IAM creation fails during DNS propagation,
verify public discovery and rerun the same apply. Resolve any local DNS override for the issuer hostname.
Stop before changing K3s if either public document fails validation.

## Switch the issuer during a maintenance window

The home cluster has one control plane. Expect a brief API outage. Keep an SSH session open for recovery.
Check the service arguments and existing config for conflicting issuer, audience or JWKS overrides first.
The drop-in assumes the standard K3s config path and the original issuer `https://kubernetes.default.svc.cluster.local`.

On K3s v1.35.5+k3s1 the YAML key ending in `+` appends to existing extra arguments.
The [K3s argument parser](https://github.com/k3s-io/k3s/blob/v1.35.5%2Bk3s1/pkg/util/args.go)
interprets the minus in `service-account-issuer-=` as prepend. Kubernetes signs with the first issuer and
accepts both during migration. K3s keeps its existing API audiences. Do not add STS to those audiences.

```bash
scp k3s-issuer.yaml home:home-oidc.yaml
ssh -t home 'sudo mkdir -p /etc/rancher/k3s/config.yaml.d &&
  sudo test ! -e /etc/rancher/k3s/config.yaml.d/90-home-oidc.yaml &&
  sudo install -m 0644 home-oidc.yaml /etc/rancher/k3s/config.yaml.d/90-home-oidc.yaml &&
  sudo systemctl restart k3s'
kubectl --context home get --raw='/readyz'
kubectl --context home get --raw=/.well-known/openid-configuration | jq
kubectl --context home get nodes
```

Confirm the issuer and JWKS URI match the public documents and existing workloads remain healthy.

## Test and remove the probe

Use a fresh namespace. Stop if it already exists. Only delete a namespace created for this test.
The default service account may take a moment to appear. The script requests short-lived tokens and prints
only the assumed role ARN and test results. It expects STS to deny the default service account.

```bash
kubectl --context home create namespace oidc-test
kubectl --context home -n oidc-test create serviceaccount probe
./verify.sh
kubectl --context home delete namespace oidc-test
terraform plan
terraform apply
```

The final plan should remove only the probe role. Keep the provider and discovery hosting for workload roles.
Restrict who can mint service account tokens and create pods using those service accounts.

## Key rotation and rollback

Run `./verify.sh local` after K3s maintenance. For a planned rotation, expose both public keys on the cluster
before signing with the new key. Run `./refresh-keys.sh`, review the diff, apply Terraform and verify public
discovery after the five-minute cache lifetime. Allow for AWS caching and test new tokens before retiring old keys.
Once old tokens have expired and K3s has retired their keys, use `./refresh-keys.sh --allow-removal`,
review and apply again. Commit the reviewed public key snapshot. Never copy a private key into this directory.

If K3s cannot start, move the new drop-in outside the config directory and restart K3s from SSH.
For a running cluster that already issued new tokens, switch back gradually. Replace the drop-in content with

```yaml
kube-apiserver-arg+:
  - service-account-issuer+=https://oidc.home.ruchij.com
```

Restart K3s. This restores the original signing issuer while accepting existing tokens from the public issuer.
Verify workloads and renew tokens before removing the drop-in and restarting again.
Remove any dependent IAM role trusts before retiring the provider or its DNS name.
