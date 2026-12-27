#!/bin/bash
# ABOUTME: Automated uninstall script for VPN Management System on Artix/Arch Linux

set -e # Exit on any error

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Configuration - auto-detect project directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VPN_DIR="$SCRIPT_DIR"
LOCATIONS_DIR="$VPN_DIR/locations"
SRC_DIR="$VPN_DIR/src"
# Where install.sh puts what packaging/files lists
INSTALL_DIR=/usr/local/bin
HELPER_DIR=/usr/local/lib/protonvpn-manager
# The backup this run made, if any
BACKUP_DIR=""
NM_DNS_DROPIN=/etc/NetworkManager/conf.d/protonvpn-manager-dns.conf

# Functions
print_banner() {
	echo -e "${RED}"
	echo "╔═══════════════════════════════════════════════════════════╗"
	echo "║              VPN Management System Uninstaller            ║"
	echo "║                    Artix/Arch Linux                       ║"
	echo "╚═══════════════════════════════════════════════════════════╝"
	echo -e "${NC}"
}

log_info() {
	echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
	echo -e "${GREEN}[SUCCESS]${NC} $1"
}

log_warning() {
	echo -e "${YELLOW}[WARNING]${NC} $1"
}

log_error() {
	echo -e "${RED}[ERROR]${NC} $1"
}

# Whether the package is installed too: its files and settings are not ours
package_installed() {
	command -v pacman &>/dev/null && pacman -Q protonvpn-manager &>/dev/null
}

confirm_uninstall() {
	echo ""
	log_warning "This will remove the VPN Management System and all its components."
	log_info "The following will be removed:"
	echo "  • VPN scripts and utilities"
	echo "  • The settings of install.sh in /etc (not the NetworkManager DNS setup)"
	echo "  • Temporary files in /tmp"
	log_info "The VPN is disconnected first, and the kill switch turned off."
	echo ""
	log_info "The following will be preserved:"
	echo "  • Your ProtonVPN configuration files (*.ovpn)"
	echo "  • Your credentials file (vpn-credentials.txt)"
	echo "  • System packages (openvpn, curl, etc.)"
	echo ""

	read -p "Do you want to continue with uninstallation? (y/N): " -n 1 -r
	echo ""

	if [[ ! $REPLY =~ ^[Yy]$ ]]; then
		log_info "Uninstallation cancelled by user"
		exit 0
	fi
}

disconnect_vpn() {
	log_info "Ensuring VPN is disconnected..."

	# Without it the kill switch can neither be read nor turned off
	if ! sudo -v; then
		log_error "sudo is needed. Nothing was removed."
		exit 1
	fi

	if [[ -f "$SRC_DIR/vpn" ]] && [[ -x "$SRC_DIR/vpn" ]]; then
		# It succeeds when nothing is connected. When it fails the kill switch
		# stays on, and only these programs can turn it off
		local output
		if output=$("$SRC_DIR/vpn" disconnect 2>&1); then
			[[ -z $output ]] || echo "$output"
			log_success "VPN disconnected"
		else
			log_error "The VPN could not be disconnected. Nothing was removed."
			echo "$output" >&2
			log_info "Try: vpn cleanup (or $SRC_DIR/vpn cleanup). Then run this script again."
			exit 1
		fi
	fi

	# Stop only the daemon this tool started (its PID file), never every
	# OpenVPN process on the system
	local pid=""
	local pid_file="${VPN_PID_FILE:-/var/run/openvpn.pid}"
	if [[ -f $pid_file ]]; then
		pid=$(tr -cd '0-9' < "$pid_file")
	fi
	if [[ -n "$pid" ]] && [[ "$(cat "/proc/$pid/comm" 2>/dev/null)" == "openvpn" ]]; then
		log_warning "Stopping OpenVPN daemon started by VPN Manager (PID $pid)..."
		if sudo kill -TERM "$pid" 2>/dev/null; then
			log_success "OpenVPN process terminated"
		else
			log_warning "Could not terminate OpenVPN process $pid"
		fi
	fi
}

