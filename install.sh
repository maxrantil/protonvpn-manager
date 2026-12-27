#!/bin/bash
# ABOUTME: Simple installation script for VPN Manager core components

set -e # Exit on any error

# Core configuration
INSTALL_DIR="/usr/local/bin"

# The commands' root helpers: the DNS helper OpenVPN runs, and the watcher
# for dead-peer recovery (#379), run through sudo -n. They must stay
# root-owned: the connector refuses to use them otherwise.
HELPER_DIR="/usr/local/lib/protonvpn-manager"

# The NetworkManager DNS setup, the settings file in /etc and the config folder
# shellcheck source=src/vpn-setup
source "$(dirname "${BASH_SOURCE[0]}")/src/vpn-setup"
CONFIG_DIR="$HOME/.config/vpn"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Simple logging functions
log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }
log_warning() { echo -e "${YELLOW}[WARNING]${NC} $1"; }

# Check if running as root (shouldn't be)
if [[ $EUID -eq 0 ]]; then
	log_error "Don't run as root. Script will use sudo when needed."
	exit 1
fi

# Check for required dependencies
check_dependencies() {
	local program missing=() packages=()
	for program in curl ip openvpn flock; do
		if ! command -v "$program" &>/dev/null; then
			missing+=("$program")
			# shellcheck source=src/vpn-utils
			packages+=("$(source "$(dirname "${BASH_SOURCE[0]}")/src/vpn-utils" && package_for_program "$program")")
		fi
	done

	if [[ ${#missing[@]} -gt 0 ]]; then
		log_error "Missing dependencies: ${missing[*]}"
		log_info "Install with: sudo pacman -S ${packages[*]}"
		exit 1
	fi
}

# What to install, and where: packaging/files
load_file_list() {
	# shellcheck source=packaging/file-list.sh
	source packaging/file-list.sh && read_file_list packaging/files
}

# The package brings the same files. Copies from this script would come
# before them in PATH, and be left behind by its updates.
refuse_beside_package() {
	if command -v pacman &>/dev/null && pacman -Q protonvpn-manager &>/dev/null; then
		log_error "The protonvpn-manager package is installed. Remove the package first: sudo pacman -R protonvpn-manager"
		exit 1
	fi
}

# Install the listed files that belong in one directory. Root-owned, not
# writable by the user: these scripts run sudo and are executed by root
# hooks, so a user-writable copy would be a root backdoor.
# Args: $1 = directory, $2 = report the "name" or the "path"
install_listed() {
	local i src target
	for i in "${!FILE_SOURCE[@]}"; do
		src=${FILE_SOURCE[i]} target=${FILE_LOCAL[i]}
		[[ ${FILE_WHO[i]} == always && ${target%/*} == "$1" ]] || continue
		if [[ ! -f $src ]]; then
			log_error "Component not found: $src"
			exit 1
		fi
		sudo install -o root -g root -m "${FILE_MODE[i]}" "$src" "$target"
		if [[ $2 == path ]]; then
			log_info "Installed: $target"
		else
			log_info "Installed: ${target##*/}"
		fi
	done
}

# Install core components
install_components() {
	log_info "Installing VPN Manager components to $INSTALL_DIR"
	install_listed "$INSTALL_DIR" name
}

# Install the root helpers outside the user's reach
install_dns_helper() {
	sudo install -d -o root -g root -m 755 "$HELPER_DIR"
	install_listed "$HELPER_DIR" path
	if ! command -v resolvconf &>/dev/null; then
		log_warning "resolvconf not found: VPN DNS cannot be applied (DNS may leak)."
		log_warning "Install it with: sudo pacman -S openresolv"
	fi
}

usage() {
	cat <<EOF
Usage: ./install.sh [--no-nm-dns | --uninstall-nm-dns]
  (no option)         install everything, including the NetworkManager DNS setup
  --no-nm-dns         install everything except the NetworkManager DNS setup (and undo it)
  --uninstall-nm-dns  only undo the NetworkManager DNS setup
The 41-vpn-server-route hook (VPN recovery after a resume) is installed with
or without --no-nm-dns, and --uninstall-nm-dns leaves it in place.
EOF
}

# Install the 41-vpn-server-route hook (#294): when a link comes back after
# a resume, it restores the VPN server's route so the VPN recovers by
# itself. Needs only NetworkManager (not openresolv), and is installed with
# or without --no-nm-dns. Never fails the installer.
install_server_route_hook() {
	local hook="$NM_DISPATCHER_DIR/$SERVER_ROUTE_HOOK"
	if ! nm_running; then
		log_warning "Skipping $SERVER_ROUTE_HOOK: NetworkManager is not running. After a resume, run: vpn reconnect"
		return 0
	fi
	if ! ensure_root_dir "$NM_DISPATCHER_DIR" ||
		! install_root_file 755 "etc/NetworkManager/dispatcher.d/$SERVER_ROUTE_HOOK" "$hook"; then
		log_warning "Could not install $hook. After a resume, run: vpn reconnect"
		return 0
	fi
	log_info "Installed: $hook (the VPN recovers by itself after a resume)"
}

# Main installation
main() {
	local nm_dns=install
	if [[ $# -gt 1 ]]; then
		log_error "Too many options: $*"
		usage >&2
		exit 1
	fi
	case "${1:-}" in
	"") ;;
	--no-nm-dns) nm_dns=undo ;;
	--uninstall-nm-dns)
		refuse_beside_package
		uninstall_nm_dns
		if [[ -f $SYSTEM_CONF ]]; then
			setup_system_config "$NM_DNS_NOTE"
		fi
		log_info "NetworkManager DNS setup undone (see any warnings above)"
		return 0
		;;
	-h | --help)
		usage
		return 0
		;;
	*)
		log_error "Unknown option: $1"
		usage >&2
		exit 1
		;;
	esac

	echo "VPN Manager - Simple Installation"
	echo "=================================="

	# Check we're in the right directory
	if [[ ! -d "src" ]] || [[ ! -f "src/vpn" ]]; then
		log_error "Run this script from the VPN project root directory"
		exit 1
	fi

	refuse_beside_package
	load_file_list
	check_dependencies
	install_components
	install_dns_helper
	if [[ $nm_dns == install ]]; then
		install_nm_dns
	else
		uninstall_nm_dns
	fi
	install_server_route_hook
	setup_system_config "$NM_DNS_NOTE" take
	setup_config

	echo ""
	log_info "Installation complete!"
	echo ""
	echo "Next steps:"
	echo "1. Edit credentials: $CONFIG_DIR/vpn-credentials.txt"
	echo "2. Copy .ovpn files to: $CONFIG_DIR/locations/"
	echo "3. Test with: vpn help"
	echo ""
}

main "$@"
