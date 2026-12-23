// SPDX-License-Identifier: Apache-2.0
/*
 * Device topology for mkfs.xfs and xfs_repair, read from the kernel's block ioctls.
 *
 * There is no signature database here, so the overwrite check always reports a
 * failed probe. mkfs.xfs then refuses the device unless it is given -f.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <sys/ioctl.h>
#include <unistd.h>
#include <linux/fs.h>
#include <blkid/blkid.h>

struct laputa_blkid_probe {
	int fd;
	int logical;
	unsigned int physical;
	unsigned int minimum;
	unsigned int optimal;
	int alignment;
};

blkid_probe blkid_new_probe_from_filename(const char *filename)
{
	blkid_probe probe = calloc(1, sizeof(*probe));

	if (!probe)
		return NULL;
	probe->fd = open(filename, O_RDONLY | O_CLOEXEC);
	if (probe->fd < 0) {
		free(probe);
		return NULL;
	}
	return probe;
}

void blkid_free_probe(blkid_probe probe)
{
	if (!probe)
		return;
	close(probe->fd);
	free(probe);
}

int blkid_probe_enable_partitions(blkid_probe probe, int enable)
{
	(void)probe;
	(void)enable;
	return 0;
}

int blkid_do_fullprobe(blkid_probe probe)
{
	(void)probe;
	return -ENOSYS;
}

int blkid_probe_lookup_value(blkid_probe probe, const char *name, const char **data, size_t *length)
{
	(void)probe;
	(void)name;
	(void)data;
	(void)length;
	return -1;
}

blkid_topology blkid_probe_get_topology(blkid_probe probe)
{
	if (ioctl(probe->fd, BLKSSZGET, &probe->logical) ||
	    ioctl(probe->fd, BLKPBSZGET, &probe->physical) ||
	    ioctl(probe->fd, BLKIOMIN, &probe->minimum) ||
	    ioctl(probe->fd, BLKIOOPT, &probe->optimal) ||
	    ioctl(probe->fd, BLKALIGNOFF, &probe->alignment))
		return NULL;
	return probe;
}

unsigned long blkid_topology_get_logical_sector_size(blkid_topology topology)
{
	return topology->logical;
}

unsigned long blkid_topology_get_physical_sector_size(blkid_topology topology)
{
	return topology->physical;
}

unsigned long blkid_topology_get_minimum_io_size(blkid_topology topology)
{
	return topology->minimum;
}

unsigned long blkid_topology_get_optimal_io_size(blkid_topology topology)
{
	return topology->optimal;
}

unsigned long blkid_topology_get_alignment_offset(blkid_topology topology)
{
	return topology->alignment;
}
