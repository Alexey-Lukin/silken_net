# SPDX-License-Identifier: AGPL-3.0-or-later
# firmware/CMakeLists.txt — [FW.46] Reproducible ARM build for SilkenNet firmware.
#
# Owned-code foundation (docs/03_01 §12.4): cross-compiles the portable code we
# own — firmware/common/logmel.c under LOGMEL_USE_CMSIS against vendored
# CMSIS-DSP — and reports a real arm-none-eabi-size footprint. The HAL lane
# (SILKEN_WITH_HAL=ON, off by default) compiles both main.c against the vendored
# HAL and links the bench-carrier images; the node's own .elf waits for its board.
#
# ARM build (cross):
#   cmake -B build -S firmware \
#     --toolchain firmware/cmake/arm-none-eabi.cmake \
#     -DARM_TOOLCHAIN_PATH=<abs>/bin -DCMSISCORE=<abs>/CMSIS_6/CMSIS/Core
#   cmake --build build           # → `size` target prints the footprint
#
# Host FFT packing-parity (Phase 4, no board):
#   cmake -B build-host -S firmware -DSILKEN_HOST_PARITY=ON \
#     -DCMSISCORE=<abs>/CMSIS_6/CMSIS/Core -DHOST=ON
#   ctest --test-dir build-host

cmake_minimum_required(VERSION 3.16)
project(silken_firmware C ASM)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

set(SILKEN_EXTERN ${CMAKE_CURRENT_SOURCE_DIR}/extern)

# CMSIS-Core (cmsis_compiler.h etc.) — consumed by CMSIS-DSP. Overridable so CI
# / the dev box can point at the pinned submodule explicitly.
if(NOT DEFINED CMSISCORE)
  set(CMSISCORE ${SILKEN_EXTERN}/CMSIS_6/CMSIS/Core CACHE PATH "CMSIS-Core Include root")
endif()

# Vendored CMSIS-DSP (pinned submodule) — defines the CMSISDSP static lib and
# PUBLIC-exports its Include + ${CMSISCORE}/Include. HOST=ON selects the scalar
# path for the host parity build.
add_subdirectory(${SILKEN_EXTERN}/CMSIS-DSP ${CMAKE_BINARY_DIR}/cmsis-dsp EXCLUDE_FROM_ALL)

# --- Owned DSP front-end (the code we author) -----------------------------
add_library(silken_common STATIC common/logmel.c)
target_include_directories(silken_common PUBLIC common)
target_compile_definitions(silken_common PUBLIC LOGMEL_USE_CMSIS)
target_compile_options(silken_common PRIVATE -Wall -Wextra -Os)
target_link_libraries(silken_common PUBLIC CMSISDSP)

# --- [L1 QATT] Ed25519 batch-attestation (Monocypher, pinned submodule) ----
# Голос Королеви: software-Ed25519 для підпису CoAP-батчів (docs/05_02 ladder
# L1; pin-policy docs/03_01 §12.5). Окрема lib, щоб ARM-lane доводив
# крос-компіляцію і `size` бачив чесний footprint.
add_library(silken_attest STATIC
  ${SILKEN_EXTERN}/monocypher/src/monocypher.c
  ${SILKEN_EXTERN}/monocypher/src/optional/monocypher-ed25519.c)
target_include_directories(silken_attest PUBLIC
  ${SILKEN_EXTERN}/monocypher/src
  ${SILKEN_EXTERN}/monocypher/src/optional
  common)
target_compile_options(silken_attest PRIVATE -Wall -Wextra -Os)

