## CI & CD How to’s

**Deployment caveat:** The remaining image deployment workflows (`deploy.yaml` and `deploy-feature-to-staging.yaml`) update existing Kubernetes deployments, but their database migration steps skip missing manifests. Do not assume a successful rollout means migrations have run. Use the current, approved migration process for the target environment. The retired ConfigMap, table dump and branch-to-environment workflows have been removed.

### How to deploy an already built branch ?


- [Link](https://github.com/CredentialEngine/CredentialRegistry/actions/workflows/deploy.yaml)
- Trigger: manual
- Inputs:
    - image (e.g. `staging`, `production`, `sandbox`, `2025.11.05.0001` or branch tag)
    - environment (`staging` | `sandbox` | `production`)
- Behavior:
    - Updates deployments in the selected environment to the (already built) provided image
        - [Link](https://996810415034-ya4lri4m.us-east-1.console.aws.amazon.com/ecr/repositories/private/996810415034/registry?region=us-east-1) to image repository
        - #credreg-notify slack channel publishes tags upon builds
    - Waits for both deployments to finish rolling out (10m timeout each)
    - Notifies Slack with the result and details

### How to restart application and worker ?

- [Link](https://github.com/CredentialEngine/CredentialRegistry/actions/workflows/restart-deployments.yaml)
- Trigger: manual
- Inputs:
    - environment (`staging` | `sandbox` | `production`)
- Behavior:
    - Restarts both main-app and worker-app deployments in the selected namespace (no new image is built or applied)
    - Waits for each rollout to complete (10 min timeout per deployment)
    - Notifies Slack (#credreg-notify) with the restart result and run link

### Cluster Status

- [Link](https://github.com/CredentialEngine/CredentialRegistry/actions/workflows/cluster-status.yaml)
- Trigger: manual
- Behavior:
    - Shows a concise snapshot of what’s running in production, staging and sandbox
    - Sends that snapshot to Slack for quick review