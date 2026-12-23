/* SPDX-License-Identifier: Apache-2.0 */
/* The part of util-linux's libblkid API that xfsprogs calls. */
#ifndef LAPUTA_BLKID_H
#define LAPUTA_BLKID_H

typedef struct laputa_blkid_probe *blkid_probe;
typedef struct laputa_blkid_probe *blkid_topology;

blkid_probe blkid_new_probe_from_filename(const char *filename);
void blkid_free_probe(blkid_probe probe);

int blkid_probe_enable_partitions(blkid_probe probe, int enable);
int blkid_do_fullprobe(blkid_probe probe);
int blkid_probe_lookup_value(blkid_probe probe, const char *name, const char **data, size_t *length);

blkid_topology blkid_probe_get_topology(blkid_probe probe);
unsigned long blkid_topology_get_logical_sector_size(blkid_topology topology);
unsigned long blkid_topology_get_physical_sector_size(blkid_topology topology);
unsigned long blkid_topology_get_minimum_io_size(blkid_topology topology);
unsigned long blkid_topology_get_optimal_io_size(blkid_topology topology);
unsigned long blkid_topology_get_alignment_offset(blkid_topology topology);

#endif
