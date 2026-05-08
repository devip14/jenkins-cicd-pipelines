# jenkins-cicd-pipelines

Production-grade Jenkins pipelines for AWS data platform operations — blue/green deployments, EMR cluster rehydration, security vulnerability remediation, Terraform automation, and Databricks job deployments. Run Jenkins locally with Docker in under 2 minutes.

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

    subgraph "Security Remediation"
        SR1[Fetch Secure Guardian Report] --> SR2[Parse Vulnerabilities]
        SR2 --> SR3[Resolve Target AMI]
        SR3 --> SR4[Update ASG Launch Templates]
        SR4 --> SR5[Patch Security Groups]
        SR5 --> SR6[SSM OS Patching]
        SR6 --> SR7[Validate Remediation]
        SR7 --> SR8[Generate Change Record]
        SR2 -- critical findings --> PD[PagerDuty Alert]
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
| Blue/Green Deploy      | `pipelines/blue-green-deploy/Jenkinsfile`      | Zero-downtime ALB traffic shift with automatic rollback |
| Security Remediation   | `pipelines/security-remediation/Jenkinsfile`   | Secure Guardian → AMI patch → ASG update → SSM yum → validation |
| EMR Rehydration        | `pipelines/emr-rehydration/Jenkinsfile`        | Monthly cluster rebuild with KMS rotation and Vault sync |
| Terraform Apply        | `pipelines/terraform-apply/Jenkinsfile`        | Plan/apply with approval gate for prod, state backup |
| Databricks Deploy      | `pipelines/databricks-deploy/Jenkinsfile`      | Notebook deploy + job update + validation run |

## Shared Library

| Step | File | Description |
|------|------|-------------|
| `notifySlack` | `shared-library/vars/notifySlack.groovy` | Send Slack message with color coding |
| `sendPagerDutyAlert` | `shared-library/vars/sendPagerDutyAlert.groovy` | Trigger/resolve PagerDuty incidents via Events API v2 |

Configure in Jenkins: **Manage Jenkins → Configure System → Global Pipeline Libraries**

## Required Jenkins Credentials

| ID | Type | Used By |
|----|------|---------|
| `aws-deploy-credentials`   | AWS credentials | Blue/green, EMR rehydration |
| `aws-security-credentials` | AWS credentials | Security remediation |
| `hashicorp-vault-token`    | Secret text | EMR rehydration |
| `slack-webhook-url`        | Secret text | All pipelines |
| `pagerduty-routing-key`    | Secret text | Security remediation |
| `databricks-api-token`     | Secret text | Databricks deploy |

## Scripts

| Script | Purpose |
|--------|---------|
| `scripts/validate_error_rate.sh` | Queries CloudWatch ALB metrics — 5xx rate check after traffic shift |
| `scripts/parse_secure_guardian.py` | Parses Secure Guardian CSV report into structured findings JSON; supports `--validate` mode to confirm remediation |
| `scripts/update_asg_launch_config.sh` | Updates ASG launch templates or legacy launch configs with hardened AMI |

## Security Remediation Pipeline

Designed around the monthly vulnerability remediation cycle in regulated environments. The pipeline:

1. **Fetches** the Secure Guardian compliance report from S3
2. **Parses** findings by severity and resource type (EC2, security groups, EMR clusters)
3. **Pages PagerDuty** immediately if CRITICAL findings are present
4. **Resolves target AMI** from parameter or SSM Parameter Store golden AMI path
5. **Updates ASG launch templates** — creates a new version, sets as default (no forced instance refresh to protect running jobs)
6. **Remediates security groups** — removes public ingress rules on sensitive ports (22, 3306, 5439)
7. **Patches OS** via SSM `AWS-RunPatchBaseline` (no SSH key required)
8. **Validates** remediation by re-checking AMI and security group state via AWS API
9. **Generates change record JSON** for ServiceNow CHG ticket attachment

Requires `CHANGE_TICKET` parameter for prod runs — enforced at pipeline start.
