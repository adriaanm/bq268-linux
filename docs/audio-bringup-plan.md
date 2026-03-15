# BQ268 Audio Bringup Plan (Mainline 6.x)

## Overview

The BQ268 uses the MSM8909's integrated "ultaudio" LPASS block and PM8909's
internal WCD codec (same silicon as PM8916). The CAF 3.18 kernel routes audio
through the Hexagon DSP (QDSP6), but mainline has direct LPASS CPU drivers
that bypass the DSP entirely — this is the approach used by all mainline
MSM8916 boards and is what we'll use here.

**Key insight**: MSM8909's ultaudio LPASS shares the same register layout and
base addresses as APQ8016/MSM8916. The existing `lpass-apq8016.c` driver
should work with minimal changes (just adding a compatible string).

## Hardware Summary

| Component | Detail |
|-----------|--------|
| LPASS registers | `0x07708000` (LPAIF), `0x0771c000` (digital codec) |
| I/O mux CSR | `0x07702000` (mic), `0x07702004` (spkr) |
| Analog codec | PM8909 SPMI `0xf000`/`0xf100` (same as PM8916) |
| PDM GPIOs | 59 (MCLK), 60 (SCK), 61 (WS), 62 (DIN0), 63 (DOUT), 64 |
| Speaker PA | GPIO 36 (external PA enable) |
| MCLK | 9.6 MHz |
| Mic routing | AMIC1=handset (Internal1), AMIC2=headset (Internal2), AMIC3=secondary (Internal1) |
| Headset jack | None (MBHC disabled) |

## Implementation Steps

### Step 1: Add LPASS compatible to driver

**File**: `sound/soc/qcom/lpass-apq8016.c`

Add `"qcom,msm8909-lpass-cpu"` to the `of_device_id` table. The register
layout is identical to APQ8016 — same I2S port count, DMA channels, and
register strides. Both SoCs use the GCC ultaudio clock block.

If register differences surface during testing, create a separate
`lpass-msm8909.c` variant instead.

Also update the DT binding:
**File**: `Documentation/devicetree/bindings/sound/qcom,lpass-cpu.yaml`

### Step 2: Add audio nodes to MSM8909 base DTSI

**File**: `arch/arm/boot/dts/qcom/qcom-msm8909.dtsi`

Add three nodes inside `soc@0 { }`:

```dts
sound: sound@7702000 {
    status = "disabled";
    compatible = "qcom,apq8016-sbc-sndcard";
    reg = <0x07702000 0x4>, <0x07702004 0x4>;
    reg-names = "mic-iomux", "spkr-iomux";
};

lpass: audio-controller@7708000 {
    status = "disabled";
    compatible = "qcom,msm8909-lpass-cpu";
    reg = <0x07708000 0x10000>;
    reg-names = "lpass-lpaif";

    clocks = <&gcc GCC_ULTAUDIO_AHBFABRIC_IXFABRIC_CLK>,
             <&gcc GCC_ULTAUDIO_LPAIF_PRI_I2S_CLK>,
             <&gcc GCC_ULTAUDIO_LPAIF_PRI_I2S_CLK>,
             <&gcc GCC_ULTAUDIO_LPAIF_SEC_I2S_CLK>,
             <&gcc GCC_ULTAUDIO_LPAIF_AUX_I2S_CLK>,
             <&gcc GCC_ULTAUDIO_PCNOC_MPORT_CLK>,
             <&gcc GCC_ULTAUDIO_PCNOC_SWAY_CLK>;
    clock-names = "ahbix-clk",
                  "mi2s-bit-clk0", "mi2s-bit-clk1",
                  "mi2s-bit-clk2", "mi2s-bit-clk3",
                  "pcnoc-mport-clk", "pcnoc-sway-clk";

    interrupts = <GIC_SPI 160 IRQ_TYPE_LEVEL_HIGH>;
    interrupt-names = "lpass-irq-lpaif";

    #sound-dai-cells = <1>;
    #address-cells = <1>;
    #size-cells = <0>;
};

lpass_codec: audio-codec@771c000 {
    compatible = "qcom,msm8916-wcd-digital-codec";
    reg = <0x0771c000 0x400>;
    clocks = <&gcc GCC_ULTAUDIO_AHBFABRIC_IXFABRIC_CLK>,
             <&gcc GCC_CODEC_DIGCODEC_CLK>;
    clock-names = "ahbix-clk", "mclk";
    #sound-dai-cells = <1>;
    status = "disabled";
};
```

