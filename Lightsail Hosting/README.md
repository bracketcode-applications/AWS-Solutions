# WordPress on Amazon Lightsail

A shareable template that launches one Lightsail instance from the current WordPress blueprint, with a static IPv4 address.

The folder is the repository. Account-specific values stay in `config.env`, which git ignores. Publish the folder and, in the GitHub repository settings, enable **Template repository** so other people can create their own copy with **Use this template**.

## Purpose

This starts a WordPress site on Lightsail from the AWS CLI. Lightsail supplies the instance plan, SSD, public address, data transfer allowance, and a blueprint that already has WordPress installed. The script selects that blueprint, creates the instance, and attaches a static IPv4 address so the site address survives a stop and start.

WordPress blueprints packaged by Bitnami were deprecated on November 19, 2026. New instances use the blueprint packaged by Lightsail. The script selects the active blueprint whose name is `WordPress`, and it refuses an inactive blueprint id.

## Repository layout

| File | Role |
| --- | --- |
| `launch-lightsail-wordpress.sh` | Resolves the blueprint and bundle, creates the instance, and attaches the static IP |
| `config.env.example` | Documented settings. Copy to `config.env` |
| `config.env` | Your Region, instance name, and plan. Not committed |

## Prerequisites

- AWS CLI v2, with credentials that can call Lightsail and STS in the target Region
- A Region where Lightsail is available
- `curl`, only when `SSH_CIDR=auto`, to read this machine’s public address from `https://checkip.amazonaws.com`

## Quick start

```bash
cp config.env.example config.env
```

Set `AWS_REGION` when the CLI has no default Region. Then:

```bash
./launch-lightsail-wordpress.sh
```

An instance name on the command line overrides `config.env`:

```bash
./launch-lightsail-wordpress.sh my-blog
```

Settings are applied in this order: the command-line instance name, then environment variables, then `config.env`, then the defaults in the launch script.

The script waits until Lightsail reports each operation as succeeded, then prints the plan price returned by the API, the public IP, and the admin URL.

## Configuration

Defined in `config.env.example`.

| Variable | Default | Meaning |
| --- | --- | --- |
| `AWS_REGION` | CLI default | Region for every API call |
| `INSTANCE_NAME` | `wordpress-1` | Lightsail instance name, unique in the Region |
| `AVAILABILITY_ZONE` | first available zone | For example `us-east-1a` |
| `BLUEPRINT_ID` | active `WordPress` blueprint | Set this only to pin a known active id |
| `BUNDLE_ID` | `nano_3_0` | Linux plan. Must be active and large enough for the blueprint |
| `IP_ADDRESS_TYPE` | `dualstack` | `dualstack`, `ipv4`, or `ipv6` |
| `STATIC_IP` | `true` | Allocate and attach a static IPv4 address |
| `STATIC_IP_NAME` | `<INSTANCE_NAME>-ip` | Static IP resource name |
| `KEY_PAIR_NAME` | empty | Existing Lightsail key pair. Empty uses `LightsailDefaultKeyPair` |
| `SSH_CIDR` | empty | `auto`, or an IPv4 CIDR, adds a TCP 22 allow rule |

To see current Linux plans:

```bash
aws lightsail get-bundles \
  --query "bundles[?isActive==\`true\` && contains(supportedPlatforms, 'LINUX_UNIX')].[bundleId,price,ramSizeInGb,cpuCount]" \
  --output table
```

## Technical details

### Blueprint

`get-blueprints` returns every image Lightsail can still describe, including inactive ones kept for instances that already exist. The launch uses a blueprint only when `isActive` is true and `name` is exactly `WordPress`. WordPress Multisite has a different name, so it is not selected.

When `BLUEPRINT_ID` is empty and exactly one blueprint matches, that id is used. When several match, the script stops and asks for `BLUEPRINT_ID`. A pinned id is checked the same way: it must exist, be active, and be named WordPress.

The Lightsail-packaged WordPress blueprint enforces IMDSv2. The script does not send user data. The image already contains WordPress, and user data is not a place to put the admin password.

### Plan, zone, and address family

`BUNDLE_ID` defaults to `nano_3_0`, the smallest current Linux example in the Lightsail CLI documentation. At launch the script reads `get-bundles` and requires the bundle to be active, to support `LINUX_UNIX`, and to have `power` greater than or equal to the blueprint’s `minPower`. The summary prints the price, vCPU, RAM, disk, and transfer allowance from that response.

The Availability Zone comes from `get-regions --include-availability-zones`. An empty `AVAILABILITY_ZONE` becomes the first zone whose state is `available`.

`IP_ADDRESS_TYPE` defaults to `dualstack`, which is the address family Lightsail uses for new instances that will hold a static IPv4 address. `ipv6` cannot take that static IPv4 address, and the script stops if both are requested.

### Static IP

With `STATIC_IP=true`, the script allocates `STATIC_IP_NAME` when that name is new, then attaches it to the instance. A later launch that finds the same name already attached to a different instance stops. The address printed at the end is the static IP.

The auto-assigned public IPv4 changes when the instance stops and starts. The static address does not, which is what a WordPress site URL needs. The static IP stays in the account after the instance is deleted. Release it in the same Region or it continues to accrue an hourly charge. While it is attached, Lightsail does not add a separate static-IP charge.

### Firewall

Lightsail firewalls only allow traffic. The most permissive rule for a port wins. The WordPress blueprint opens the site on TCP 80 and 443 and starts with SSH restricted. The Lightsail console SSH client uses that default.

An empty `SSH_CIDR` leaves those rules alone. `auto` or a CIDR calls `open-instance-public-ports` for TCP 22 from that range, which adds an allow rule and does not remove 80 or 443.

### Access

The operating-system user is whatever `get-instance-access-details` returns for SSH. The script requests only `accessDetails.username`. It does not print `privateKey` or the application password.

The WordPress administrator is `user`. The password is created on the instance and stored in `~/application_credentials`. Read it from an SSH session, or use **Retrieve default password** on the instance page in the Lightsail console. Sign in at `http://PUBLIC_IP/wp-login.php`, then change the password.

An empty `KEY_PAIR_NAME` uses the Region’s `LightsailDefaultKeyPair`. Download that private key yourself, outside this repository, with `aws lightsail download-default-key-pair`. A named key pair must already exist in the Region; the script checks it with `get-key-pair` and does not create or save key material.

### Names

Instance and static-IP names are unique per Region. Each name is 2–255 characters, starts and ends with a letter or digit, and may contain letters, digits, `.`, `_`, and `-`. Launching the default name a second time stops, because `wordpress-1` would already exist. Pass another name to launch a second site.

## Cost

Lightsail bills the selected plan by the month, prorated, for as long as the instance exists. Stopping the instance does not end the plan charge. The plan includes the SSD, the public IPv4 address, and a data transfer allowance; the script prints the current figures from `get-bundles`. Transfer past the allowance is billed separately. An attached static IP has no extra charge. An unattached static IP is billed per hour, including after the instance is deleted if you do not release the address.

## After the first login

Change the `user` password. Point a domain at the static IP when you have one, then enable HTTPS. Lightsail’s WordPress setup workflow can attach the static IP you already created, manage DNS, and request a Let’s Encrypt certificate. For that guided setup, TCP 22, 80, and 443 need to be reachable while it runs.
