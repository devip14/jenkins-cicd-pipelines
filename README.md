# jenkins-cicd-pipelines

Production-grade Jenkins pipelines for AWS data platform operations — blue/green deployments, EMR cluster rehydration, Terraform automation, and Databricks job deployments. Run Jenkins locally with Docker in under 2 minutes.

## Pipelines

```mermaid
graph TD
    subgraph "Blue/Green Deploy"
        BG1[Provision Green] --> BG2[Smoke Test]
        BG2 --> BG3[10% Traffic Shift]
        BG3 --> BG4[50% Traffic Shift]
        BG4 --> BG5[100% Cutover]
        BG5 --> BG6[Decommission Blue]
        BG2 -- fail --> ROLLBACK[Auto Rollback]
        BG3 -- error rate > 5% --> ROLLBACK
    end

    subgraph "EMR Rehydration"
        EMR1[Terminate Cluster] --> EMR2[Update AMI]
        EMR2 --> EMR3[Terraform Apply]
        EMR3 --> EMR4[Rotate KMS Keys]
        EMR4 --> EMR5[Sync Vault Secrets]
        EMR5 --> EMR6[Validate Health]
        EMR6 --> EMR7[Patch OS via SSM]
    end

    subgraph "Terraform Pipeline"
        TF1[Init] --> TF2[Validate + fmt]
        TF2 --> TF3[Plan + Archive]
        TF3 --> TF4{Prod?}
        TF4 -- yes --> TF5[Manual Approval]
        TF5 --> TF6[Apply]
        TF4 -- no --> TF6
        TF6 --> TF7[Backup State to S3]
    end
```

## Quick Start (Local Jenkins)

```bash
docker-compose up -d

# Wait ~60 seconds, then get admin password
docker exec jenkins-local cat /var/jenkins_home/secrets/initialAdminPassword

# Open http://localhost:8080 and complete setup
```

## Pipelines

| Pipeline | Path | Description |
|----------|------|-------------|
| Blue/Green Deploy | `pipelines/blue-green-deploy/Jenkinsfile` | Zero-downtime ALB traffic shift with automatic rollback |
| EMR Rehydration   | `pipelines/emr-rehydration/Jenkinsfile`  | Monthly cluster rebuild with KMS rotation and Vault sync |
| Terraform Apply   | `pipelines/terraform-apply/Jenkinsfile`  | Plan/apply with approval gate for prod, state backup |
| Databricks Deploy | `pipelines/databricks-deploy/Jenkinsfile`| Notebook deploy + job update + validation run |

## Shared Library

`shared-library/vars/notifySlack.groovy` — reusable Slack notification step used across all pipelines.

Configure in Jenkins: **Manage Jenkins → Configure System → Global Pipeline Libraries**

## Required Jenkins Credentials

| ID | Type | Used By |
|----|------|---------|
| `aws-deploy-credentials` | AWS credentials | Blue/green, EMR rehydration |
| `hashicorp-vault-token` | Secret text | EMR rehydration |
| `slack-webhook-url` | Secret text | All pipelines |
| `databricks-api-token` | Secret text | Databricks deploy |

## Scripts

| Script | Purpose |
|--------|---------|
| `scripts/validate_error_rate.sh` | Queries CloudWatch ALB metrics to check 5xx rate after traffic shift |
