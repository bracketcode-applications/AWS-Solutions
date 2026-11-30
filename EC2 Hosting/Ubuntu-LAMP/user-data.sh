#!/bin/bash
# First-boot bootstrap for the Ubuntu 26.04 LAMP instance.
# cloud-init runs this once, as root. Output is /var/log/cloud-init-output.log.
#
# Do not put passwords, keys, or other secrets in this file. User data is
# stored unencrypted, readable from the instance metadata service, and copied
# into the CloudTrail RunInstances event.

set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get install -y \
  -o Dpkg::Options::="--force-confdef" \
  -o Dpkg::Options::="--force-confold" \
  apache2 \
  mysql-server \
  php-fpm \
  php-mysql \
  php-cli \
  php-curl \
  php-mbstring \
  php-xml \
  php-zip

# PHP-FPM keeps Apache on the event MPM. libapache2-mod-php is not installed.
a2enmod proxy_fcgi setenvif rewrite

shopt -s nullglob
php_confs=(/etc/apache2/conf-available/php*-fpm.conf)
if ((${#php_confs[@]} == 0)); then
  echo "PHP-FPM Apache config was not installed" >&2
  exit 1
fi
a2enconf "$(basename "${php_confs[0]}" .conf)"
apache2ctl configtest

systemctl enable --now apache2 mysql

mapfile -t php_units < <(systemctl list-unit-files --type=service --no-legend 'php*-fpm.service' | awk '{print $1}')
if ((${#php_units[@]} == 0)); then
  echo "php-fpm service was not installed" >&2
  exit 1
fi
systemctl enable --now "${php_units[@]}"
systemctl restart apache2

rm -f /var/www/html/index.html
cat >/var/www/html/index.php <<'PHP'
<?php
header('Content-Type: text/html; charset=utf-8');
$mysqli = extension_loaded('mysqli') ? 'loaded' : 'not loaded';
echo '<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>LAMP</title></head><body>';
echo '<h1>Ubuntu 26.04 LAMP</h1>';
echo '<p>PHP ' . htmlspecialchars(PHP_VERSION, ENT_QUOTES, 'UTF-8') . '</p>';
echo '<p>mysqli extension: ' . htmlspecialchars($mysqli, ENT_QUOTES, 'UTF-8') . '</p>';
echo '</body></html>';
PHP
chown www-data:www-data /var/www/html/index.php
echo "LAMP bootstrap finished"
