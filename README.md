# AWS Solutions

Shell templates that launch a single web host from the AWS CLI. Each folder is self-contained: copy `config.env.example` to `config.env`, set the values for your account, and run the launch script. Account-specific files (`config.env`, `*.pem`) stay out of git.

| Folder | What it starts |
| --- | --- |
| [Lightsail Hosting](Lightsail%20Hosting/) | One Amazon Lightsail instance from the active WordPress blueprint, with a static IPv4 address |
| [EC2 Hosting/Ubuntu-LAMP](EC2%20Hosting/Ubuntu-LAMP/) | One Ubuntu 26.04 LTS EC2 instance that installs Apache, MySQL, and PHP on first boot |

Both need the AWS CLI v2 and credentials that can call the services in the target Region. Each folder’s README covers prerequisites, configuration, and what the script checks before it creates anything.
