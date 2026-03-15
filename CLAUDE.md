# BQ268 Mainline Linux — Claude Code Guidelines

## Project

Mainline Linux kernel (v6.19 base) for the UdoTech BQ268 walkie-talkie
(Qualcomm MSM8909 + PM8909 PMIC, 512 MB DDR, ST7735S SPI display).

- **Branch:** `bq268` on top of `v6.19`
- **Upstream:** https://github.com/adriaanm/bq268-linux
- **CAF reference kernel:** ~/bq268-caf_msm-3.18 (Qualcomm 3.18.140)
- **Bootloader (aboot/LK):** ~/bq268-aboot (custom fastboot commands)

## Workflow

- **Claude** drives code changes, builds, and commits
- **User** handles device flashing, testing, and reporting results
- Build automatically after making changes — don't ask first
- Use `just` recipes for all builds — never raw `make` commands
- Commit often with clear messages — small, logical commits
- After a task is done, update docs/ to reflect the current state
- Context is limited but the repo is forever — use `docs/` as your
  journal and work planner, use `scripts/` for automation
- Docs and scripts must be tracked in git alongside code

## Build

```sh
just build        # kernel + DTB
just bootimg      # kernel + boot.img
just boot-test    # minimal initramfs with embedded memtest
just fastboot     # boot via fastboot (temporary)
just modules      # build + package modules
```

Cross-compile: `arm-linux-gnueabihf-gcc`, output in `out/`.
Defconfig: `arch/arm/configs/msm8916_defconfig`.

## Key files

- `arch/arm/boot/dts/qcom/qcom-msm8909-udotech-bq268.dts` — board DTS
- `arch/arm/boot/dts/qcom/qcom-msm8909.dtsi` — SoC DTSI (has our ICC/VDDMX additions)
- `drivers/interconnect/qcom/msm8909.c` — ICC driver (BKE bypass, BIMC vote)
- `drivers/firmware/qcom/qcom_scm.c` — SMP fix (SMCCC MC boot address)
- `justfile` — all build/flash recipes
- `scripts/` — panel firmware, memtest, kernel state dump, WCNSS extraction

## Documentation

Use `docs/` as the project journal and work planner:

- `docs/memory-stability.md` — ongoing investigation into PMIC hard-resets
  during sustained page allocation (experiments E01-E31, not yet resolved)
- `docs/bimc-register-analysis.md` — bootloader register dump decode,
  BKE/QoS/clock/PMIC analysis
- `docs/plan-icc-bandwidth.md` — plan to port CAF bandwidth voting to mainline

When an investigation or task completes, rework the doc from a work log
into a guide/reference. Scripts and docs MUST be tracked in git alongside
code — they are the project's persistent memory across sessions.

## Known issues

### Memory stability (OPEN — top priority)
Silent PMIC hard-resets during sustained page allocation. Crashes at
~480 pages with rootfs, ~1888 with minimal initramfs. See
`docs/memory-stability.md` for full details and experiment log.

**Ruled out:** SMP, CMA, IOMMU, clock gating, BKE priority, DDR
bandwidth votes, VDDMX voltage, USB power, address ranges, SMP/SMCCC
init code.

**Key discovery:** Bandwidth RPM votes make things WORSE — the DDR
PLL is RPM-managed (SRC_SEL=2) and any kernel interaction destabilizes
it. The bootloader's DDR configuration must not be touched.

### Things that work
- SMP (4 cores via SMCCC MC boot address)
- USB gadget (ECM networking)
- eMMC (HS200 via SDHCI)
- SPI display (ST7735S via panel-mipi-dbi)
- CPUFreq (200-998 MHz via cpufreq-dt)
- GPIO keys + keypad matrix
- Ramoops (pstore crash logs)

## Device details

- **SoC:** MSM8909 (4x Cortex-A7, Adreno 304)
- **PMIC:** PM8909 (2 SMPS + 18 LDO)
- **RAM:** 512 MB DDR (BIMC at 800 MHz, RPM-managed PLL)
- **Storage:** 4 GB eMMC (partition 36 = rootfs)
- **Display:** 128x160 ST7735S on SPI
- **Boot:** Qualcomm aboot/LK → fastboot boot or flash
- **Root filesystem:** Alpine Linux (musl, OpenRC)

## Important constraints

- `fw_devlink=permissive` required on cmdline (probe ordering)
- DDR clock is entirely RPM-managed — do NOT send clock or bandwidth
  RPM votes (causes instability, see docs/memory-stability.md E30)
- BIMC QoS must stay in bypass mode (bootloader default) — do NOT
  enable BKE with zero priorities (see docs/bimc-register-analysis.md)
- OPPs above 998 MHz are disabled in board DTS (stability)
- WCNSS (WiFi) disabled pending firmware bringup
- `iommu.passthrough=1` prevents boot — SMMU is required
