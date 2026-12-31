# Віртуальна плата mini

Запускає **зібраний** образ Солдата (`soldier_lora_e5*.elf`, ті самі байти, що підуть у чип) на моделі
STM32WLE5: інтерпретатор Cortex-M4 і периферія, якої торкаються наші образи. Мета — знайти помилку
за столом, а не в день плати ([`00_07`](../../../docs/00_07_Action_Plan_Tracker.md) FW.70 · FW.46).

⛔ **Кремнію вона не атестує.** Периферію написано за RM0461 Rev 11, errata ES0506 Rev 5, DS13105 і
вендорним HAL, тож вона знає лише те, що в них прочитано ([`00_03 §3.5`](../../../docs/00_03_TRL_Matrix_HIL_and_Beyond.md),
принцип (1)). Червоне — привід відкрити довідник; зелене не скасовує жодного кроку
[RUNBOOK](../../../firmware/scripts/bench/RUNBOOK.md).

## From a clean clone

Everything below starts from built images. To build them you need the Arm GNU toolchain with newlib, CMake, Ninja, Ruby
with `rake`, a C compiler and Python 3.10+.

```bash
git clone --depth 1 https://github.com/Alexey-Lukin/silken_net && cd silken_net
git submodule update --init --depth 1 firmware/extern        # ≈ 400 MB with the clone

# Ubuntu or Debian: the packages CI installs
sudo apt-get update
sudo apt-get install -y gcc-arm-none-eabi libnewlib-arm-none-eabi libstdc++-arm-none-eabi-newlib \
  cmake ninja-build ruby rake build-essential

(cd firmware/extern/mruby && SILKEN_ARM_BUILD=1 MRUBY_CONFIG="$PWD/../../mruby/build_config.rb" rake)

cmake -B firmware/build -S firmware -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$PWD/firmware/cmake/arm-none-eabi.cmake" \
  -DCMSISCORE="$PWD/firmware/extern/CMSIS_6/CMSIS/Core" -DSILKEN_WITH_HAL=ON
```

Then run the first two commands of the next section; exit code 0 means every scene passed.

**macOS:** put the `bin` folder of the
[Arm GNU Toolchain 13.2.Rel1](https://developer.arm.com/downloads/-/arm-gnu-toolchain-downloads) on `PATH`. It ships no
`libssp`, so give the linker two empty archives (our `main.c` defines the stack guard itself) and add one more option to
the `cmake -B` command above:

```bash
mkdir -p firmware/build/ssp
arm-none-eabi-ar rcs firmware/build/ssp/libssp.a
arm-none-eabi-ar rcs firmware/build/ssp/libssp_nonshared.a
# -DCMAKE_EXE_LINKER_FLAGS="-mcpu=cortex-m4 -mfloat-abi=soft -mthumb -Wl,--gc-sections -L$PWD/firmware/build/ssp"
```

## Вирок (так кличе CI)

```bash
cmake --build firmware/build --target soldier_lora_e5 soldier_lora_e5_cycle soldier_lora_e5_cycle_lse soldier_lora_e5_selftest soldier_lora_e5_gated soldier_lora_e5_torn soldier_lora_e5_radio
python3 tools/firmware/virtual_board/run.py --build firmware/build            # код 0 — усі сцени пройшли
python3 tools/firmware/virtual_board/run.py --build firmware/build --only day # одна сцена
```

Сцени — функції `scene_*` у [`run.py`](run.py), перший рядок кожної каже, що вона судить. Понад те кожна вимагає
живої плати без порушень довідника, а від логера з власним циклом — ще й сну: ≥ 99 % часу в Stop 2 на прогоні,
довшому за вікно консолі. Дві стережуть самі сцени: `aes` звіряє блок AES із векторами прикладів ST, `control`
псує образ — гасіння WUTF, тоді вхід у глибокий сон — і вимагає червоного.

## Репетиція дня плати

Плата відповідає в реальному часі на псевдопорту, тож bench-скрипти працюють із нею так само, як із
дротом. Потрібні два термінали.

1. У першому: `python3 tools/firmware/virtual_board/run.py --build firmware/build --pty soldier_lora_e5`.
   Він друкує `порт: /dev/ttys…`.
2. У другому — справжній скрипт із цим портом, наприклад
   `python3 firmware/scripts/bench/08_logger_readout.py capture --port /dev/ttys… …` (аргументи — `--help` скрипта).
3. Кнопки й погода — рядками в перший термінал: `nrst` (RST) · `por 5` (зняти живлення на 5 с) ·
   `temp -20` · `pot 0.4` (хід, частка доріжки) · `bme 0` (датчик відпав) · `lse 0` (кварц став) · `w32 <адреса>
   <слово>` і `r32 <адреса>` (як `-w32` і `-r32` зонда). Плату без кварцу дає прапорець `--lse none`. Кінець — Ctrl-C.

Усі команди сценарію й прапорці — шапка [`vboard.c`](vboard.c).

## Що модель уміє й чого ні

- **Є:** ядро й система команд Thumb-2 без FPU · NVIC, SysTick, NMI, HardFault · RCC з тактами ядра периферії ·
  PWR (Stop 2, Standby) · RTC/WUT/TAMP від LSI чи від кварцу (LSE: час старту, привід, «став») · IWDG · Flash із
  ECC, обривами запису (живлення — командою `cut`, скид — псом, чий строк припав на саму операцію), мертвою коміркою (`dead`) і запізнілим NMI (`nmilate`) · I2C2 з BME280 (адреса й живлення датчика — з `SILKEN_BME280_DEFS` теки збірки) · АЦП із потенціометром · USART2 · RNG · AES (ECB, CBC, CTR, CCM) · GPIO з
  перевіркою альтернативних функцій.
- **Немає:** радіо SUBGHZ (сцена `radio` підмінює його HAL і судить, що вузол віддав радіо: довжину кожного кадру й команду передачі; ні вмісту кадрів, ні ефіру вона не бачить), DMA, PLL, HSE, сторожа кварцу (LSECSS), порогів напруги (BOR, PVD: `vdda` міняє лише
  покази АЦП, просідання — тільки команда `bor`; справжній спад — RUNBOOK §6, «Журнал логера на кремнії», крок (9)), кеша даних Flash, точної тривалості інструкцій, струму. Звернення,
  якого модель не знає, друкується в журнал, а не ковтається.
- **Порушення** — дія, якої довідник не дозволяє (сон з увімкненим I2C, запис дільника поза INIT, замало тактів
  очікування Flash), або втрата, від якої образ мусив уберегтись (стек, стертий тампером): модель її виконує,
  лічить і називає.

Нова сцена — функція `scene_<імʼя>(d, build)`, що повертає перелік претензій. Нова поведінка периферії — лише з
посиланням на параграф довідника біля рядка; чого він не каже, так і писати.