if(CMAKE_CROSSCOMPILING)
  # Real ARM footprint of everything we own + the DSP lib it pulls in.
  # Honest owned-code footprint: silken_common is logmel.c (the DSP we author).
  # CMSIS-DSP links as-needed (gc-sections) so its true contribution is measured
  # at the final HAL link, not as the whole .a — see docs/03_01 §12.4.
  add_custom_target(size ALL
    COMMAND ${CMAKE_SIZE_TOOL} $<TARGET_FILE:silken_common> $<TARGET_FILE:silken_attest>
    DEPENDS silken_common silken_attest
    VERBATIM
    COMMENT "[FW.46] arm-none-eabi-size — owned DSP code + L1 attest lib (.text/.data/.bss)")

  # --- [FW.4] QEMU-M4 log-mel leg: golden-parity + stack high-water ---------
  # The same silken_common (LOGMEL_USE_CMSIS) on the real Cortex-M4 code path
  # (soft-float = the WLE5 ABI) under qemu-system-arm mps2-an386. Shares the
  # check core with the host ctest (sim/logmel_parity_core.h); wrapper script
  # firmware/scripts/qemu_logmel.sh, CI gate next to the FW.55 parity leg.
  add_executable(logmel_m4
    sim/qemu_m4/logmel_main.c
    sim/qemu_m4/startup.c
    sim/qemu_m4/syscalls.c)
  target_include_directories(logmel_m4 PRIVATE sim)
  target_link_libraries(logmel_m4 PRIVATE silken_common m)
  target_link_options(logmel_m4 PRIVATE
    "-T${CMAKE_CURRENT_SOURCE_DIR}/sim/qemu_m4/mps2_an386.ld"
    -nostartfiles "-Wl,--gc-sections")
  set_target_properties(logmel_m4 PROPERTIES
    SUFFIX ".elf"
    LINK_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/sim/qemu_m4/mps2_an386.ld")

  # [FW.46] HAL compile-lane — перший справжній компайл soldier/queen main.c
  # проти PINNED stm32wlxx-hal-driver + cmsis-device-wl + subghz-phy
  # (firmware/extern/). Це ще НЕ повний .elf: тіла MX_*-init згенерує .ioc на
  # board-freeze (👤, wrapper-TU у hal_glue/ докладають порожні заглушки в той
  # самий TU) — але всі виклики/типи/HAL-API обох main.c верифікуються
  # компілятором у CI. Уже зловив: __HAL_RCC_CRYP_* (F4-стиль) ≠ WL
  # __HAL_RCC_AES_*. [Шлях A] radio.h тепер СПРАВЖНІЙ Semtech-header із
  # stm32-mw-subghz-phy @v1.5.0 (owned-стаб hal_glue/radio.h видалено);
  # radio.c/radio_driver.c НЕ компілюються (потребують radio_conf.h — .ioc) — крім образу з радіо
  # soldier_lora_e5_radio нижче (⚖️ 2026-11-29: власний radio_conf.h для mini).
  # Повний link (startup/ld/radio middleware .c) — HAL-фаза. docs/03_01 §12.4.
  option(SILKEN_WITH_HAL "HAL compile-lane: soldier/queen main.c vs vendored WL HAL" OFF)
  if(SILKEN_WITH_HAL)
    message(STATUS "[FW.46] SILKEN_WITH_HAL=ON — HAL compile-lane (docs/03_01 §12.4)")
    if(NOT DEFINED SILKEN_MRUBY_ARM_INC)
      # build-generated include (mruby/presym/…) — народжується ARM-збіркою mruby
      set(SILKEN_MRUBY_ARM_INC ${SILKEN_EXTERN}/mruby/build/arm-none-eabi/include
          CACHE PATH "mruby ARM build include dir")
    endif()
    add_library(hal_check OBJECT
      hal_glue/soldier_hal_check.c
      hal_glue/queen_hal_check.c)
    target_include_directories(hal_check PRIVATE
      hal_glue common
      ${SILKEN_EXTERN}/subghz-phy/radio_driver
      ${SILKEN_EXTERN}/cmsis-device-wl/Include
      ${SILKEN_EXTERN}/stm32wlxx-hal-driver/Inc
      ${CMSISCORE}/Include
      ${SILKEN_EXTERN}/mruby/include
      ${SILKEN_MRUBY_ARM_INC}
      ${SILKEN_EXTERN}/monocypher/src
      ${SILKEN_EXTERN}/monocypher/src/optional)
    # MRB_*-defines — дзеркало SILKEN_MIN_GEMS (One-Home: firmware/mruby/build_config.rb)
    target_compile_definitions(hal_check PRIVATE
      STM32WLE5xx USE_HAL_DRIVER
      MRB_NO_STDIO MRB_CONSTRAINED_BASELINE_PROFILE MRB_NO_BOXING)
    target_compile_options(hal_check PRIVATE -Wall -Wextra -Os)

    # Гейтований варіант: ті самі два TU з увімкненими гейтами — щоб код, який чекає
    # свого фліпу, бачив справжній WL-HAL уже зараз. Без цього лейна пережив рев'ю
    # неіснуючий у WL HAL_CRYPEx_AESCCM_Encrypt (FW.2, знахідка 2026-07-03). Окремий
    # таргет, щоб [FW.26] RAM-гейт міряв обидва образи нарізно: бойовий і з гейтами.
    # + ARCH34_HELIUM_ENABLED=1: Queen KV-mount/Bind_Nvm-обв'язка (гейтована
    # гілка ARCH.34, HAL_FLASH_*) бачить WL-HAL цією ж лінзою.
    # + ARCH35_RING_ENABLED=1: гейтована ARCH.35 flash-ring-обв'язка (#if-блоки
    # main.c, W25Q32 SPI) разом із драйвером flash_ring.c теж крос-компілюється цією лінзою — інакше дрейф
    # flash_ring.h API від stale call-sites = compile-fail лише при фліпі на bench
    # (queen_hal_check.c #include'ить main.c цілком; OBJECT-lib = compile-only).
    # + SEC21_MPU_ENABLED=1: гейтований Silken_Mpu_Apply (MPU->RBAR/RASR/CTRL,
    # CMSIS core) компілюється обабіч; реальний MemManage-trap — bench.
    # + ARCH26_CAD_ENABLED=1: гейтована CAD-гілка Солдата (ARCH.26 L3 —
    # StartCad-нюх, SetTxConfig extended-preamble, OnCadDone-реєстрація)
    # компілюється проти справжнього Semtech radio.h. Стеля: link-бомбу НЕ
    # ловить (OBJECT-lib compile-only) — справжній link-guard = FW.46 full-.elf.
    # + ARCH26_TDMA · FW17_RATCHET · FW20_MESH_RELAY ·
    # FW20_Q2_CMD_RELAY =1: ці гейти доти були ГОЛИМИ `#define` (-D їх не
    # перемикав — `firmware`-скіл гоча #13(а)), тож їхні ON-гілки не бачили
    # компілятора жодного разу, зокрема ротація FW.17 обабіч. Зонд `#error` у
    # гілці FW.17 (Солдат) і FW.20-Q2 (Королева), 2026-09-27: стріляє тут, мовчить
    # у hal_check.
    # + FW54_STANDBY_ENABLED=1: гейтований шлях сну Standby (⚖️ 2026-10-05) — ops-шов
    # standby_wake.h, HAL_PWR_EnterSTANDBYMode / HAL_PWREx_DisableSRAMRetention / PWR_FLAG_SB —
    # проти справжнього WL-HAL: імена SRAM2-функцій у WL інші, ніж у L4, і саме цей клас («API не
    # існує у WL») ловить лише компілятор.
    # Гейтований набір — ОДИН список для двох споживачів: hal_check_gated (компілює, тут) і
    # soldier_lora_e5_gated (лінкує, нижче), тож розійтись вони не можуть.
    set(SILKEN_GATED_DEFS
      ARCH34_HELIUM_ENABLED=1
      ARCH35_RING_ENABLED=1
      SEC21_MPU_ENABLED=1
      ARCH26_CAD_ENABLED=1
      ARCH26_TDMA_ENABLED=1
      FW17_RATCHET_ENABLED=1
      FW20_MESH_RELAY_ENABLED=1
      FW20_Q2_CMD_RELAY_ENABLED=1
      FW54_STANDBY_ENABLED=1)
    add_library(hal_check_gated OBJECT
      hal_glue/soldier_hal_check.c
      hal_glue/queen_hal_check.c
      common/flash_ring.c)
    target_include_directories(hal_check_gated PRIVATE
      hal_glue common
      ${SILKEN_EXTERN}/subghz-phy/radio_driver
      ${SILKEN_EXTERN}/cmsis-device-wl/Include
      ${SILKEN_EXTERN}/stm32wlxx-hal-driver/Inc
      ${CMSISCORE}/Include
      ${SILKEN_EXTERN}/mruby/include
      ${SILKEN_MRUBY_ARM_INC}
      ${SILKEN_EXTERN}/monocypher/src
      ${SILKEN_EXTERN}/monocypher/src/optional)
    target_compile_definitions(hal_check_gated PRIVATE
      STM32WLE5xx USE_HAL_DRIVER
      MRB_NO_STDIO MRB_CONSTRAINED_BASELINE_PROFILE MRB_NO_BOXING
      ${SILKEN_GATED_DEFS})
    target_compile_options(hal_check_gated PRIVATE -Wall -Wextra -Os)

    # [ARCH.34] LoRaMac-node compile-lane: vendored MAC (EU868/ClassA профіль
    # queen/lorawan_glue/lorawan_conf.h) + owned glue + adapter крос-компілюються
    # проти ARM/WL-HAL. Link-фаза (radio.c + startup) = board-freeze; host-smoke
    # цієї ж збірки — firmware/test helium_mac_smoke (справжній JoinRequest на
    # стаб-радіо). Submodule = НАШ форк v2.6.2-silken.1 (SF11/12 symbol-time
    # UB-фікс RegionCommonComputeSymbolTimeLoRa; upstream-PR — 00_07 ARCH.34).
    # ДЗЕРКАЛО: цей TU-список = LORAWAN_SRCS у firmware/test/Makefile —
    # міняєш тут → синкни там (інакше host-smoke ≠ ARM-lane).
    set(LORAWAN_MW ${SILKEN_EXTERN}/stm32-mw-lorawan)
    add_library(lorawan_mac_check OBJECT
      ${LORAWAN_MW}/Mac/LoRaMac.c
      ${LORAWAN_MW}/Mac/LoRaMacAdr.c
      ${LORAWAN_MW}/Mac/LoRaMacClassB.c
      ${LORAWAN_MW}/Mac/LoRaMacCommands.c
      ${LORAWAN_MW}/Mac/LoRaMacConfirmQueue.c
      ${LORAWAN_MW}/Mac/LoRaMacCrypto.c
      ${LORAWAN_MW}/Mac/LoRaMacParser.c
      ${LORAWAN_MW}/Mac/LoRaMacSerializer.c
      ${LORAWAN_MW}/Mac/Region/Region.c
      ${LORAWAN_MW}/Mac/Region/RegionCommon.c
      ${LORAWAN_MW}/Mac/Region/RegionEU868.c
      ${LORAWAN_MW}/Crypto/soft-se.c
      ${LORAWAN_MW}/Crypto/cmac.c
      ${LORAWAN_MW}/Crypto/lorawan_aes.c
      ${LORAWAN_MW}/LmHandler/LmHandler.c
      ${LORAWAN_MW}/LmHandler/NvmDataMgmt.c
      ${LORAWAN_MW}/LmHandler/Packages/LmhpCompliance.c
      ${LORAWAN_MW}/LmHandler/Packages/LmhpPackagesRegistration.c
      ${LORAWAN_MW}/Utilities/utilities.c
      queen/lorawan_glue/soft_timer.c
      queen/lorawan_glue/systime.c
      queen/lorawan_glue/lora_info.c
      queen/lorawan_glue/helium_mac.c
      common/flash_kv.c)
    target_include_directories(lorawan_mac_check PRIVATE
      queen/lorawan_glue queen common hal_glue
      ${LORAWAN_MW}/Mac ${LORAWAN_MW}/Mac/Region ${LORAWAN_MW}/Crypto
      ${LORAWAN_MW}/LmHandler ${LORAWAN_MW}/LmHandler/Packages
      ${LORAWAN_MW}/Utilities
      ${SILKEN_EXTERN}/subghz-phy/radio_driver
      ${SILKEN_EXTERN}/cmsis-device-wl/Include
      ${SILKEN_EXTERN}/stm32wlxx-hal-driver/Inc
      ${CMSISCORE}/Include)
    target_compile_definitions(lorawan_mac_check PRIVATE
      STM32WLE5xx USE_HAL_DRIVER)
    target_compile_options(lorawan_mac_check PRIVATE -Wall -Wextra -Os
      -Wno-unused-parameter)

    # [FW.46 ⚖️ делеговано 2026-10-06] Образ Солдата для bench-carrier LoRa-E5 mini
    # (STM32WLE5JC) — ПЕРШИЙ ЛІНКОВАНИЙ .elf: OBJECT-лейни вище компілюють, але не
    # лінкують, тож посилання без дефініції (клас link-бомби ARCH.26) бачить лише цей
    # таргет. Рукописна плата hal_glue/boards/lora_e5/ (тіла MX_* і MSP, заглушка
    # радіо, newlib _sbrk) + вендорний startup і system + модулі WL-HAL, яких торкається
    # цикл. Образів сім — спільне в foreach нижче, різниця — набір дефайнів після нього. Межі зрізу (MSI без LSE, RTC на LSI — крім образу з кварцом, WUT — лише в образах циклу логера, радіо-заглушка) —
    # шапка soldier_lora_e5.c і docs/03_01 §12.4. ⚠️ Локально на darwin-тулчейні лінк
    # просить libssp (скіл firmware #7 (4)); CI-тулчейн її має.
    if(NOT DEFINED SILKEN_MRUBY_ARM_LIB)
      set(SILKEN_MRUBY_ARM_LIB ${SILKEN_EXTERN}/mruby/build/arm-none-eabi/lib/libmruby.a
          CACHE FILEPATH "mruby ARM library (newlib-nano, як QEMU-нога FW.55)")
    endif()
    set(WL_HAL_SRC ${SILKEN_EXTERN}/stm32wlxx-hal-driver/Src)
    set(LORA_E5_DIR ${CMAKE_CURRENT_SOURCE_DIR}/hal_glue/boards/lora_e5)
    set(SOLDIER_LORA_E5_SRC
      ${LORA_E5_DIR}/soldier_lora_e5.c
      common/flash_kv.c          # база Flash-KV — її тримає анти-відкат SEC.20 (гоча firmware #18)
      common/flash_ota.c         # Flash_Write_Contract — запис контракту OTA (FW.52-г)
      ${SILKEN_EXTERN}/cmsis-device-wl/Source/Templates/gcc/startup_stm32wle5xx.s
      ${SILKEN_EXTERN}/cmsis-device-wl/Source/Templates/system_stm32wlxx.c
      ${WL_HAL_SRC}/stm32wlxx_hal.c
      ${WL_HAL_SRC}/stm32wlxx_hal_cortex.c
      ${WL_HAL_SRC}/stm32wlxx_hal_rcc.c
      ${WL_HAL_SRC}/stm32wlxx_hal_rcc_ex.c
      ${WL_HAL_SRC}/stm32wlxx_hal_pwr.c
      ${WL_HAL_SRC}/stm32wlxx_hal_pwr_ex.c
      ${WL_HAL_SRC}/stm32wlxx_hal_adc.c
      ${WL_HAL_SRC}/stm32wlxx_hal_adc_ex.c
      ${WL_HAL_SRC}/stm32wlxx_hal_cryp.c
      ${WL_HAL_SRC}/stm32wlxx_hal_cryp_ex.c
      ${WL_HAL_SRC}/stm32wlxx_hal_rng.c
      ${WL_HAL_SRC}/stm32wlxx_hal_iwdg.c
      ${WL_HAL_SRC}/stm32wlxx_hal_rtc.c
      ${WL_HAL_SRC}/stm32wlxx_hal_rtc_ex.c
      ${WL_HAL_SRC}/stm32wlxx_hal_flash.c
      ${WL_HAL_SRC}/stm32wlxx_hal_flash_ex.c
      ${WL_HAL_SRC}/stm32wlxx_hal_dma.c
      # I2C — шина BME280 (HW.32; лінкують усі образи); GPIO — ключ BME280, піни консолі й датчика дендрометра логера
      ${WL_HAL_SRC}/stm32wlxx_hal_i2c.c
      ${WL_HAL_SRC}/stm32wlxx_hal_i2c_ex.c
      ${WL_HAL_SRC}/stm32wlxx_hal_gpio.c
      # FW.70: консоль логера П3 — USART2 у вікні на старті (образ логера і його гейтований близнюк)
      ${WL_HAL_SRC}/stm32wlxx_hal_uart.c
      ${WL_HAL_SRC}/stm32wlxx_hal_uart_ex.c)
    # [FW.70 ⚖️ founder 2026-11-26 «Розділити образи»] Образи з одного SOLDIER_LORA_E5_SRC,
    # різниця — лише набір дефайнів після циклу:
    #  · soldier_lora_e5 — логер пілота П3 (журнал 104-121, консоль), той, що їде на дерево: бенч-
    #    POST-ів у ньому немає, бо запас FLASH під журналом був мізерний (636 Б на CI до розділу), а
    #    міряти його треба тулчейном CI (docs/03_01 §12.4);
    #  · soldier_lora_e5_selftest — образ-самотест RUNBOOK 2.1 · 2.2 · 2.2б: POST CCM/sym і BME280, без логера;
    #  · soldier_lora_e5_gated — логер із набором SILKEN_GATED_DEFS: hal_check_gated гейтовані гілки
    #    лише КОМПІЛЮЄ, а посилання без дефініції (ARCH.26) бачить тільки лінк, тож кожна гілка, яку
    #    відкриє фліп (Standby, MPU, CAD/TDMA, ratchet, естафета маяка), лінкується вже сьогодні. Доказ
    #    лінку, не образ для прошивки: радіо — та сама заглушка. Пару «POST + гейти» не лінкує ніхто —
    #    свідомо: гейтованих гілок POST не має.
    #  · soldier_lora_e5_radio — четвертий (⚖️ 2026-11-29): образ дня першого кадру (RUNBOOK 2.1a), справжній SubGHz-
    #    драйвер — блок після циклу. ⛔ Лише на плату «2 — друга».
    #  · soldier_lora_e5_cycle — пʼятий (⚖️ 2026-12-23 «Писати за гейтом»): логер із власним циклом на
    #    таймері пробудження (FW70_LOGGER_CYCLE_ENABLED). Доказ лінку, доки стенд не доведе
    #    пробудження: після вікна консолі він назад не повертається — на стенд KTR його не шити.
    #  · soldier_lora_e5_cycle_lse — шостий (FW.49): той самий цикл, а RTC — від кварцу модуля, із відступом на LSI
    #    (FW70_LOGGER_LSE_ENABLED, common/rtc_source.h). Доказ лінку; котрий із двох поїде на дерево, скаже стенд.
    #  · soldier_lora_e5_torn — сьомий: стенд обривів запису Flash (common/torn_bench.h), RUNBOOK §6, крок (6). ⛔ Не на
    #    плату дерева: затирає журнал і Flash-KV і зношує їхні сторінки.
    # Лінкер-карта одна на всі сім (FLASH 208 КБ під журналом), тож переповнення будь-якого валить лінк.
    # [FW.70] Термометр BME280 на дереві: дефайни понад типові, однакові для всіх семи; порожньо — образи типові.
    # Котрі й коли — firmware/scripts/bench/RUNBOOK.md §6, «Встановлення».
    set(SILKEN_BME280_DEFS "" CACHE STRING "BME280 на mini: BME280_I2C_ADDR_7BIT · BME280_ALWAYS_ON · BME280_SETTLE_MS")
    foreach(_img soldier_lora_e5 soldier_lora_e5_selftest soldier_lora_e5_gated soldier_lora_e5_radio soldier_lora_e5_cycle soldier_lora_e5_cycle_lse soldier_lora_e5_torn)
      add_executable(${_img} ${SOLDIER_LORA_E5_SRC})
      target_include_directories(${_img} PRIVATE
        hal_glue common
        ${SILKEN_EXTERN}/subghz-phy/radio_driver
        ${SILKEN_EXTERN}/cmsis-device-wl/Include
        ${SILKEN_EXTERN}/stm32wlxx-hal-driver/Inc
        ${CMSISCORE}/Include
        ${SILKEN_EXTERN}/mruby/include
        ${SILKEN_MRUBY_ARM_INC}
        ${SILKEN_EXTERN}/monocypher/src
        ${SILKEN_EXTERN}/monocypher/src/optional)
      target_compile_definitions(${_img} PRIVATE
        STM32WLE5xx USE_HAL_DRIVER
        MRB_NO_STDIO MRB_CONSTRAINED_BASELINE_PROFILE MRB_NO_BOXING
        ${SILKEN_BME280_DEFS})
      target_compile_options(${_img} PRIVATE -Os
        $<$<COMPILE_LANGUAGE:C>:-Wall -Wextra>)
      target_link_libraries(${_img} PRIVATE silken_attest ${SILKEN_MRUBY_ARM_LIB} m)
      target_link_options(${_img} PRIVATE
        "-T${LORA_E5_DIR}/stm32wle5jc_soldier.ld"
        --specs=nano.specs --specs=nosys.specs
        "-Wl,-Map=$<TARGET_FILE_DIR:${_img}>/${_img}.map"
        -Wl,--print-memory-usage)
      set_target_properties(${_img} PROPERTIES
        SUFFIX ".elf"
        LINK_DEPENDS "${LORA_E5_DIR}/stm32wle5jc_soldier.ld")
    endforeach()
    # Логер — носій П3 (журнал 104-121, консоль; MPU-розкладка логера — коли MPU увімкнено).
    target_compile_definitions(soldier_lora_e5 PRIVATE FW70_LOGGER_ENABLED=1)
    target_compile_definitions(soldier_lora_e5_selftest PRIVATE CCM_SELFTEST BME280_SELFTEST)
    target_compile_definitions(soldier_lora_e5_gated PRIVATE FW70_LOGGER_ENABLED=1 ${SILKEN_GATED_DEFS})
    target_compile_definitions(soldier_lora_e5_cycle PRIVATE FW70_LOGGER_ENABLED=1 FW70_LOGGER_CYCLE_ENABLED=1)
    target_compile_definitions(soldier_lora_e5_cycle_lse PRIVATE FW70_LOGGER_ENABLED=1 FW70_LOGGER_CYCLE_ENABLED=1 FW70_LOGGER_LSE_ENABLED=1)
    target_compile_definitions(soldier_lora_e5_torn PRIVATE FW70_LOGGER_ENABLED=1 FW70_TORN_BENCH_ENABLED=1)
    # [FW.70 ⚖️ founder 2026-11-29] soldier_lora_e5_radio — образ дня першого кадру (RUNBOOK 2.1a): СПРАВЖНІЙ
    # SubGHz-драйвер замість заглушки, без логера й POST-ів. Маяка в
    # той день немає, тож hello замість телеметрії (grace холодного старту) вимкнено: кожен RST дає кадр CCM, а за ним
    # зойк 0x56. ⛔ Лише на плату «2 — друга»: факти модуля звірені лише за столом, тож пастку radio_conf.h знімають
    # тільки на час збірки дня, а без ключа кластера образ радіо не будить (MX_SUBGHZ_Init). Мʼякий таймер і
    # no-op лог — owned-шими Королеви (queen/lorawan_glue), яких вимагає той самий драйвер.
    target_sources(soldier_lora_e5_radio PRIVATE
      ${SILKEN_EXTERN}/subghz-phy/radio_driver/radio.c
      ${SILKEN_EXTERN}/subghz-phy/radio_driver/radio_driver.c
      ${SILKEN_EXTERN}/subghz-phy/radio_driver/radio_fw.c
      queen/lorawan_glue/soft_timer.c
      ${WL_HAL_SRC}/stm32wlxx_hal_subghz.c)
    target_include_directories(soldier_lora_e5_radio PRIVATE ${LORA_E5_DIR}/radio queen/lorawan_glue)
    target_compile_definitions(soldier_lora_e5_radio PRIVATE SILKEN_REAL_RADIO=1 TIME_SYNC_COLD_BOOT_GRACE_WAKEUPS=0u)
    set_source_files_properties(
      ${SILKEN_EXTERN}/subghz-phy/radio_driver/radio.c
      ${SILKEN_EXTERN}/subghz-phy/radio_driver/radio_driver.c
      ${SILKEN_EXTERN}/subghz-phy/radio_driver/radio_fw.c
      PROPERTIES COMPILE_OPTIONS "-w")
    # Вендорні TU (HAL, startup, system) — не наш код: їхні попередження не чистимо.
    set_source_files_properties(
      ${SILKEN_EXTERN}/cmsis-device-wl/Source/Templates/system_stm32wlxx.c
      PROPERTIES COMPILE_OPTIONS "-w")
    file(GLOB _wl_hal_used ${WL_HAL_SRC}/stm32wlxx_hal*.c)
    set_source_files_properties(${_wl_hal_used} PROPERTIES COMPILE_OPTIONS "-w")
  endif()
else()
  # Host build: FFT packing-parity harness (Phase 4) — proves the CMSIS RFFT
  # output unpacking in logmel.c matches the golden vectors, on the host, with
  # no board. Float32-vs-double numerics absorbed by the harness tolerance.
  option(SILKEN_HOST_PARITY "Build the host CMSIS log-mel packing-parity test" OFF)
  if(SILKEN_HOST_PARITY)
    enable_testing()
    add_executable(test_logmel_cmsis test/test_logmel_cmsis.c)
    target_include_directories(test_logmel_cmsis PRIVATE sim)
    target_link_libraries(test_logmel_cmsis PRIVATE silken_common m)
    add_test(NAME logmel_cmsis_packing COMMAND test_logmel_cmsis)
  endif()
endif()
