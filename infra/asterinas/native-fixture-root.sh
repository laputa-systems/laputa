#!/bin/bash
set -euo pipefail
mkdir /stage/rootfs
tar -xf /stage/image.tar -C /stage/rootfs
rm /stage/image.tar
mkdir -p /stage/rootfs/work/target/x86_64-unknown-linux-musl/verification
cp -a /stage/source/. /stage/rootfs/work/
for product in xsh xsht xshi xsh-test-helper; do
    cp "/inputs/products/$product" "/stage/rootfs/usr/bin/$product"
    ln -sfn "/usr/bin/$product" "/stage/rootfs/work/target/x86_64-unknown-linux-musl/verification/$product"
done
chroot /stage/rootfs /bin/sh -ec '[ /bin/xsh -ef /usr/bin/xsh ] || ln -sf /usr/bin/xsh /bin/xsh'
cp /inputs/init /stage/rootfs/init
cp /inputs/linker /stage/rootfs/usr/local/bin/xsh-mold-linker
cp /inputs/mold /stage/rootfs/usr/local/bin/mold
chmod 755 /stage/rootfs/init /stage/rootfs/usr/local/bin/xsh-mold-linker /stage/rootfs/usr/local/bin/mold
cp /stage/image.env /stage/rootfs/etc/xsh-native.env
printf 'all\n' > /stage/rootfs/etc/xsh-native.selection
printf '127.0.0.1 localhost xsh-qualification\n::1 localhost ip6-localhost\n' > /stage/rootfs/etc/hosts
chown -R 1000:1000 /stage/rootfs/work
truncate -s 8G /stage/root.ext2
SOURCE_DATE_EPOCH=1 /sbin/mke2fs -q -F -t ext2 -L XSHNATIVE -d /stage/rootfs -E lazy_itable_init=0 /stage/root.ext2
/sbin/e2fsck -fn /stage/root.ext2
rm -r /stage/rootfs
chown "$HOST_UID:$HOST_GID" /stage/root.ext2
