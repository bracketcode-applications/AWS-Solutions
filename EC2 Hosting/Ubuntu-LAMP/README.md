# Ubuntu 26.04 LAMP on EC2

A shareable template that launches one Ubuntu 26.04 LTS instance and installs Apache, MySQL, and PHP on first boot.

The folder is the repository. Account-specific values stay in `config.env`, which git ignores. Publish the folder and, in the GitHub repository settings, enable **Template repository** so other people can create their own copy with **Use this template**.

## Purpose

This starts a single public web host from the AWS CLI: current Ubuntu 26.04 LTS, a MySQL database on the same instance, and PHP served by Apache. It fits a small PHP site or a staging box you want to recreate from a documented command instead of a console checklist.

Each launch reads Canonical’s public SSM parameter for the current AMI, so a new Canonical build is picked up without editing the script.

## Repository layout

| File | Role |
| --- | --- |
| `launch-ubuntu26-lamp.sh` | Resolves the AMI, prepares the security group, and calls `run-instances` |
| `user-data.sh` | First-boot install of Apache, MySQL, and PHP-FPM |
| `config.env.example` | Documented settings. Copy to `config.env` |
| `config.env` | Your key pair, Region, and sizes. Not committed |

## Prerequisites

- AWS CLI v2, with credentials that can call EC2, SSM, and STS in the target Region
- A default VPC and at least one default subnet in that Region
- An EC2 key pair that already exists in that Region
- `curl`, used only when `SSH_CIDR` is empty, to read this machine’s public address from `https://checkip.amazonaws.com`

The instance login user is `ubuntu`.

## Quick start

```bash
cp config.env.example config.env
```

Set `KEY_NAME` in `config.env`. Set `AWS_REGION` when the CLI has no default Region. Then:

```bash
./launch-ubuntu26-lamp.sh
```

A key pair on the command line overrides `config.env`:

```bash
./launch-ubuntu26-lamp.sh my-key
```

Settings are applied in this order: the command-line key pair name, then environment variables, then `config.env`, then the defaults in the launch script.

The script waits until the instance passes EC2 status checks, then prints the instance id, public IPv4 address, and an SSH command. Package installation can still be running. Follow it with:

```bash
ssh -i /path/to/my-key.pem ubuntu@PUBLIC_IP 'sudo tail -f /var/log/cloud-init-output.log'
```

When the log prints `LAMP bootstrap finished`, open `http://PUBLIC_IP/`. The page reports the PHP version and whether the `mysqli` extension loaded.

## Configuration

Defined in `config.env.example`.

| Variable | Default | Meaning |
| --- | --- | --- |
| `AWS_REGION` | CLI default | Region for every API call |
| `KEY_NAME` | required | Existing EC2 key pair name |
| `INSTANCE_TYPE` | `t3.small` | Must match `ARCH` |
| `ARCH` | `amd64` | `amd64` or `arm64` |
| `VOLUME_TYPE` | `gp3` | `gp3` or `gp2` |
| `VOLUME_GB` | `20` | Root volume size, 8–16384 GiB |
| `NAME_TAG` | `ubuntu26-lamp` | Instance `Name` tag. The root volume is tagged `<name>-root` |
| `SG_NAME` | `ubuntu26-lamp` | Security group reused in the default VPC |
| `SSH_CIDR` | caller `/32` | Source allowed to reach TCP 22 |
| `HTTP_CIDR` | `0.0.0.0/0` | Source allowed to reach TCP 80 and 443 |
| `CPU_CREDITS` | empty | `standard` or `unlimited` on T instances |

For a Graviton host, set `ARCH=arm64` and an Arm instance type such as `t4g.small`. The launch fails if the instance type’s processor architecture and `ARCH` disagree.

## Technical details

### Image

The AMI id comes from Canonical’s public parameter:

```text
/aws/service/canonical/ubuntu/server/26.04/stable/current/<arch>/hvm/ebs-gp3/ami-id
```