**Note**: The LPASS interrupt (SPI 160) needs verification on MSM8909. If audio
DMA doesn't work, this is the first thing to check — dump `/proc/interrupts`
and compare with the CAF kernel's interrupt assignments.

### Step 3: Add analog codec to PM8909 DTSI

**File**: `arch/arm/boot/dts/qcom/qcom-msm8909-pm8909.dtsi`

Inside the `pmic@1` node (SPMI slave 1), add:

```dts
pm8909_codec: audio-codec@f000 {
    compatible = "qcom,pm8916-wcd-analog-codec";
    reg = <0xf000>;
    interrupt-parent = <&spmi_bus>;
    interrupts = <0x1 0xf0 0x0 IRQ_TYPE_NONE>,
                 <0x1 0xf0 0x1 IRQ_TYPE_NONE>,
                 <0x1 0xf0 0x2 IRQ_TYPE_NONE>,
                 <0x1 0xf0 0x3 IRQ_TYPE_NONE>,
                 <0x1 0xf0 0x4 IRQ_TYPE_NONE>,
                 <0x1 0xf0 0x5 IRQ_TYPE_NONE>,
                 <0x1 0xf0 0x6 IRQ_TYPE_NONE>,
                 <0x1 0xf0 0x7 IRQ_TYPE_NONE>,
                 <0x1 0xf1 0x0 IRQ_TYPE_NONE>,
                 <0x1 0xf1 0x1 IRQ_TYPE_NONE>,
                 <0x1 0xf1 0x2 IRQ_TYPE_NONE>,
                 <0x1 0xf1 0x3 IRQ_TYPE_NONE>,
                 <0x1 0xf1 0x4 IRQ_TYPE_NONE>,
                 <0x1 0xf1 0x5 IRQ_TYPE_NONE>;
    interrupt-names = "cdc_spk_cnp_int",
                      "cdc_spk_clip_int",
                      "cdc_spk_ocp_int",
                      "mbhc_ins_rem_det1",
                      "mbhc_but_rel_det",
                      "mbhc_but_press_det",
                      "mbhc_ins_rem_det",
                      "mbhc_switch_int",
                      "cdc_ear_ocp_int",
                      "cdc_hphr_ocp_int",
                      "cdc_hphl_ocp_det",
                      "cdc_ear_cnp_int",
                      "cdc_hphr_cnp_int",
                      "cdc_hphl_cnp_int";
    vdd-cdc-io-supply = <&pm8909_l5>;
    vdd-cdc-tx-rx-cx-supply = <&pm8909_l5>;
    vdd-micbias-supply = <&pm8909_l13>;
    #sound-dai-cells = <1>;
    status = "disabled";
};
```

### Step 4: Add BQ268 board audio configuration

**File**: `arch/arm/boot/dts/qcom/qcom-msm8909-udotech-bq268.dts`

```dts
&lpass {
    status = "okay";
};

&lpass_codec {
    status = "okay";
};

&pm8909_codec {
    status = "okay";
};

&sound {
    status = "okay";
    model = "BQ268";

    pinctrl-0 = <&cdc_pdm_default>;
    pinctrl-1 = <&cdc_pdm_sleep>;
    pinctrl-names = "default", "sleep";

    audio-routing =
        "AMIC1", "MIC BIAS Internal1",
        "AMIC2", "MIC BIAS Internal2",
        "AMIC3", "MIC BIAS Internal1";

    primary-dai-link {
        link-name = "WCD";
        cpu {
            sound-dai = <&lpass MI2S_PRIMARY>;
        };
        codec {
            sound-dai = <&lpass_codec 0>, <&pm8909_codec 0>;
        };
    };

    tertiary-dai-link {
        link-name = "WCD-Capture";
        cpu {
            sound-dai = <&lpass MI2S_TERTIARY>;
        };
        codec {
            sound-dai = <&lpass_codec 1>, <&pm8909_codec 1>;
        };
    };
};
```

### Step 5: Add pinctrl for CDC PDM lines

**File**: `arch/arm/boot/dts/qcom/qcom-msm8909.dtsi` (in `&tlmm` node)

```dts
cdc_pdm_default: cdc-pdm-default-state {
    pins = "gpio59", "gpio60", "gpio61", "gpio62", "gpio63", "gpio64";
    function = "cdc_pdm0";
    drive-strength = <8>;
    bias-disable;
};

cdc_pdm_sleep: cdc-pdm-sleep-state {
    pins = "gpio59", "gpio60", "gpio61", "gpio62", "gpio63", "gpio64";
    function = "cdc_pdm0";
    drive-strength = <2>;
    bias-pull-down;
};
```

### Step 6: Speaker PA GPIO

