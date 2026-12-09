## Credential Registry Environments

The Credential Registry runs on a single AWS Elastic Kubernetes Service (EKS) cluster named **`ce-registry-eks`** in **us-east-1**. Within that cluster we keep three isolated namespaces, one for each environment you can interact with:

- `credreg-staging`
- `credreg-sandbox`
- `credreg-prod`

The old Kubernetes manifests and Terraform infrastructure are retained under `terraform/environments/DO-NOT-USE-eks` for historical reference only. The former active manifest directory no longer exists in this checkout. Current infrastructure and configuration ownership must be confirmed with the deployment operators.

### Environment snapshots

Every environment also connects to its own dedicated Amazon RDS PostgreSQL instance in **us-east-1** so that databases, credentials, and data remain isolated per namespace.

#### Staging (`credreg-staging`)
- Purpose: preview upcoming releases before production.
- S3 bucket name: `cer-envelope-graphs-staging` (see `ENVELOPE_GRAPHS_BUCKET`).
- Ingress / domain: `staging.credentialengineregistry.org`.
- Shares most settings with production but points to staging-specific buckets, IAM clients, and endpoints.
- The `deploy.yaml` workflow can target this namespace, subject to current cluster access and a separately verified migration process.

#### Sandbox (`credreg-sandbox`)
- Purpose: experimentation, QA, and partner testing without affecting staging/production data.
- S3 bucket name: `cer-envelope-graphs-sandbox`.
- Ingress / domain: `sandbox.credentialengineregistry.org`.
- Uses sandbox-specific databases, buckets, and IAM settings; safe place to trial new configuration.

#### Production (`credreg-prod`)
- Purpose: live traffic for the public Credential Registry.
- S3 bucket name: `cer-envelope-graphs-prod`.
- Ingress / domain: `registry.credentialengineregistry.org`.
- Mirrors staging structure but points to production databases, buckets, and domains.
- Only trusted workflows (e.g., `deploy.yaml`) should target this namespace.

### Working with the cluster

- AWS authentication is handled through GitHub Actions using OIDC and the role `arn:aws:iam::<account>:role/github-oidc-widget`.
- Local operators should use the current approved infrastructure configuration and migration process, not the retired Terraform manifests.
- For status checks, `cluster-status.yaml` prints summaries for all three namespaces and posts them to Slack.

If you need to update settings, use the current configuration management process for that environment. The old ConfigMap apply workflow has been removed. The remaining image deployment workflows skip missing migration manifests; verify database migrations separately before relying on a successful deployment result.
