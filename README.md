# AWS Zero-Trust RDS Lab

I built this solo on my own AWS account for my Cloud Database Security course at Sheridan College (November 2026). The idea was simple: run a PostgreSQL database on AWS where nothing is trusted by default, then attack it, catch the attack, and recover from it.

Everything is scripted with the AWS CLI from CloudShell, and there's a teardown script that removes all of it when you're done.

## What gets deployed

```mermaid
flowchart LR
    admin["naoufal-admin (MFA)<br/>CloudShell"]

    subgraph vpc["zt-vpc 10.0.0.0/16, ca-central-1: no internet gateway, no NAT"]
        subgraph appnet["Private app subnet"]
            eice["EC2 Instance Connect Endpoint"]
            ec2["zt-app EC2<br/>no public IP, IMDSv2 only"]
        end
        subgraph dbnet["Private DB subnets (2 AZs)"]
            rds[("zt-db PostgreSQL 16<br/>KMS encrypted, TLS forced")]
        end
        s3e["S3 gateway endpoint"]
        sme["Secrets Manager endpoint<br/>(only while testing)"]
    end

    sm["Secrets Manager<br/>rotating master password"]
    bucket[("Artifact bucket")]
    kms["KMS key alias/zt-rds"]
    ct["CloudTrail, all Regions"]
    cwl["CloudWatch Logs"]
    alarms["2 alarms"]
    sns["SNS email"]
    gd["GuardDuty"]

    admin --> eice
    eice -- "SSH 22" --> ec2
    ec2 -- "5432, verify-full TLS" --> rds
    ec2 -- "443" --> sme --> sm
    ec2 -- "443" --> s3e --> bucket
    kms -. "encrypts" .-> rds
    kms -. "encrypts" .-> sm
    ct --> cwl
    rds -- "postgresql log" --> cwl
    cwl --> alarms --> sns
    gd -. "watches" .-> ec2
```

The bigger diagram further down is the architecture I designed for the written half of the project. This one is what the scripts actually build.

## The controls

**Identity**
- Three customer managed policies, attached to groups, never directly to users.
- Every human user has to sign in with MFA. Until they do, the only thing they can do is set up MFA.
- The DB admin can only work in ca-central-1, only on `zt-*` resources, and can't delete the database, change snapshot sharing, or touch CloudTrail.
- The analyst is read-only.
- Every policy gets validated with IAM Access Analyzer before it's created.

**Network**
- The VPC has no internet gateway and no NAT. Nothing in it can reach the internet.
- Every security group starts with its default allow-all egress rule removed. Each tier can only talk to the next one on one port.
- Admin access goes through an EC2 Instance Connect Endpoint, so nothing needs a public IP.

**Database**
- Private RDS PostgreSQL 16, encrypted with a customer managed KMS key that has rotation turned on.
- `rds.force_ssl = 1`: plain-text connections get rejected. The app connects with `sslmode=verify-full`.
- The master password lives in Secrets Manager, rotates automatically, and the app reads it at connect time. No password in any file.
- Deletion protection, 7-day backups, connection logging and log export to CloudWatch.

**App host**
- No public IP, IMDSv2 required, encrypted root volume.
- Its role can read one secret, decrypt with one key, and read one bucket. Nothing else.

**Detection**
- Multi-Region CloudTrail with log file validation, sent to a private S3 bucket and CloudWatch Logs.
- Alarm on unauthorized API calls (the CIS AWS Foundations filter).
- Alarm on 3+ failed PostgreSQL logins in 5 minutes.
- GuardDuty.

## What I tested

**MFA and least privilege.** Before setting up MFA, the new users get explicit denies on basically everything. After MFA, the analyst still can't do anything outside read-only, and the admin gets denied the moment they switch to another Region.

| | |
|---|---|
| ![Users created, Access Analyzer clean](docs/screenshots/01-iam-setup-access-analyzer-clean.png) | ![Explicit deny before MFA](docs/screenshots/02-mfa-not-set-explicit-deny.png) |
| Policies validated clean, groups and users created | db-admin before MFA: explicit deny from ZT-Enforce-MFA |
| ![Region lock](docs/screenshots/03-region-lock-deny.png) | ![CloudTrail AccessDenied](docs/screenshots/04-cloudtrail-access-denied.png) |
| db-admin in us-east-1: denied by the Region condition | CloudTrail records the denied call |

