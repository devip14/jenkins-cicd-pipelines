#!/usr/bin/env python3
"""
Parses Secure Guardian vulnerability reports (CSV format) and produces a
structured JSON findings file for the remediation pipeline to consume.

Secure Guardian exports rows like:
  resource_id, resource_type, severity, finding, status, environment, cve_id

Also supports a --validate mode that cross-checks findings against current
AWS resource state to confirm remediation was applied.
"""
import argparse
import csv
import json
import sys
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

import boto3
from botocore.exceptions import ClientError

VALID_SEVERITIES = {"CRITICAL", "HIGH", "MEDIUM", "LOW", "INFO"}
VALID_RESOURCE_TYPES = {"ec2_instance", "security_group", "emr_cluster", "s3_bucket", "iam_role"}


def parse_report(report_path: str, env_filter: str) -> dict:
    findings = []
    skipped  = []

    with open(report_path, newline="") as f:
        reader = csv.DictReader(f)
        # Normalize header names (Secure Guardian uses mixed case)
        reader.fieldnames = [h.strip().lower().replace(" ", "_") for h in reader.fieldnames]

        for row in reader:
            row = {k.strip(): v.strip() for k, v in row.items()}

            env = row.get("environment", "").lower()
            if env_filter and env and env != env_filter.lower():
                skipped.append(row)
                continue

            severity = row.get("severity", "").upper()
            if severity not in VALID_SEVERITIES:
                skipped.append(row)
                continue

            findings.append({
                "resource_id":   row.get("resource_id", ""),
                "resource_type": row.get("resource_type", "").lower(),
                "severity":      severity,
                "finding":       row.get("finding", ""),
                "cve_id":        row.get("cve_id", ""),
                "status":        row.get("status", "OPEN"),
                "environment":   env,
            })

    severity_counts = Counter(f["severity"] for f in findings)
    affected        = [f for f in findings if f["status"].upper() == "OPEN"]

    return {
        "parsed_at":           datetime.now(timezone.utc).isoformat(),
        "report_file":         report_path,
        "environment_filter":  env_filter,
        "total_rows":          len(findings) + len(skipped),
        "skipped_rows":        len(skipped),
        "total_findings":      len(findings),
        "summary":             dict(severity_counts),
        "affected_resources":  affected,
        "all_findings":        findings,
    }


def validate_remediation(
    findings: dict,
    ami_id: str,
    region: str,
) -> dict:
    """
    Checks current AWS resource state against original findings to confirm
    vulnerabilities have been addressed. Returns a validation report.
    """
    ec2 = boto3.client("ec2", region_name=region)
    remediated = 0
    still_open = []
    skipped    = []

    for finding in findings.get("affected_resources", []):
        rtype = finding["resource_type"]
        rid   = finding["resource_id"]

        if rtype == "ec2_instance":
            try:
                resp = ec2.describe_instances(InstanceIds=[rid])
                instance = resp["Reservations"][0]["Instances"][0]
                current_ami = instance.get("ImageId", "")
                if current_ami == ami_id:
                    remediated += 1
                else:
                    still_open.append({**finding, "current_ami": current_ami, "expected_ami": ami_id})
            except (ClientError, IndexError, KeyError):
                skipped.append(finding)

        elif rtype == "security_group":
            try:
                resp = ec2.describe_security_groups(GroupIds=[rid])
                sg   = resp["SecurityGroups"][0]
                # Check if overly permissive rules still exist
                open_rules = [
                    p for p in sg.get("IpPermissions", [])
                    if any(r.get("CidrIp") == "0.0.0.0/0" for r in p.get("IpRanges", []))
                    and p.get("FromPort") in (22, 3306, 5439)
                ]
                if not open_rules:
                    remediated += 1
                else:
                    still_open.append({**finding, "open_rules": open_rules})
            except (ClientError, IndexError):
                skipped.append(finding)

        else:
            # Resource types not directly validatable via API — mark as skipped
            skipped.append(finding)

    return {
        "validated_at":  datetime.now(timezone.utc).isoformat(),
        "ami_validated": ami_id,
        "remediated":    remediated,
        "still_open":    len(still_open),
        "skipped":       len(skipped),
        "open_findings": still_open,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Parse Secure Guardian vulnerability report")
    parser.add_argument("--report",   required=True, help="Path to Secure Guardian CSV report")
    parser.add_argument("--env",      default="",    help="Filter findings to this environment")
    parser.add_argument("--output",   required=True, help="Output JSON file path")
    parser.add_argument("--validate", action="store_true", help="Run validation mode")
    parser.add_argument("--ami-id",   default="",    help="AMI ID to validate against (validate mode)")
    parser.add_argument("--region",   default="us-east-1", help="AWS region (validate mode)")
    args = parser.parse_args()

    if not Path(args.report).exists():
        print(f"ERROR: Report file not found: {args.report}", file=sys.stderr)
        sys.exit(1)

    findings = parse_report(args.report, args.env)

    if args.validate:
        if not args.ami_id:
            print("ERROR: --ami-id is required in validate mode", file=sys.stderr)
            sys.exit(1)
        result = validate_remediation(findings, args.ami_id, args.region)
        with open(args.output, "w") as f:
            json.dump(result, f, indent=2)
        print(f"Validation report written to {args.output}")
    else:
        with open(args.output, "w") as f:
            json.dump(findings, f, indent=2)

        total    = findings["total_findings"]
        critical = findings["summary"].get("CRITICAL", 0)
        high     = findings["summary"].get("HIGH", 0)
        print(f"Parsed {total} findings (Critical: {critical}, High: {high})")
        print(f"Output written to {args.output}")


if __name__ == "__main__":
    main()