cleanup_temp_files() {
	log_info "Cleaning up temporary files..."

	local temp_files=(
		"/tmp/vpn_connect.lock"
		"/tmp/vpn_performance.cache"
		"/tmp/vpn_tester.log"
		"/tmp/vpn_current_profile.txt"
		"/tmp/vpn_last_profile.txt"
		"/tmp/vpn_backup_dns_*"
	)

	local removed_count=0

	for file_pattern in "${temp_files[@]}"; do
		if compgen -G "$file_pattern" >/dev/null 2>&1; then
			# Intentional globbing for file pattern expansion
			# shellcheck disable=SC2086
			if rm -f $file_pattern 2>/dev/null; then
				removed_count=$((removed_count + 1))
			fi
		fi
	done

	if [[ $removed_count -gt 0 ]]; then
		log_success "Removed $removed_count temporary files"
	else
		log_info "No temporary files to clean up"
	fi
}

backup_user_data() {
	log_info "Backing up user data..."

	local dir backed_up=0 count old_umask
	dir="$HOME/vpn-backup-$(date +%Y%m%d-%H%M%S)"

	# Credentials: for the user only
	old_umask=$(umask)
	umask 077
	if mkdir -p "$dir"; then
		log_success "Created backup directory: $dir"

		# Backup credentials
		if [[ -f "$VPN_DIR/vpn-credentials.txt" ]]; then
			if cp "$VPN_DIR/vpn-credentials.txt" "$dir/"; then
				log_success "Backed up credentials file"
				backed_up=$((backed_up + 1))
			fi
		fi

		# Backup OpenVPN configs, with their subdirectories
		if [[ -d "$LOCATIONS_DIR" ]]; then
			count=$(find "$LOCATIONS_DIR" -name "*.ovpn" -type f | wc -l)
			if [[ $count -gt 0 ]] && mkdir "$dir/locations"; then
				if ! (cd "$LOCATIONS_DIR" && find . -name "*.ovpn" -type f -exec cp --parents -t "$dir/locations" {} +); then
					log_warning "Not every profile could be backed up; they stay in $LOCATIONS_DIR"
				fi
				count=$(find "$dir/locations" -type f | wc -l)
				if [[ $count -gt 0 ]]; then
					log_success "Backed up $count OpenVPN configuration files"
					backed_up=$((backed_up + 1))
				fi
			fi
		fi

		if [[ $backed_up -gt 0 ]]; then
			BACKUP_DIR=$dir
			log_success "User data backed up to: $BACKUP_DIR"
		else
			# Only empty directories are in it
			find "$dir" -depth -type d -empty -delete
			log_info "No user data found to backup"
		fi
	else
		log_error "Failed to create backup directory"
	fi
	umask "$old_umask"
}

remove_vpn_directory() {
	# Remove what install.sh installed. The source checkout ($VPN_DIR) is
	# deliberately left alone: deleting the directory this script runs from
	# would destroy a git working tree (and any uncommitted work in it).
	log_info "Removing installed components..."

	local removed=0 i target
	for target in "${FILE_LOCAL[@]}"; do
		if [[ ${target%/*} == "$INSTALL_DIR" && -f $target ]]; then
			# Plain arithmetic: ((removed++)) returns 1 when removed is 0 (set -e)
			if sudo rm -f "$target"; then
				removed=$((removed + 1))
			fi
		fi
	done
	# The root helpers, the last one first: the dead-peer watcher (#379) is
	# stopped, then removed
	for ((i = ${#FILE_LOCAL[@]} - 1; i >= 0; i--)); do
		target=${FILE_LOCAL[i]}
		[[ ${target%/*} == "$HELPER_DIR" && -f $target ]] || continue
		if [[ ${target##*/} == vpn-tunnel-watch ]]; then
			sudo "$target" stop 2>/dev/null || true
		fi
		if sudo rm -f "$target"; then
			removed=$((removed + 1))
		fi
	done
	if [[ -d $HELPER_DIR ]]; then
		sudo rmdir "$HELPER_DIR" 2>/dev/null || true
	fi
	if package_installed; then
		log_info "Kept: the protonvpn-manager package and its settings in /etc"
	elif [[ -f /etc/protonvpn-manager.conf ]]; then
		if sudo rm -f /etc/protonvpn-manager.conf; then
			removed=$((removed + 1))
		fi
	fi
	log_success "Removed $removed installed file(s)"
	log_info "Source directory kept: $VPN_DIR (delete it manually if you no longer need it)"
}

