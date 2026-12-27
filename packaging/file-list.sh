#!/bin/bash
# ABOUTME: Reads packaging/files into arrays; sourced by install.sh, uninstall.sh and packaging/build-tree.sh
# ABOUTME: Root installs and removes what the list names, so a line that isn't exactly as described there is refused

# Change the paths in a file from install.sh's to the package's. The entries
# of a PATH first: the package's directory doesn't belong there. Args: $1 = file
package_paths() {
    sed -i -E -e 's#/usr/local/sbin:/usr/local/bin:##g' \
        -e 's#/usr/local/(lib/protonvpn-manager|bin)([^A-Za-z0-9_.-]|$)#/usr/lib/protonvpn-manager\2#g' "$1"
}

# Fills FILE_TYPE, FILE_SOURCE, FILE_MODE, FILE_LOCAL, FILE_PACKAGE and
# FILE_WHO, one element per entry. Returns 1, with a message, when the list
# can't be read or any line is wrong. Args: $1 = the list
# shellcheck disable=SC2034  # read by the scripts that source this
read_file_list() {
    local list=$1 number=0 line type source mode in_local in_package who extra target targets=""
    local path='/([A-Za-z0-9_.-]+/)*[A-Za-z0-9_.-]+'
    FILE_TYPE=() FILE_SOURCE=() FILE_MODE=() FILE_LOCAL=() FILE_PACKAGE=() FILE_WHO=()
    if [[ ! -f $list || ! -r $list ]]; then
        echo "Cannot read the list of files: $list" >&2
        return 1
    fi
    while IFS= read -r line || [[ -n $line ]]; do
        number=$((number + 1))
        [[ $line =~ ^[[:space:]]*(#|$) ]] && continue
        read -r type source mode in_local in_package who extra <<< "$line"
        if ! { [[ $type == file && $source =~ ^${path#/}$ && $mode =~ ^(755|644)$ ]] ||
            [[ $type == link && $source =~ ^$path$ && $mode == - && $in_local == - ]]; } ||
            ! [[ $in_local =~ ^(-|$path)$ && $in_package =~ ^(-|$path)$ && $who =~ ^(always|setup)$ && -z $extra ]] ||
            [[ "/$source/$in_local/$in_package/" == */../* ]]; then
            echo "$list, line $number: not a valid entry: $line" >&2
            return 1
        fi
        # The names are the sources', and no target is there twice
        for target in "$in_local" "$in_package"; do
            [[ $target != - ]] || continue
            if [[ ${target##*/} != "${source##*/}" || $targets == *" $target "* ]]; then
                echo "$list, line $number: another name than its source, or a second time: $target" >&2
                return 1
            fi
        done
        targets+=" $in_local $in_package "
        FILE_TYPE+=("$type")
        FILE_SOURCE+=("$source")
        FILE_MODE+=("$mode")
        FILE_LOCAL+=("$in_local")
        FILE_PACKAGE+=("$in_package")
        FILE_WHO+=("$who")
    done < "$list"
    if [[ ${#FILE_SOURCE[@]} -eq 0 ]]; then
        echo "The list of files is empty: $list" >&2
        return 1
    fi
}