**Network and encryption.** The VPC has three private subnets and no internet gateway. From the app host, a verified TLS 1.3 connection works and a plain-text one gets refused.

| | |
|---|---|
| ![VPC resource map](docs/screenshots/05-vpc-private-no-igw.png) | ![TLS test](docs/screenshots/06-tls-verify-full-plaintext-rejected.png) |
| Private subnets only, no internet gateway | verify-full TLS works, sslmode=disable is rejected |

**Secret rotation.** The master password rotates on demand and the app still connects afterwards, because it never stores the password.

![Secret rotation before and after](docs/screenshots/07-secret-rotation-before-after.png)

**Detection.** I ran 5 failed logins against the database, had the analyst try to reboot it, and queried the AWS GuardDuty test domain from the app host. Both alarms fired and emailed me, and GuardDuty raised a high severity C2 finding.

| | |
|---|---|
| ![Alarms](docs/screenshots/08-cloudwatch-alarms-fired.png) | ![GuardDuty](docs/screenshots/09-guardduty-c2-finding.png) |
| Both CloudWatch alarms after the tests | GuardDuty `Backdoor:EC2/C&CActivity.B!DNS` |

## Incident response exercise

**Scenario:** the analyst's long-lived access key leaks, someone tries to use it from outside, and separately the customer table gets wiped through the app host.

| Time (UTC) | Stage | What happened |
|---|---|---|
| 00:26:26 | Baseline | 5 rows in zt-db |
| 00:41:55 | Attack | Leaked key calls 5 APIs, 4 get denied by the MFA policy |
| 00:47:13 | Impact | All 5 customer rows deleted |
| about 01:03 | Detection | Compromise confirmed in CloudTrail |
| 01:10:53 | Containment | Access key deactivated |
| 01:14:20 | Containment | AWSDenyAll attached to db-analyst |
| 01:22:46 | Containment | zt-app moved to a quarantine security group with no rules |
| 01:32:28 | Eradication | Access key deleted |
| 01:38:12 | Eradication | Database master password rotated |
| 02:01:33 | Recovery | Point-in-time restore to 00:40:00, before the first malicious call |
| 02:43:47 | Recovery | All 5 rows back, validated over TLS |

No data was lost. The original database was kept untouched as evidence.

| | |
|---|---|
| ![Leaked key denied](docs/screenshots/10-leaked-key-attempts-denied.png) | ![Quarantine](docs/screenshots/11-containment-quarantine-sg.png) |
| Only GetCallerIdentity works with the leaked key | zt-app isolated in zt-sg-quarantine |
| ![PITR](docs/screenshots/12-recovery-point-in-time-restore.png) | ![Recovery validated](docs/screenshots/13-recovery-validated-5-rows.png) |
| Restore to 00:40:00 | 5 rows back on zt-db-restored |

**What I learned from it:**
1. **State-based alarms can hide a second incident.** A harmless console session had already put the unauthorized-API alarm into ALARM, so the real attack a few minutes later sent no new email. An EventBridge rule that alerts on every AccessDenied from a long-term key would have caught it.
2. **CloudTrail doesn't see SQL.** It showed every API call but had no record of who ran the DELETE. Connection logging only shows sessions. pgAudit, or `log_statement = mod`, would fix that.
3. **Manual response is slow.** About 20 minutes to contain, close to 2 hours to fully recover. Deactivating the key, attaching the deny policy and quarantining the host could all be a Lambda triggered by GuardDuty or EventBridge.
4. **A restore doesn't bring every setting with it.** I had to reapply the managed password, the hardened parameter group and deletion protection by hand. That step should be a script.
5. **The MFA policy did its job.** The leaked key couldn't reach the database, the snapshot or the secrets. The real fix is to have no long-lived keys for humans at all.

## Target architecture (design)