# Remove the 41-vpn-server-route hook install.sh puts in NetworkManager
# (#294), and a temp file a failed install may have left. NetworkManager
# reads its dispatcher scripts on every event: nothing to restart.
remove_server_route_hook() {
	local dir=/etc/NetworkManager/dispatcher.d
	if [[ -L $dir/41-vpn-server-route ]] && package_installed; then
		log_info "Kept: $dir/41-vpn-server-route (a link of the package)"
	elif [[ -f $dir/41-vpn-server-route ]]; then
		if sudo rm -f "$dir/41-vpn-server-route"; then
			log_success "Removed $dir/41-vpn-server-route"
		else
			log_warning "Could not remove $dir/41-vpn-server-route"
		fi
	fi
	# The DNS setup stays, as always, but its hook needs the programs that
	# are gone now; the package has its own
	if [[ -f $dir/40-vpn-dns-repair && ! -L $dir/40-vpn-dns-repair ]] && package_installed; then
		log_warning "$dir/40-vpn-dns-repair is still there and does nothing now: the VPN's DNS is no longer repaired. Undo the old DNS setup: remove it and /etc/NetworkManager/conf.d/protonvpn-manager-dns.conf, then restart NetworkManager"
	fi
	if [[ -e $dir/.41-vpn-server-route.tmp ]]; then
		sudo rm -f "$dir/.41-vpn-server-route.tmp" 2>/dev/null || true
	fi
}

