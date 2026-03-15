# BQ268 mainline kernel build recipes (6.19, ARM32)
# Run `just` to list available recipes, `just <recipe>` to run one.

toolchain := "arm-linux-gnueabihf-"
out := "out"
buildbox := "debian"
mkbootimg := "tools/mkbootimg/mkbootimg.py"
defconfig := "msm8916_defconfig"
dtb_name := "qcom-msm8909-udotech-bq268"
panel_fw := "udotech,bq268-st7735s-panel.bin"
root := "/dev/mmcblk0p36"
cmdline := "root=" + root + " rootfstype=ext4 rootwait rw fw_devlink=permissive console=tty0 panic=0 fbcon=rotate:1 consoleblank=0"

# kernel make command
kmake := "make ARCH=arm CROSS_COMPILE=" + toolchain + " O=" + out

# list recipes
default:
    @just --list

# configure kernel from defconfig
defconfig:
    mkdir -p {{out}}
    {{kmake}} {{defconfig}}

# open menuconfig
menuconfig: defconfig
    {{kmake}} menuconfig

# generate ST7735S panel firmware (must run before build for CONFIG_EXTRA_FIRMWARE)
panel-fw:
    mkdir -p {{out}}/firmware
    python3 scripts/gen-panel-fw.py {{out}}/firmware/{{panel_fw}}

# build kernel zImage and device tree blobs
build: panel-fw defconfig
    {{kmake}} -j$(nproc) zImage dtbs 2>&1 | tee {{out}}/build.log
    cp {{out}}/arch/arm/boot/zImage {{out}}/zImage
    cp {{out}}/arch/arm/boot/dts/qcom/{{dtb_name}}.dtb {{out}}/{{dtb_name}}.dtb
    @ls -lh {{out}}/zImage {{out}}/{{dtb_name}}.dtb

# assemble boot.img from existing build artifacts (skip rebuild)
bootimg-assemble:
    cat {{out}}/zImage {{out}}/{{dtb_name}}.dtb > {{out}}/zImage-dtb
    python3 {{mkbootimg}} {{out}}/zImage-dtb /dev/null /dev/null {{out}}/boot.img "{{cmdline}}"
    @ls -lh {{out}}/boot.img

# full build: kernel + boot.img
bootimg: build bootimg-assemble

# build boot.img with static test-init in initramfs (no rootfs needed)
boot-test: build
    {{toolchain}}gcc -static -o {{out}}/test-init scripts/test-init.c
    rm -rf {{out}}/test-initramfs
    mkdir -p {{out}}/test-initramfs
    cp {{out}}/test-init {{out}}/test-initramfs/init
    chmod 755 {{out}}/test-initramfs/init
    cd {{out}}/test-initramfs && echo init | cpio -o -H newc 2>/dev/null | gzip > ../test-initramfs.gz
    cat {{out}}/zImage {{out}}/{{dtb_name}}.dtb > {{out}}/zImage-dtb
    python3 {{mkbootimg}} {{out}}/zImage-dtb {{out}}/test-initramfs.gz /dev/null {{out}}/boot.img "rdinit=/init fw_devlink=permissive console=tty0 panic=30 fbcon=rotate:1 consoleblank=0"
    @ls -lh {{out}}/boot.img

# sync build artifacts from buildbox
sync:
    rsync -av {{buildbox}}:~/bq268-kernel/{{out}}/boot.img {{buildbox}}:~/bq268-kernel/{{out}}/modules.tar.gz {{out}}/

# boot image via fastboot (temporary, does not persist)
fastboot:
    fastboot boot {{out}}/boot.img

# reboot device into bootloader, then boot image
fastboot-boot:
    adb reboot bootloader
    @echo "Waiting for fastboot..."
    fastboot wait-for-device
    fastboot boot {{out}}/boot.img

# flash boot image permanently
fastboot-flash:
    adb reboot bootloader
    @echo "Waiting for fastboot..."
    fastboot wait-for-device
    fastboot flash boot {{out}}/boot.img
    fastboot reboot

# extract WCNSS WiFi firmware from stock EDL dump
extract-wcnss-fw dump_dir="$HOME/bq268-edl/dump":
    scripts/extract-wcnss-fw.sh {{dump_dir}} {{out}}/firmware-rootfs

# build and package kernel modules into a tarball
modules: build
    rm -rf {{out}}/modules
    {{kmake}} INSTALL_MOD_PATH=modules modules_install
    tar czf {{out}}/modules.tar.gz -C {{out}}/modules .
    @ls -lh {{out}}/modules.tar.gz

# save defconfig after menuconfig changes
savedefconfig:
    {{kmake}} savedefconfig
    cp {{out}}/defconfig arch/arm/configs/{{defconfig}}

# clean build output
clean:
    rm -rf {{out}}