For the written half of the project I designed the production version of this: Multi-AZ, a DR copy in Calgary, separate AWS accounts for security tooling and log archive, IAM Identity Center instead of IAM users, and automated containment. **This part was designed, not deployed.**

![Target architecture](docs/target-architecture.png)

## Repo layout

```
config/             shared settings (env.sh) and the resource ID helper (state.sh)
iam/                users, groups and the three policies
network/            VPC, subnets, route tables, security groups, endpoints
database/           KMS key, RDS instance, secret rotation
app/                EC2 host plus the scripts that run on it
monitoring/         CloudTrail, alarms, GuardDuty
incident-response/  leaked key attempts, post-restore access
teardown/           delete everything, then check nothing is left
docs/               screenshots and the target architecture
```

Resource IDs get saved to `config/state.env` as the scripts run. That file is in `.gitignore`.

## Running it

Run everything from the repo root in AWS CloudShell, in ca-central-1, as an admin user with MFA.

```bash
bash iam/01-create-users.sh           # then sign in as each user and register MFA
bash network/02-vpc.sh
bash database/03-kms.sh
bash database/04-rds.sh               # 10 to 20 minutes
bash app/05-ec2.sh
bash app/vpce-secrets.sh up           # costs money per hour, see below
```

Connect to zt-app through EC2 Instance Connect (Endpoint), then on the instance:

```bash
B=zt-artifacts-<account-id>-ca-central-1
aws s3 cp s3://$B/app/app.env . --region ca-central-1
aws s3 cp s3://$B/app/app-test.sh . --region ca-central-1
bash app-test.sh
```

Then back in CloudShell:

```bash
bash database/rotate-secret.sh        # rerun app-test.sh on zt-app afterwards
bash monitoring/06-cloudtrail.sh
bash monitoring/07-alarms.sh you@example.com   # confirm the SNS email
bash monitoring/08-guardduty.sh
```

**Detection tests:** on zt-app, copy down and run `fail-logins.sh` (07-alarms.sh uploads it to the bucket), and query `guarddutyc2activityb.com`. In the console, sign in as db-analyst and try to reboot zt-db.

**Incident response:**
1. Upload the DB helper: `aws s3 cp app/ir-db.sh s3://$ARTIFACT_BUCKET/app/`, then on zt-app run `bash ir-db.sh seed`.
2. In the console, create an access key for db-analyst.
3. From any machine outside the VPC, run `bash incident-response/09-leaked-key-attempts.sh`. It asks for the key and saves nothing.
4. On zt-app: `bash ir-db.sh damage`.
5. Contain and eradicate in the console: deactivate the key, attach AWSDenyAll to db-analyst, move zt-app to a security group with no rules, delete the key, rotate the secret.
6. **Console step:** restore zt-db to a point in time before the attack, as `zt-db-restored`. The restore page doesn't offer every setting, so afterwards modify the new instance: turn on "Manage master credentials in AWS Secrets Manager" with the zt-rds key, reapply the zt-pg16 parameter group and deletion protection, then reboot it.
7. `bash incident-response/10-after-restore.sh`, move zt-app back to zt-sg-app, then on zt-app run `bash ir-db.sh count app-restored.env`.

## Cost and teardown

- The Secrets Manager interface endpoint bills by the hour. `bash app/vpce-secrets.sh down` deletes it when you're done testing.
- GuardDuty needs an account on the Paid plan. The 30-day trial starts when you enable it.
- Everything else is small for a short lab, but RDS, EC2 and the KMS key still bill while they exist.

When you're done:

```bash
bash teardown/99-teardown.sh      # asks you to type DELETE first
bash teardown/verify-teardown.sh  # lists anything left over
```

The teardown finds resources by their lab names and tags, so it works even without `config/state.env`, and it's safe to run more than once. It never touches the admin user or the root account. The KMS key is scheduled for deletion after 7 days, which is the AWS minimum.

## What I'd change next time

- Multi-AZ for the database (this lab uses a single AZ to keep costs down).
- IAM Identity Center and roles instead of IAM users with access keys.
- pgAudit for SQL-level auditing.
- Automated containment with EventBridge and Lambda.
- A script for the restore, including reapplying the hardening.
