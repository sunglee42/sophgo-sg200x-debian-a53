#!/bin/sh
#
set -ex

GITREF=$(cat /tmp/install/gitref)
BOARD=$(cat /tmp/install/board)
CHIP_VENDOR=$(cat /tmp/install/chip_vendor)
VARIANT=$(cat /tmp/install/variant)
HOSTNAME=$(cat /tmp/install/hostname)
STORAGETYPE=$(cat /tmp/install/storage)


export LC_ALL=C LANGUAGE=C LANG=C

mount proc -t proc /proc
mount -B sys /sys
mount -B run /run
mount -B dev /dev
#mount devpts -t devpts /dev/pts


#
# Change root password to 'rv'
#
usermod --password "$(echo rv | openssl passwd -1 -stdin)" root

#
# Add a new user debian and its passwd is `rv`
#
mkdir -p /home/debian
useradd --password dummy \
    -G cdrom,floppy,sudo,audio,dip,video,plugdev \
    --home-dir /home/debian --shell /bin/bash debian || true
chown debian:debian /home/debian
# Set password to 'debian'
usermod --password "$(echo rv | openssl passwd -1 -stdin)" debian || true

# Set up fstab
cat > /etc/fstab <<EOF
# <file system> <mount point>   <type>  <options>                 <dump>  <pass>
/dev/root       /               auto    defaults                  1       1
EOF

if [ "$STORAGETYPE" = "sd" ]; then
  cat >> /etc/fstab <<EOF
/dev/mmcblk0p1  /boot           auto    defaults                  1       2
EOF
fi



#regenerate SSH keys on first boot
cat > /etc/systemd/system/finalize-image.service <<EOF
[Unit]
Description=Finalize the Image
Before=ssh.service

[Service]
Type=oneshot
ExecStartPre=-/usr/sbin/parted -s -f /dev/mmcblk0 resizepart 2 100%
ExecStartPre=-/usr/sbin/resize2fs /dev/mmcblk0p2
ExecStartPre=-/bin/dd if=/dev/hwrng of=/dev/urandom count=1 bs=4096
ExecStartPre=-/bin/sh -c "/bin/rm -f -v /etc/ssh/ssh_host_*_key*"
ExecStart=/usr/bin/ssh-keygen -A -v
ExecStartPost=/bin/systemctl disable finalize-image

[Install]
WantedBy=multi-user.target
EOF

if [ "$STORAGETYPE" = "emmc" ]; then
sed -i -e 's|ExecStartPre=-/usr/sbin/parted -s -f /dev/mmcblk0 resizepart 2 100%|ExecStartPre=-/usr/sbin/parted -s -f /dev/mmcblk0 resizepart 1 100%|' /etc/systemd/system/finalize-image.service
fi
if echo "$VARIANT" | grep -q "kvm" ; then
sed -i 's|resizepart 2 100%|resizepart 2 25%|g' /etc/systemd/system/finalize-image.service
fi

cat /etc/systemd/system/finalize-image.service

# Exclude unused peripheral drivers from the CPU-only A53 image,
# including copies from later kernel and OSDRV package updates.
if [ "$BOARD" = licheea53nano ] && [ "$VARIANT" = e ]; then
  for module in soph_fast_image soph_mipi_rx soph_snsr_i2c soph_vi soph_vpss \
                soph_dwa soph_vo soph_mipi_tx soph_rgn soph_vcodec soph_jpeg \
                soph_vc_driver soph_ive soph_tpu soph_wiegand soph_mon soph_fb \
                aic8800_bsp aic8800_fdrv 8733bs hynitron_touch \
                hynitron_touch_new gt9xx; do
    for directory in /mnt/system/ko /lib/modules /usr/lib/modules; do
      printf 'path-exclude=%s/*/%s.ko*\n' "$directory" "$module"
    done
  done > /etc/dpkg/dpkg.cfg.d/licheea53nano-media

  mkdir -p /etc/systemd/system/load-systemko.service.d
  cat > /etc/systemd/system/load-systemko.service.d/headless.conf <<EOF
