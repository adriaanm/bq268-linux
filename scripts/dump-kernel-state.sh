#!/bin/sh
# Dump kernel state for comparison between CAF 3.18 and mainline 6.x
# Run as root on the BQ268 device, redirect output to a file:
#   sh dump-kernel-state.sh > /tmp/dump-3.18.txt 2>&1
# Then pull: adb pull /tmp/dump-3.18.txt

set -e

section() {
    echo ""
    echo "========================================"
    echo "=== $1"
    echo "========================================"
}

dump_file() {
    if [ -e "$1" ]; then
        echo "--- $1 ---"
        cat "$1"
    else
        echo "--- $1 --- (not found)"
    fi
}

dump_dir_files() {
    if [ -d "$1" ]; then
        echo "--- $1 ---"
        for f in "$1"/*; do
            [ -f "$f" ] && echo "$f: $(cat "$f" 2>/dev/null || echo '[unreadable]')"
        done
    else
        echo "--- $1 --- (not found)"
    fi
}

echo "Kernel state dump: $(date)"
echo "Kernel: $(uname -r)"
echo "Cmdline: $(cat /proc/cmdline)"

section "MEMORY MAP"
dump_file /proc/iomem
dump_file /proc/meminfo
dump_file /proc/buddyinfo
dump_file /proc/pagetypeinfo
dump_file /proc/vmstat
dump_file /proc/zoneinfo

section "CLOCK TREE"
dump_file /sys/kernel/debug/clk/clk_summary

section "CLOCK DETAILS - BIMC/DDR related"
for clk in /sys/kernel/debug/clk/*bimc* /sys/kernel/debug/clk/*ddr* /sys/kernel/debug/clk/*mem*; do
    if [ -d "$clk" ]; then
        echo "--- $clk ---"
        for f in "$clk"/*; do
            [ -f "$f" ] && echo "  $(basename "$f"): $(cat "$f" 2>/dev/null || echo '[unreadable]')"
        done
    fi
done

section "ALL CLOCK ENABLE COUNTS"
if [ -f /sys/kernel/debug/clk/clk_summary ]; then
    # Header + all lines where enable count > 0
    head -2 /sys/kernel/debug/clk/clk_summary
    echo "--- clocks with enable_count > 0 ---"
    awk 'NR>2 && $2 > 0' /sys/kernel/debug/clk/clk_summary
fi

section "REGULATORS"
if [ -d /sys/kernel/debug/regulator ]; then
    for reg in /sys/kernel/debug/regulator/*/; do
        echo "--- $reg ---"
        for f in "$reg"*; do
            [ -f "$f" ] && echo "  $(basename "$f"): $(cat "$f" 2>/dev/null || echo '[unreadable]')"
        done
    done
elif [ -d /sys/class/regulator ]; then
    for reg in /sys/class/regulator/regulator.*/; do
        echo "--- $reg ---"
        for f in name state microvolts; do
            [ -f "$reg/$f" ] && echo "  $f: $(cat "$reg/$f" 2>/dev/null)"
        done
    done
fi

section "BUS BANDWIDTH / INTERCONNECT"
# CAF msm_bus
if [ -d /sys/kernel/debug/msm-bus-dbg ]; then
    echo "--- msm-bus-dbg ---"
    find /sys/kernel/debug/msm-bus-dbg -type f -exec sh -c 'echo "{}:"; cat "{}" 2>/dev/null; echo' \;
fi
# Also check for fabric info
for f in /sys/kernel/debug/msm_bus_*; do
    [ -e "$f" ] && dump_file "$f"
done
# Mainline ICC
if [ -d /sys/kernel/debug/interconnect ]; then
    echo "--- interconnect ---"
    find /sys/kernel/debug/interconnect -type f -exec sh -c 'echo "{}:"; cat "{}" 2>/dev/null; echo' \;
fi

section "POWER DOMAINS"
if [ -d /sys/kernel/debug/pm_genpd ]; then
    dump_file /sys/kernel/debug/pm_genpd/pm_genpd_summary
fi
# CAF RPM
if [ -d /sys/kernel/debug/rpm_stats ]; then
    dump_file /sys/kernel/debug/rpm_stats
fi
dump_file /sys/power/pm_genpd/pm_genpd_summary
for f in /sys/kernel/debug/rpm*; do
    [ -e "$f" ] && dump_file "$f"
done

section "IOMMU / SMMU"
if [ -d /sys/kernel/debug/iommu ]; then
    find /sys/kernel/debug/iommu -type f -exec sh -c 'echo "{}:"; cat "{}" 2>/dev/null; echo' \;
fi
dump_file /sys/kernel/iommu_groups

section "PLATFORM DRIVERS LOADED"
ls /sys/bus/platform/drivers/ 2>/dev/null | sort

section "LOADED MODULES"
dump_file /proc/modules

section "INTERRUPTS"
dump_file /proc/interrupts

section "DEVICE TREE (reserved-memory)"
if [ -d /proc/device-tree/reserved-memory ]; then
    echo "--- /proc/device-tree/reserved-memory ---"
    for node in /proc/device-tree/reserved-memory/*/; do
        name=$(basename "$node")
        echo "  $name:"
        for prop in reg compatible status no-map size; do
            if [ -f "$node/$prop" ]; then
                echo "    $prop: $(xxd -p "$node/$prop" 2>/dev/null || od -A x -t x1 "$node/$prop" 2>/dev/null)"
            fi
        done
    done
fi

section "DEVICE TREE (memory)"
if [ -d /proc/device-tree/memory ]; then
    for prop in /proc/device-tree/memory/*; do
        [ -f "$prop" ] && echo "$(basename "$prop"): $(xxd -p "$prop" 2>/dev/null || od -A x -t x1 "$prop" 2>/dev/null)"
    done
fi

section "DMESG"
dmesg

section "END"
echo "Dump complete: $(date)"
