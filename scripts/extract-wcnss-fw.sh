#!/bin/sh
# Extract WCNSS (WCN3620) WiFi firmware from BQ268 stock partition dumps.
#
# Input:  EDL dump directory containing modem.bin and persist.bin
# Output: Firmware files in rootfs layout under $OUT/lib/firmware/
#
# Usage: scripts/extract-wcnss-fw.sh ~/bq268-edl/dump out/firmware-rootfs
#
# The output directory can be copied directly into the rootfs:
#   cp -a out/firmware-rootfs/lib/firmware/* /path/to/rootfs/lib/firmware/

set -eu

DUMP_DIR="${1:?Usage: $0 <edl-dump-dir> [output-dir]}"
OUT_DIR="${2:-out/firmware-rootfs}"

for f in modem.bin persist.bin; do
    if [ ! -f "$DUMP_DIR/$f" ]; then
        echo "Error: $DUMP_DIR/$f not found" >&2
        exit 1
    fi
done

MODEM_MNT="$(mktemp -d)"
PERSIST_MNT="$(mktemp -d)"

cleanup() {
    sudo umount "$MODEM_MNT" 2>/dev/null || true
    sudo umount "$PERSIST_MNT" 2>/dev/null || true
    rmdir "$MODEM_MNT" "$PERSIST_MNT" 2>/dev/null || true
}
trap cleanup EXIT

echo "Mounting modem partition..."
sudo mount -o ro,loop "$DUMP_DIR/modem.bin" "$MODEM_MNT"

echo "Mounting persist partition..."
sudo mount -o ro,loop "$DUMP_DIR/persist.bin" "$PERSIST_MNT"

# WCNSS PIL firmware (remoteproc loads these)
mkdir -p "$OUT_DIR/lib/firmware"
echo "Extracting WCNSS PIL firmware..."
cp "$MODEM_MNT/image/wcnss.mdt" "$OUT_DIR/lib/firmware/"
for seg in "$MODEM_MNT"/image/wcnss.b*; do
    cp "$seg" "$OUT_DIR/lib/firmware/"
done

# WCNSS NV config (wcn36xx driver loads this)
mkdir -p "$OUT_DIR/lib/firmware/wlan/prima"
echo "Extracting WCNSS NV config..."
cp "$PERSIST_MNT/WCNSS_qcom_wlan_nv.bin" "$OUT_DIR/lib/firmware/wlan/prima/"

echo ""
echo "Extracted firmware:"
find "$OUT_DIR/lib/firmware" -type f | sort | sed "s|$OUT_DIR/||"
echo ""
echo "Copy to rootfs with:"
echo "  cp -a $OUT_DIR/lib/firmware/* /path/to/rootfs/lib/firmware/"
echo ""
echo "Also install regulatory.db on the rootfs:"
echo "  apk add wireless-regdb"