The BQ268 has an external speaker PA controlled by GPIO 36. The mainline
`apq8016_sbc.c` machine driver handles speaker PA enable via the `spkr-iomux`
register, but GPIO 36 as an explicit PA enable may need additional handling.

Options:
- Use a `gpio-speaker-amp` simple-audio-amplifier node in DT
- Or wire it into the sound card's `audio-routing` with a DAPM widget

```dts
speaker_amp: audio-amplifier {
    compatible = "simple-audio-amplifier";
    enable-gpios = <&tlmm 36 GPIO_ACTIVE_HIGH>;
    sound-name-prefix = "Speaker Amp";
};

&sound {
    aux-devs = <&speaker_amp>;
    audio-routing =
        ...,
        "Speaker Amp INL", "HPH_L_EXT",  /* or appropriate codec output */
        "Speaker Amp INR", "HPH_R_EXT";
};
```

The exact codec output pin names need to be verified against the
`msm8916-wcd-analog.c` DAPM widget list.

### Step 7: Defconfig changes

```
CONFIG_SND_SOC_LPASS_APQ8016=y    # or =m (LPASS CPU variant)
CONFIG_SND_SOC_APQ8016_SBC=y      # machine/sound card driver
```

The WCD codec modules are already enabled:
```
CONFIG_SND_SOC_MSM8916_WCD_ANALOG=m   # already set
CONFIG_SND_SOC_MSM8916_WCD_DIGITAL=m  # already set
```

## Risks and Unknowns

1. **LPASS interrupt number**: SPI 160 is confirmed for MSM8916. MSM8909 may
   use a different interrupt. If DMA doesn't trigger, check the CAF kernel's
   `msm8909-irqs.dtsi` or probe with `/proc/interrupts`.

2. **Register compatibility**: While MSM8909 and APQ8016 share the ultaudio
   block, minor register field differences could exist. If the LPASS driver
   probes but audio is silent/corrupt, register dumps will be needed.

3. **Speaker PA routing**: The BQ268's external PA on GPIO 36 is not part of
   the standard APQ8016 audio path. May need the `simple-audio-amplifier`
   approach or a custom DAPM route.

4. **Codec output mapping**: Need to verify which WCD analog codec output
   (EAR, HPH_L, HPH_R, SPK) connects to the external PA on the BQ268 PCB.
   The CAF DTS uses "primary" external PA mode which typically means SPK_OUT.

5. **Clock tree**: MSM8909 GCC has the same ultaudio clock names but different
   clock IDs. The DT handles this correctly since we reference the MSM8909 GCC
   header, but the actual PLL/divider configuration in `gcc-msm8909.c` needs
   to produce the right rates (9.6 MHz MCLK, 1.536 MHz BCLK).

## Testing Strategy

1. **Probe test**: Enable LPASS + codec nodes, boot, check `dmesg` for
   probe success/failure of all three drivers.

2. **ALSA enumeration**: `aplay -l` should show the sound card with
   playback devices.

3. **Playback test**: `speaker-test -t sine -f 440` for a 440 Hz tone.

4. **Capture test**: `arecord -d 5 test.wav && aplay test.wav`.

## Reference Files

| Purpose | Mainline | CAF |
|---------|----------|-----|
| LPASS CPU driver | `sound/soc/qcom/lpass-apq8016.c` | N/A (uses QDSP6) |
| LPASS core | `sound/soc/qcom/lpass-cpu.c` | N/A |
| LPASS platform/DMA | `sound/soc/qcom/lpass-platform.c` | N/A |
| Machine driver | `sound/soc/qcom/apq8016_sbc.c` | `sound/soc/msm/msm8952.c` |
| Digital codec | `sound/soc/codecs/msm8916-wcd-digital.c` | `sound/soc/codecs/msm8x16-wcd.c` |
| Analog codec | `sound/soc/codecs/msm8916-wcd-analog.c` | `sound/soc/codecs/msm8x16-wcd.c` |
| MSM8916 DTS ref | `arch/arm64/boot/dts/qcom/msm8916.dtsi` | — |
| CAF sound card DTS | — | `arch/arm/boot/dts/qcom/msm8909-mtp.dtsi` |
| CAF BQ268 audio | — | `arch/arm/boot/dts/qcom/msm8909-bq268.dts` |
| CAF pinctrl | — | `arch/arm/boot/dts/qcom/msm8909-pinctrl.dtsi` |
| Pinctrl driver | `drivers/pinctrl/qcom/pinctrl-msm8909.c` | — |
| GCC clocks | `include/dt-bindings/clock/qcom,gcc-msm8909.h` | — |
