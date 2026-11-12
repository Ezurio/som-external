#!/bin/sh
# SPDX-License-Identifier: LicenseRef-Ezurio-Clause
# Copyright (C) 2026 Ezurio
#
# Copy the i.MX9 DDR quick boot (QB) training data from one eMMC boot partition
# to another. The data lives in a 64 KiB hole inside flash.bin whose offset
# depends on the firmware in the container, so it is located the same way
# U-Boot's "qb" command does it: by parsing the container headers of each
# partition.
#
# Usage: copy_qb_data.sh <source boot device> <target boot device>

SRC=${1}
DST=${2}

SCAN_SIZE=131072
CONTAINER_ALIGN=1024
QB_SIZE=65536
IMG_TYPE_DDR_TDATA_DUMMY=13

warning() {
	if [ -x /usr/bin/systemd-cat ]; then
		echo "${1}" | /usr/bin/systemd-cat -t "${0}" -p warning
	else
		echo "${1}" >&2
	fi
}

rd() {
	# <file> <offset> <bytes>, native endian (little on i.MX9)
	od -An -tu"${3}" -j "${2}" -N "${3}" "${1}" | tr -d ' '
}

# Prints the byte offset of the QB data in the device
find_qb_offset() {
	hdrs=$(mktemp) || return 1
	dd if="${1}" of="${hdrs}" bs=1024 count=$((SCAN_SIZE / 1024)) 2>/dev/null || {
		rm -f "${hdrs}"
		return 1
	}

	cont=0
	while [ "${cont}" -lt "${SCAN_SIZE}" ]; do
		tag=$(rd "${hdrs}" $((cont + 3)) 1)
		ver=$(rd "${hdrs}" "${cont}" 1)
		if [ "${tag}" = 135 ] && { [ "${ver}" = 0 ] || [ "${ver}" = 2 ]; }; then
			num=$(rd "${hdrs}" $((cont + 11)) 1)
			[ "${num}" -le 16 ] || num=16
			prev_end=
			i=0
			while [ "${i}" -lt "${num}" ]; do
				e=$((cont + 16 + i * 128))
				off=$(rd "${hdrs}" "${e}" 4)
				size=$(rd "${hdrs}" $((e + 4)) 4)
				flags=$(rd "${hdrs}" $((e + 24)) 4)
				if [ $((flags & 15)) -eq "${IMG_TYPE_DDR_TDATA_DUMMY}" ] && [ "${size}" -eq 0 ]; then
					rm -f "${hdrs}"
					echo $((cont + off))
					return 0
				fi
				if [ -n "${prev_end}" ] && [ $((prev_end + QB_SIZE)) -eq "${off}" ]; then
					rm -f "${hdrs}"
					echo $((cont + prev_end))
					return 0
				fi
				prev_end=$((off + size))
				i=$((i + 1))
			done
		fi
		cont=$((cont + CONTAINER_ALIGN))
	done

	rm -f "${hdrs}"
	return 1
}

[ -b "${SRC}" ] && [ -b "${DST}" ] && [ "${SRC}" != "${DST}" ] || {
	echo "Usage: ${0} <source boot device> <target boot device>" >&2
	exit 1
}

src_off=$(find_qb_offset "${SRC}") || {
	warning "No DDR quick boot data location found in ${SRC}, not copying"
	exit 0
}
dst_off=$(find_qb_offset "${DST}") || {
	warning "No DDR quick boot data location found in ${DST}, not copying"
	exit 0
}

if [ $((src_off % 512)) -ne 0 ] || [ $((dst_off % 512)) -ne 0 ]; then
	warning "DDR quick boot data not sector aligned, not copying"
	exit 0
fi

ro_file=/sys/block/${DST##*/}/force_ro
ro_orig=
if [ -w "${ro_file}" ]; then
	read -r ro_orig < "${ro_file}"
	echo 0 > "${ro_file}"
fi

dd if="${SRC}" of="${DST}" bs=512 skip=$((src_off / 512)) \
	seek=$((dst_off / 512)) count=$((QB_SIZE / 512)) conv=notrunc,fsync \
	2>/dev/null
ret=$?

[ -z "${ro_orig}" ] || echo "${ro_orig}" > "${ro_file}"

if [ "${ret}" -ne 0 ]; then
	echo "Copying DDR quick boot data from ${SRC} to ${DST} failed" >&2
	exit 1
fi
