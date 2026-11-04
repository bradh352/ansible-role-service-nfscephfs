#!/bin/bash

CEPHFS_ROOT=/mnt/cephfs
MOUNTPOINT={{ mountpoint }}

die() {
	echo "$*"
	exit 1
}

# If the MDS evicts this client (e.g. its session times out while the network
# path is interrupted) the kernel client is blocklisted and every access to the
# mount returns EACCES, even for root, until it is remounted.  The mount uses
# recover_session=clean to reconnect on its own, but verify it here so a dead
# mount gets fixed (or at least reported as such) rather than surfacing as a
# misleading "failed to create user home".
#
# Don't use mountpoint(1) to detect the mount: it stat()s the path, which fails
# with EACCES on a dead mount, so it reports "not mounted" and a new mount gets
# stacked on top of the dead one.  Read the mount table instead.
is_mounted() {
	awk -v m="${CEPHFS_ROOT}" '$2 == m { found = 1 } END { exit !found }' /proc/self/mounts
}

mount_healthy() {
	is_mounted || return 1
	timeout 30 stat -t "${MOUNTPOINT}" >/dev/null 2>&1
}

if ! mount_healthy ; then
	echo "cephfs mount ${CEPHFS_ROOT} unhealthy, remounting"
	# Loop in case mounts are already stacked on the mountpoint.
	for i in {1..5}; do
		is_mounted || break
		umount -f "${CEPHFS_ROOT}" || umount -l "${CEPHFS_ROOT}"
	done
	is_mounted && die "cephfs mount ${CEPHFS_ROOT} unhealthy: unable to unmount"
	mount "${CEPHFS_ROOT}" || die "cephfs mount ${CEPHFS_ROOT} unhealthy: remount failed"
	mount_healthy || die "cephfs mount ${CEPHFS_ROOT} unhealthy after remount"
	echo "cephfs mount ${CEPHFS_ROOT} remounted"
fi

kinit -k -t /etc/krb5.keytab || die "failed to kinit"

set -o pipefail

for i in {1..5}; do
	users=$(ldapsearch -b "{{ nfscephfs_homes_groupdn }}" "(objectClass=groupOfNames)" 2>/dev/null | grep member | sed -E -e 's/.*uid=(.*)/\1/' | cut -d , -f 1)
	if [ "$?" = "0" ]; then
		break
	fi
	sleep 1
done

failed=0
for user in $users ; do
	if [ ! -d "${MOUNTPOINT}/${user}" ] ; then
		if ! install -d -o $user -g $user -m 700 ${MOUNTPOINT}/${user} ; then
			echo "failed to create user $user home"
			failed=1
			continue
		fi
	fi
{% for link in nfscephfs_homes_links %}
	if [ ! -L "${MOUNTPOINT}/${user}/{{ link.dest }}" ] ; then
		src=$(echo "{{ link.src }}" | sed -e "s/{user}/${user}/g")
		ln -sf "${src}" "${MOUNTPOINT}/${user}/{{ link.dest }}"
	fi
{% endfor %}
done

exit $failed