`<arch>` is `amd64` or `arm64`. After the lookup, `describe-images` must show owner `099720109477` (Canonical, commercial partition). The root device name is taken from that same response and used in the block-device mapping, so the encrypted volume replaces the AMI root disk rather than attaching a second disk.

Ubuntu 26.04 LTS is Resolute Raccoon. The parameter’s `current` label moves when Canonical publishes a new serial, so two launches on different days can receive different AMI ids. Both are still Ubuntu 26.04 from Canonical.

### Instance and disk

The default type is `t3.small`: a current-generation burstable instance for a small web and database process that is idle most of the time. T3, T3a, and T4g start in **unlimited** CPU-credit mode. If average CPU stays above the baseline, AWS bills surplus credits. Set `CPU_CREDITS=standard` to throttle at the baseline instead, or choose a fixed-performance type such as `m7i.large` (and leave `CPU_CREDITS` empty; only T instances accept that setting).

The root volume is gp3, encrypted with the account’s default EBS key, and deleted when the instance is terminated. The size defaults to 20 GiB. The launch rejects a size below 8 GiB because that is smaller than a typical Ubuntu root snapshot.

Instance metadata requires IMDSv2 (`HttpTokens=required`). The PUT response hop limit is 1, which matches a host running Apache, MySQL, and PHP directly on the instance.

### Network

The instance is placed in the first default subnet of the default VPC and given an auto-assigned public IPv4 address. That address changes when the instance stops and starts. An Elastic IP would keep the address stable, and AWS bills that address per hour even while the instance is stopped.

The security group is created once under `SG_NAME` and reused. Every launch rewrites three TCP rules:

- 22 from `SSH_CIDR` (this machine’s public IPv4 `/32` when `SSH_CIDR` is empty)
- 80 and 443 from `HTTP_CIDR`

`0.0.0.0/0` on 80 and 443 is there because the instance is a public web site. Rules for any other port are left alone. A console edit to ports 22, 80, or 443 is replaced the next time the script runs.

### Bootstrap

`user-data.sh` is passed as EC2 user data. cloud-init runs it once, as root, on first boot. The script is not a place to store secrets: user data is kept unencrypted, any process on the instance can read it from the metadata service, and the text is part of the `RunInstances` CloudTrail event.

Ubuntu 26.04’s own archives supply the stack. The packages are `apache2`, `mysql-server`, `php-fpm`, `php-mysql`, `php-cli`, `php-curl`, `php-mbstring`, `php-xml`, and `php-zip`. On this release those resolve to Apache 2.4, MySQL 8.4, and PHP 8.5.

PHP is wired through PHP-FPM. The script enables `proxy_fcgi` and `setenvif`, then enables whichever `php*-fpm` config the packages dropped in `conf-available`. Apache stays on the event MPM, and PHP runs in its own process pool. The config name is discovered at boot so a later PHP security update that changes the minor version still gets enabled.

`/var/www/html/index.html` is removed so Apache serves `index.php`. That page only prints the PHP version and whether `mysqli` is loaded.

Ubuntu’s MySQL packages authenticate the local `root` database user with the `auth_socket` plugin. From a shell on the instance, the client is `sudo mysql`. Create the application database user after launch, or extend `user-data.sh` to create it from a secret fetched at boot.

### Access

SSH uses the named key pair and the `ubuntu` user. The script blocks on `instance-status-ok` before it prints the address, which means sshd is up. `apt-get` in user data can still be in progress; the cloud-init log is the install record.

## Cost

Charges for a running host are the instance (default `t3.small`), the root EBS volume, and the public IPv4 address, all billed per hour. After you stop the instance, the EBS volume continues to accrue charges and the public address is released. A busy T instance in unlimited mode can add CPU-surplus charges on top of the hourly price.

## After the first page loads

Add the site’s virtual host, a MySQL user for the application, and TLS on top of this host. Edit `user-data.sh` before launch when those steps should happen on every new instance. Keep passwords in Secrets Manager or SSM Parameter Store and fetch them at boot with an instance role; do not write them into `user-data.sh`.