[Service]
ExecStart=
ExecStart=busybox sh /etc/init.d/S00kmod start headless
EOF
fi

apt install --allow-downgrades -y -f /tmp/install/*.deb


# change device tree
echo "===== ln -s dtb files ====="
file_prefix="/usr/lib/linux-image-*"

file_path=$(ls -d $file_prefix)

if [ -e "$file_path" ]; then
  echo "File found: $file_path"
  lib_dir=$file_path
else
  echo "File not found: $file_path"
fi

kernel_image=${lib_dir##*/}

# set default dtb file, please verify your board version
mkdir -p /boot/fdt/${kernel_image}

if [ -e ${lib_dir}/${CHIP_VENDOR} ]; then
  mkdir -p /boot/fdt/${kernel_image}/${CHIP_VENDOR}
  cp ${lib_dir}/${CHIP_VENDOR}/*.dtb /boot/fdt/${kernel_image}/${CHIP_VENDOR}/
elif [ "${CHIP_VENDOR}" = "cvitek" ]; then
  cp ${lib_dir}/cv*.dtb /boot/fdt/${kernel_image}/
  cp ${lib_dir}/sg*.dtb /boot/fdt/${kernel_image}/
else
  cp ${lib_dir}/*.dtb /boot/fdt/${kernel_image}/
fi

cat /boot/extlinux/extlinux.conf

#doing this dance, as in the chroot, / and /boot are same filesystem, so u-boot-update doesn't setup correctly
if grep -q '^U_BOOT_FDT_DIR' /etc/default/u-boot ; then
  sed -i -e "s|U_BOOT_FDT_DIR=\".*\"|U_BOOT_FDT_DIR=\"/usr/lib/linux-image-\"|" /etc/default/u-boot
else
  echo "U_BOOT_FDT_DIR=\"/usr/lib/linux-image-\"" >> /etc/default/u-boot
fi
u-boot-update
if [ "$STORAGETYPE" = "sd" ]; then
  sed -i -e 's|fdtdir /usr/lib/|fdtdir /fdt/|' /boot/extlinux/extlinux.conf
  sed -i -e 's|linux /boot/|linux /|' /boot/extlinux/extlinux.conf
  sed -i -e "s|U_BOOT_FDT_DIR=\".*\"|U_BOOT_FDT_DIR=\"/fdt/linux-image-\"|" /etc/default/u-boot
else 
  sed -i -e 's|fdtdir /usr/lib/|fdtdir /boot/fdt/|' /boot/extlinux/extlinux.conf
fi

cat /boot/extlinux/extlinux.conf

echo ${BOARD}-${VARIANT}_${STORAGETYPE}-${GITREF}.img > /boot/ver

# Set hostname
cat /tmp/install/hostname > /etc/hostname

# 
cat >> /etc/hosts << EOF
127.0.0.1      ${HOSTNAME} 
EOF

[ ! -e /usr/bin/run-parts ] || sed -i 's|(run-parts |(/usr/bin/run-parts |g' /etc/profile

# 
# Enable system services
#
systemctl enable finalize-image.service

# Update source list 

rm -rf /etc/apt/sources.list.d/multistrap-debian.list

#apt-key add /tmp/install/public-key.asc
# gpg --dearmor /tmp/install/public-key.asc # official don't have licheea53nano-e
# cp /tmp/install/public-key.asc.gpg /etc/apt/trusted.gpg.d/scpcom-packages.gpg # official don't have licheea53nano-e

cat > /etc/apt/sources.list < /tmp/install/deb_sources

mkdir -p /etc/apt/sources.list.d

# cat > /etc/apt/sources.list.d/scpcom-packages.list < /tmp/install/deb_user_sources # official don't have licheea53nano-e

cat >> /etc/systemd/journald.conf <<EOJ
RuntimeMaxUse=16M
RuntimeMaxFileSize=2M
EOJ


#
# Clean apt cache on the system
#
apt-get clean


rm -rf /var/cache/*
find /var/lib/apt/lists -type f -not -name '*.gpg' -print0 | xargs -0 rm -f
find /var/log -type f -print0 | xargs -0 truncate --size=0
