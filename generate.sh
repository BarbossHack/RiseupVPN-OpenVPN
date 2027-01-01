#!/usr/bin/env bash

set -euo pipefail

VERB=1
NO_IPV6=0
NO_UP_DOWN=0
LOCATION_FILTER=""
SAMPLE_CONF=""

while [[ $# -gt 0 ]]; do
	case "$1" in
	-v)
		CURL_NO_SILENT=
		VERB=3
		;;
	-vvv)
		CURL_VERBOSE=1
		CURL_NO_SILENT=
		VERB=5
		set -x
		;;
	--no-ipv6)
		NO_IPV6=1
		;;
	--no-up-down)
		NO_UP_DOWN=1
		;;
	--config)
		if [[ $# -lt 2 || -z "$2" ]]; then
			echo -e "\e[31m[-] Missing value for --config , eg: --config /path/to/riseup-ovpn.sample.conf\e[0m"
			exit 1
		fi
		SAMPLE_CONF="$2"
		shift
		;;
	--config=*)
		SAMPLE_CONF="${1#*=}"
		if [[ -z "$SAMPLE_CONF" ]]; then
			echo -e "\e[31m[-] Missing value for --config , eg: --config /path/to/riseup-ovpn.sample.conf\e[0m"
			exit 1
		fi
		;;
	--location)
		if [[ $# -lt 2 || -z "$2" ]]; then
			echo -e "\e[31m[-] Missing value for --location , eg: --location \"Paris\"\e[0m"
			exit 1
		fi
		LOCATION_FILTER="${LOCATION_FILTER:+$LOCATION_FILTER,}$2"
		shift
		;;
	--location=*)
		location_val="${1#*=}"
		if [[ -z "$location_val" ]]; then
			echo -e "\e[31m[-] Missing value for --location , eg: --location \"Paris\"\e[0m"
			exit 1
		fi
		LOCATION_FILTER="${LOCATION_FILTER:+$LOCATION_FILTER,}$location_val"
		;;
	esac
	shift
done

SELECTED_LOCATIONS=()
if [[ -n "$LOCATION_FILTER" ]]; then
	IFS=',' read -ra raw_locations <<<"$LOCATION_FILTER"
	for loc in "${raw_locations[@]}"; do
		loc="${loc#"${loc%%[![:space:]]*}"}"
		loc="${loc%"${loc##*[![:space:]]}"}"
		loc="${loc,,}"
		[[ -n "$loc" ]] && SELECTED_LOCATIONS+=("$loc")
	done
	if [[ ${#SELECTED_LOCATIONS[@]} -eq 0 ]]; then
		echo -e "\e[31m[-] Missing value for --location , eg: --location \"Paris\"\e[0m"
		exit 1
	fi
fi

OVPN_CONF=riseup-ovpn.conf

if [[ -z "$SAMPLE_CONF" ]]; then
	SCRIPT_PATH="${BASH_SOURCE[0]}"
	while [[ -L "$SCRIPT_PATH" ]]; do
		SCRIPT_DIR=$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd)
		SCRIPT_PATH=$(readlink "$SCRIPT_PATH")
		[[ "$SCRIPT_PATH" != /* ]] && SCRIPT_PATH="$SCRIPT_DIR/$SCRIPT_PATH"
	done
	SCRIPT_DIR=$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd)
	SAMPLE_CONF="$SCRIPT_DIR/riseup-ovpn.sample.conf"
fi

if [[ ! -f "$SAMPLE_CONF" || ! -r "$SAMPLE_CONF" ]]; then
	echo -e "\e[31m[-] Sample OpenVPN config file not found or not readable: $SAMPLE_CONF\e[0m"
	echo -e "\e[33;3mSpecify its path using --config /path/to/riseup-ovpn.sample.conf\e[0m"
	exit 1
fi

# Check requirements
if ! command -v jq >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1 || ! command -v ip >/dev/null 2>&1; then
	echo -e "\e[31m[-] Please install the following requirements to run this script:\e[0m"
	echo "Debian    $ apt install -y jq curl iproute2"
	echo "Fedora    $ dnf install -y jq curl iproute"
	echo "Alpine    $ apk add jq curl iproute2"
	echo "OpenWrt   $ apk add jq curl iproute2"
	echo "Nixos     $ nix-shell -p jq curl iproute2"
	echo "Archlinux $ pacman -Sy --noconfirm jq curl iproute2"
	echo "VoidLinux $ xbps-install -Sy jq curl iproute2"
	exit 1
fi

echo "Please wait, riseup API can be very slow..."

# Download new VPN client certs (private and public keys)
if [ -n "${CURL_NO_SILENT+x}" ]; then echo "curl riseup certificate from https://api.black.riseup.net/3/cert"; fi
# shellcheck disable=SC2086
key_cert=$(curl ${CURL_VERBOSE:+-v} ${CURL_NO_SILENT--sS} --proto '=https' --tlsv1.2 --fail --connect-timeout 10 --retry 3 -H "Accept: text/html" https://api.black.riseup.net/3/cert)
# shellcheck disable=SC2086
ca_cert=$(curl ${CURL_VERBOSE:+-v} ${CURL_NO_SILENT--sS} --proto '=https' --tlsv1.2 --fail --connect-timeout 10 --retry 3 -H "Accept: text/html" https://black.riseup.net/ca.crt)

# Copy the sample openvpn conf
cp "$SAMPLE_CONF" "$OVPN_CONF"
chmod 0600 "$OVPN_CONF"
sed -i '/^remote .*$/d' $OVPN_CONF
sed -i "s/^verb .*$/verb $VERB/g" $OVPN_CONF
key=$(echo "$key_cert" | sed -e '/BEGIN RSA/,/END RSA/!d')
cert=$(echo "$key_cert" | sed -e '/BEGIN CERTIFICATE/,/END CERTIFICATE/!d')
echo -e "\n<key>\n$key\n</key>" >>$OVPN_CONF
echo -e "\n<cert>\n$cert\n</cert>" >>$OVPN_CONF
echo -e "\n<ca>\n$ca_cert\n</ca>" >>$OVPN_CONF

if [[ $NO_IPV6 -eq 1 ]]; then
	echo -e "\e[33;3mIPv6 disabled.\e[0m"
	echo '
# Disable IPv6
pull-filter ignore "tun-ipv6"
pull-filter ignore "route-ipv6"
pull-filter ignore "ifconfig-ipv6"
pull-filter ignore "redirect-gateway"
block-ipv6
redirect-gateway def1' >>$OVPN_CONF
elif ! ip a | grep inet6 >/dev/null 2>&1; then
	echo -e "\e[33;3mIPv6 appears to be disabled on your host. You may want to explicitly disable it using --no-ipv6\e[0m"
fi

if [[ $NO_UP_DOWN -eq 1 ]]; then
	echo -e "\e[33;3mUp/down scripts disabled.\e[0m"
else
	echo -e "\e[33;3mAdding up/down scripts to avoid using ISP dns servers. Disable them with --no-up-down\e[0m"
	echo '
# Up/down scripts (avoid using ISP dns servers)
script-security 2
up "/usr/bin/env bash -c '\''/etc/openvpn/update-resolv-conf $* || /etc/openvpn/up.sh $*'\''"
down "/usr/bin/env bash -c '\''/etc/openvpn/update-resolv-conf $* || /etc/openvpn/down.sh $*'\''"' >>$OVPN_CONF
fi

# Get the VPN IP list, and add them to openvpn conf
if [ -n "${CURL_NO_SILENT+x}" ]; then echo "curl riseup servers list from https://api.black.riseup.net/3/config/eip-service.json"; fi
# shellcheck disable=SC2086
gateways=$(curl ${CURL_VERBOSE:+-v} ${CURL_NO_SILENT--sS} --proto '=https' --tlsv1.2 --fail --connect-timeout 10 --retry 3 -H "Accept: application/json" https://api.black.riseup.net/3/config/eip-service.json | jq '.gateways')

if [[ ${#SELECTED_LOCATIONS[@]} -gt 0 ]]; then
	echo -e "\e[33;3mFiltering servers by location: $LOCATION_FILTER\e[0m"
fi

added_remotes=0
for gateway_b64 in $(echo "$gateways" | jq -r '.[] | @base64'); do
	gateway=$(echo "$gateway_b64" | base64 -d)
	ip_address=$(echo "$gateway" | jq -r '.ip_address')
	host=$(echo "$gateway" | jq -r '.host')
	location=$(echo "$gateway" | jq -r '.location')
	if [[ ${#SELECTED_LOCATIONS[@]} -gt 0 ]]; then
		matched=0
		location_lc="${location,,}"
		for selected in "${SELECTED_LOCATIONS[@]}"; do
			if [[ "$location_lc" == "$selected" ]]; then
				matched=1
				break
			fi
		done
		if [[ $matched -eq 0 ]]; then
			continue
		fi
	fi
	ports=$(echo "$gateway" | jq -r '.capabilities.transport[] | select( .type | contains("openvpn")) | .ports[]')
	for port in $ports; do
		sed -i "/^remote-random$/i remote $ip_address $port # $host ($location)" $OVPN_CONF
		added_remotes=$((added_remotes + 1))
	done
done

if [[ $added_remotes -eq 0 ]]; then
	available_locations=$(echo "$gateways" | jq -r '[.[] | select(.capabilities.transport[]?.type | contains("openvpn")) | .location] | unique | sort | join(", ")')
	echo -e "\e[31m[-] No servers found matching location(s): $LOCATION_FILTER\e[0m"
	echo -e "\e[33;3mAvailable locations: $available_locations\e[0m"
	rm -f "$OVPN_CONF"
	exit 1
fi

echo "OpenVPN conf was created with success !"
echo -e "\e[36m$ sudo openvpn --config $OVPN_CONF\e[0m"