check_package_removal() {
	log_info "Checking for package removal options..."

	local vpn_packages=("openvpn" "curl" "bc" "libnotify" "iproute2")
	local can_remove=()
	local keep_packages=()

	for pkg in "${vpn_packages[@]}"; do
		if pacman -Qi "$pkg" &>/dev/null; then
			# Check if package is used by other applications (simplified check)
			if [[ "$pkg" == "curl" ]] || [[ "$pkg" == "bc" ]] || [[ "$pkg" == "libnotify" ]] || [[ "$pkg" == "iproute2" ]]; then
				keep_packages+=("$pkg")
			else
				can_remove+=("$pkg")
			fi
		fi
	done

	if [[ ${#can_remove[@]} -gt 0 ]]; then
		log_info "The following packages could be removed if no longer needed:"
		for pkg in "${can_remove[@]}"; do
			echo "  • $pkg"
		done
		echo ""
		log_warning "To remove these packages manually, run:"
		echo "  sudo pacman -Rs ${can_remove[*]}"
		echo ""
	fi

	if [[ ${#keep_packages[@]} -gt 0 ]]; then
		log_info "The following packages are commonly used by other applications and were kept:"
		for pkg in "${keep_packages[@]}"; do
			echo "  • $pkg"
		done
	fi
}

run_post_uninstall_verification() {
	log_info "Running post-uninstall verification..."

	local issues=0

	# Check if the installed files are gone (the source directory is kept)
	local target left=()
	for target in "${FILE_LOCAL[@]}"; do
		if [[ (${target%/*} == "$INSTALL_DIR" || ${target%/*} == "$HELPER_DIR") && -e $target ]]; then
			left+=("$target")
		fi
	done
	if [[ -e /etc/protonvpn-manager.conf ]] && ! package_installed; then
		left+=(/etc/protonvpn-manager.conf)
	fi
	target=/etc/NetworkManager/dispatcher.d/41-vpn-server-route
	if [[ -f $target ]] && ! { [[ -L $target ]] && package_installed; }; then
		left+=("$target")
	fi
	if [[ ${#left[@]} -gt 0 ]]; then
		log_error "✗ Still installed: ${left[*]}"
		issues=$((issues + 1))
	else
		log_success "✓ Installed files removed"
	fi

	# Check if OpenVPN processes are stopped
	if pgrep -x openvpn &>/dev/null; then
		log_warning "✗ OpenVPN processes still running"
		issues=$((issues + 1))
	else
		log_success "✓ No OpenVPN processes running"
	fi

	# Check temp files cleanup
	TEMP_FILES_LEFT=0
	if [[ -f "/tmp/vpn_connect.lock" ]] || [[ -f "/tmp/vpn_performance.cache" ]] || [[ -f "/tmp/vpn_tester.log" ]]; then
		TEMP_FILES_LEFT=1
	fi

	if [[ $TEMP_FILES_LEFT -eq 1 ]]; then
		log_warning "✗ Some temporary files may still exist"
		issues=$((issues + 1))
	else
		log_success "✓ Temporary files cleaned up"
	fi

	if [[ $issues -eq 0 ]]; then
		log_success "All post-uninstall verification checks passed"
	else
		log_warning "Post-uninstall verification found $issues issues"
		log_info "These issues may require manual cleanup"
	fi

	# Files that are left: no success to report
	[[ ${#left[@]} -eq 0 ]]
}

print_completion_message() {
	echo ""
	echo -e "${GREEN}╔═══════════════════════════════════════════════════════════╗${NC}"
	echo -e "${GREEN}║                  Uninstallation Complete!                ║${NC}"
	echo -e "${GREEN}╚═══════════════════════════════════════════════════════════╝${NC}"
	echo ""
	log_success "VPN Management System has been uninstalled successfully!"
	echo ""

	if [[ -n $BACKUP_DIR ]]; then
		echo -e "${BLUE}Backup Information:${NC}"
		echo "Your configuration files have been backed up to:"
		echo "  $BACKUP_DIR"
		echo ""
		log_info "You can restore these files if you reinstall the system later"
		echo ""
	fi

	echo -e "${YELLOW}What was removed:${NC}"
	echo "• VPN management scripts and utilities"
	if ! package_installed; then
		echo "• /etc/protonvpn-manager.conf and the 41-vpn-server-route hook"
	fi
	if [[ $TEMP_FILES_LEFT -eq 0 ]]; then
		echo "• Temporary files in /tmp"
	fi
	echo ""

	echo -e "${YELLOW}What was preserved:${NC}"
	echo "• System packages (openvpn, curl, etc.)"
	echo "• Your profiles, credentials and settings in ~/.config/vpn, and logs in ~/.local/state/vpn"
	if [[ -e $NM_DNS_DROPIN ]] && ! package_installed; then
		echo "• The NetworkManager DNS setup; undo it with: ./install.sh --uninstall-nm-dns"
	fi
	echo ""

	log_info "To completely remove system packages, see the package removal suggestions above"
	echo ""
	log_info "Thank you for using the VPN Management System!"
}

# Main uninstallation process
main() {
	print_banner

	log_info "Starting VPN Management System uninstallation..."

	# What install.sh installed; stops here, before any change, when it
	# can't be read
	# shellcheck source=packaging/file-list.sh
	source "$VPN_DIR/packaging/file-list.sh"
	read_file_list "$VPN_DIR/packaging/files"

	# Confirm with user
	confirm_uninstall

	# Uninstallation steps
	disconnect_vpn
	cleanup_temp_files
	backup_user_data
	remove_vpn_directory
	remove_server_route_hook
	check_package_removal

	# Verification
	if ! run_post_uninstall_verification; then
		log_error "The uninstallation is not complete: see the files above"
		exit 1
	fi

	print_completion_message
}

# Run main function
main "$@"
