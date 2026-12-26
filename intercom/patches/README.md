# Патчи NuttX для сборки KERNEL + Wi-Fi на ESP32-S3-DevKit (WROOM-2 N32R8)

Цель: запустить Wi-Fi (STA) в режиме сборки **KERNEL** (`CONFIG_BUILD_KERNEL=y`)
на ESP32-S3. Базис — конфигурация `esp32s3-devkit:kernel_oct` (ветка `master`,
коммит `a566134e`), тулчейн `xtensa-esp-elf-14.2.0_20241119` (GCC 14.2.0).

В `master` режим KERNEL для ESP32-S3 есть, но готовой «KERNEL + Wi-Fi»
конфигурации нет — Wi-Fi в NuttX штатно работает только во FLAT/PROTECTED.
Ниже — минимальный набор правок, чтобы Wi-Fi-стек собрался и работал в KERNEL.

## Файлы

### `nuttx-esp32s3-kernel-wifi.patch` (применять к `apache/nuttx`)
| Файл | Что делает |
|---|---|
| `libs/libc/tls/Kconfig` | Разрешает `CONFIG_TLS_TASK_NELEM` в KERNEL-режиме (убрано `depends on !BUILD_KERNEL`). Wi-Fi-драйверу нужен task-local storage (`task_tls_*`). |
| `arch/xtensa/src/esp32s3/Make.defs` | Глобальный `-include esp_hal_heap.h` для всех исходников esp32s3 (чтобы `CONFIG_ESPRESSIF_*` доходили до HAL через `sdkconfig.h`), + подключение `esp32s3_kernel_psram.c`. |
| `arch/xtensa/src/common/espressif/platform_include/esp_hal_heap.h` | Редирект `malloc/calloc/realloc/memalign/zalloc` → `heap_caps_*(MALLOC_CAP_SPIRAM)` в KERNEL-режиме (PSRAM-куча, а не пользовательская куча `pgalloc`). |
| `arch/xtensa/src/common/espressif/Make.defs` | Подключение `esp_kheap.c` и `--wrap=free` в KERNEL-режиме. |
| `arch/xtensa/src/common/espressif/esp_kheap.c` | (новый) `__wrap_free` → `heap_caps_free` (возврат в ту кучу, откуда был взят буфер). |
| `arch/xtensa/src/common/espressif/esp_wireless.c` | PHY-калибровочные данные (`control_info`, `init_data_*`) → `heap_caps_malloc(MALLOC_CAP_SPIRAM)` (не DMA, можно в PSRAM). |
| `arch/xtensa/src/esp32s3/Kconfig` | `select ARCH_HAVE_EXTRA_HEAPS if ARCH_ADDRENV` (чтобы `up_extraheaps_init` собирался). |
| `arch/xtensa/src/esp32s3/esp32s3_kernel_psram.c/.h` | (новые) Отдельная PSRAM-куча ядра (регион PSRAM выше page pool) + `mm_initialize`/`mm_malloc`. |
| `arch/xtensa/src/esp32s3/esp32s3_pgalloc.c` | Page pool уменьшается до `CONFIG_ARCH_PGPOOL_SIZE`; регион PSRAM **выше** пула остаётся замапленным и отдаётся ядру. |
| `arch/xtensa/src/esp32s3/esp32s3_extraheaps.c` | Инициализация PSRAM-кучи в `up_extraheaps_init`. |

### `esp-hal-3rdparty-kernel-wifi.patch` (применять к `esp-hal-3rdparty`, коммит `cf95a27f`)
| Файл | Что делает |
|---|---|
| `nuttx/src/heap_caps.c` | Маршрутизация `heap_caps_malloc/calloc/realloc` non-DMA капабилити в PSRAM-кучу (`esp32s3_psram_*`); DMA (`MALLOC_CAP_DMA`) остаётся во внутренней SRAM (`kmm_*`). |

## Порядок применения

```bash
# nuttx (master)
cd nuttx && git apply intercom/patches/nuttx-esp32s3-kernel-wifi.patch

# esp-hal-3rdparty (cf95a27f) — клонируется автоматически при сборке в
# arch/xtensa/src/esp32s3/esp-hal-3rdparty; патч применяется туда вручную
# либо автоматически в скрипте build-nuttx-esp32s3.sh.
```

## Конфиг

Фрагмент `intercom/configs/esp32s3-kernel-wifi.frag` (сеть + Wi-Fi + PSRAM-куча)
накладывается на `kernel_oct` через `cat фрагмент >> .config && make olddefconfig`.

---

## Патчи для PROTECTED-режима (текущее направление)

KERNEL-режим отложен (см. `STATUS.md` §4.3). PROTECTED (`esp32s3-devkit:knsh`)
использует **чистое** дерево (KERNEL-патчи выше откатываются) + патчи:

### `nuttx-esp32s3-protected-psram-user-heap.patch` (применять к `apache/nuttx`)
| Файл | Что делает |
|---|---|
| `arch/xtensa/src/esp32s3/esp32s3_allocateheap.c` | В PROTECTED-ветке `up_allocate_heap` при `CONFIG_ESP32S3_SPIRAM_USER_HEAP` user-куча = диапазон `esp_spiram_allocable_vaddr_*()` (внешний PSRAM ~8 МБ), вместо внутренней SRAM. |

Зависимость от конфига: `CONFIG_ESP32S3_SPIRAM=y` + `SPIRAM_MODE_OCT=y`
(фрагмент `esp32s3-n32r8v.frag`),
`SPIRAM_USER_HEAP` выбирается автоматически (default для `BUILD_PROTECTED`).

Результат: `free` показывает `Umem` ~8 МБ (PSRAM), Wi-Fi работает без hang.

### `esp-hal-3rdparty-protected-psram-heapcaps.patch` (применять к `esp-hal-3rdparty`, `cf95a27f`)
| Файл | Что делает |
|---|---|
| `nuttx/src/heap_caps.c` | В `heap_caps_free()` убрать флуд «cross-heap free» (`syslog(LOG_ERR, …)`). В PROTECTED mbedtls (`esp_mem.c`, ветка `#else` без `CONFIG_MBEDTLS_*_MEM_ALLOC`) аллоцирует через `calloc()` в **user-heap** (8 МБ PSRAM), а освобождает через `heap_caps_free()` (kernel-heap check). Указатель не в kernel-heap → `heap_caps_free` корректно роутит в `free()`, но раньше шумно логировал как ошибку. Фикс: роут остаётся, лог убран. Kernel SRAM (~100 КБ) мала для WPA-handshake, переводить mbedtls на kernel heap нельзя. Заменяет старый `…-crossheap-log.patch`. |

> ⚠️ Не роутить non-DMA в `heap_caps_malloc`/`calloc` в user-heap/PSRAM — это даёт
> boot-loop (`RTCWDT_RTC_RST`): буферы Wi-Fi/PHY, которым нужен SRAM, попадают в
> PSRAM. Фикс только в `heap_caps_free`.

### `nuttx-esp32s3-wlan-rx-done-usefree.patch` (применять к `apache/nuttx`)
| Файл | Что делает |
|---|---|
| `arch/xtensa/src/common/espressif/esp_wlan_netdev.c` | Чинит **use-after-free** в `wlan_rx_done`: `netpkt_copyin()` на успехе возвращает число скопированных байт (положительное), а не `OK`; висячий `if (ret != OK)` после `netpkt_add_queue` трактовал это как ошибку и освобождал пакет, остающийся в `netdev_rx_queue` → висячий указатель → SIGSEGV `iob_add_queue` при следующем пакете. Фикс: `ret = OK` после успешного enqueue + free только при `ret < 0`. (Коммит апстрима `2e39707f3a` чинил лишь проверку copyin; после refactor'а `netpkt_tryadd_queue`→`netpkt_add_queue` проверка после add вернулась.) |

Применяется после `make context` (который сбрасывает esp-hal-3rdparty через
`reset --hard`), в `nuttx_build_protected` → `nuttx_apply_esp_hal_patches`.

### `nuttx-esp32s3-littlefs-strchrnul.patch` (применять к `apache/nuttx`)
| Файл | Что делает |
|---|---|
| `fs/littlefs/lfs_vfs.c` | LittleFS (VFS-слой) использует `strchrnul()` при разборе mount-опций, а ESP32-S3 ROM её **не содержит**, при этом arch выбирает `LIBC_PREVENT_STRCHRNUL_KERNEL` (ждёт ROM-версию) → undefined reference. Фикс: эквивалентный ручной скан вместо `strchrnul()`. |

### `nuttx-esp32s3-autowifi-initrc.patch` (применять к `apache/nuttx`)
| Файл | Что делает |
|---|---|
| `boards/xtensa/esp32s3/common/src/etc/init.d/init.rc` | NxInit-конфиг: `service console sh` → `service console nsh`. `sh` (`sh_main` → `nsh_system_ctty`) **не** вызывает `nsh_initialize`, поэтому rcS-скрипты не запускаются при boot; `nsh` (`nsh_main`) вызывает `nsh_initialize` (rc.sysinit + rcS). |

### `nuttx-esp32s3-autowifi-rcs.patch` (применять к `apache/nuttx`)
| Файл | Что делает |
|---|---|
| `boards/xtensa/esp32s3/common/src/etc/init.d/rcS` | При `CONFIG_NETINIT_NETLOCAL` добавить автоподъём Wi-Fi: `ifup wlan0` + `wapi reconnect wlan0` (креды из `/data/wapi.conf`) + `renew wlan0` (DHCP) + `dropbear &`. |
| `boards/xtensa/esp32s3/common/src/etc/init.d/rcS` | При `CONFIG_SYSTEM_IPTABLES` добавить firewall **до** поднятия сети: `INPUT DROP` (default) + ACCEPT tcp 22/9000, udp 68 (DHCP), icmp (ping); `FORWARD DROP`, `OUTPUT ACCEPT`. |

> Креды Wi-Fi (SSID/пароль) **не** хранятся в конфиге/патчах — они лежат в
> `/data/wapi.conf` (JSON, пишется через `wapi save_config` на writable-флешке
> LittleFS). См. `configs/esp32s3-storage.frag` и `configs/esp32s3-wifi.frag`.

> Firewall-конфиг — `configs/esp32s3-firewall.frag` (`NET_IPFILTER` +
> `NET_IPTABLES` + `SYSTEM_IPTABLES`). Правила в памяти ядра, переприменяются
> в rcS при каждой загрузке.

### `nuttx-apps-dropbear-pubkey.patch` (применять к `apache/nuttx-apps`)
SSH по ed25519-ключу, парольная аутентификация отключена.

| Файл | Что делает |
|---|---|
| `netutils/dropbear/port/localoptions.h` | `DROPBEAR_SVR_PUBKEY_AUTH 0→1`, `DROPBEAR_SVR_PASSWORD_AUTH 1→0`, `DROPBEAR_ED25519 0→1`. |
| `netutils/dropbear/Makefile` | Добавить в CSRCS: `ed25519.c`, `gened25519.c`, `svr-authpubkey.c`. |
| `netutils/dropbear/port/nuttx_auth.c` | `dropbear_getpwnam/getpwuid` → делегируют в NuttX `getpwnam` (реальный uid/home из `/etc/passwd`). |
| `netutils/dropbear/dropbear_nshsession.c` | `setgid`+`setuid` к `pw_uid/pw_gid` перед NSH-сессией (сессия от имени юзера). |

Права `authorized_keys` проверяются **штатно** (`checkpubkeyperms`), без
заглушки: для этого в `esp32s3-storage.frag` включены `CONFIG_SCHED_USER_IDENTITY`,
`PSEUDOFS_ATTRIBUTES`, `FS_PERMISSION` (`FS_LITTLEFS_ATTR_UPDATE` уже y) — LittleFS
хранит mode/uid/gid в custom-атрибутах.

> ⚠️ `DROPBEAR_SVR_MULTIUSER=1` (из `SCHED_USER_IDENTITY`) заставляет dropbear
> читать `authorized_keys` через `seteuid(pw_uid)` — от имени юзера. Значит
> `authorized_keys`+`.ssh`+home должны быть **chown юзеру** (не root), иначе
> `Permission denied`. В NuttX `fs_checkmode` без root-обхода для user-потоков.

Загрузка ключа (первичная): `ssh-keygen -t ed25519`, затем `echo "<pubkey>" >
<home>/.ssh/authorized_keys` в NSH (нужен `CONFIG_LINE_MAX=256`). Вход:
`ssh -i <ключ> <user>@<ip>`.

### `nuttx-esp32s3-multiuser-passwd.patch` (применять к `apache/nuttx`)
Статический `/etc/passwd` (без mkpasswd, пароли `x`) + его упаковка в ROMFS.

| Файл | Что делает |
|---|---|
| `boards/.../esp32s3-devkit/src/etc/passwd` | (новый) `root:x:0:0:…:/data/home/root:/bin/sh` + `intercom:x:1000:1000:…:/data/home/intercom:/bin/sh`. |
| `boards/.../common/src/Make.defs` | При `CONFIG_LIBC_PASSWD_FILE` добавить `RCRAWS = etc/passwd`. |

> ⚠️ Парольная аутентификация отключена на этапе компиляции (без ключа войти
> нельзя). Ключи первично загружаются по UART-консоли.

### Приложение `intercom` (не патч — симлинк в `nuttx-apps`)
Приложение `intercom` — builtin TCP echo (C++20 + boost::asio header-only +
корутины). Порт `:9000`. Исходники живут в `intercom/src/` (Kconfig, Make.defs,
Makefile, intercom_main.cxx) и не патчатся в `nuttx-apps` — туда кладётся
**симлинк** `examples/intercom -> intercom/src` (функция
`nuttx_link_intercom_app` в `nuttx.include.sh` вызывается до `configure.sh`).

| Файл | Что делает |
|---|---|
| `intercom/src/Kconfig` | `EXAMPLES_INTERCOM` (tristate, `depends on HAVE_CXX && NET`), progname/priority/stacksize. |
| `intercom/src/Make.defs` | регистрация в `CONFIGURED_APPS`. |
| `intercom/src/Makefile` | `MAINSRC=intercom_main.cxx` + boost include (`BOOST_INCDIR ?= $(NUTTX_BOOST_INCDIR)`) + `-fcoroutines` + `-DBOOST_ASIO_HAS_PTHREADS -DBOOST_ASIO_DISABLE_THREAD_KEYWORD_EXTENSION -DBOOST_ASIO_NO_IOSTREAM`. |
| `intercom/src/intercom_main.cxx` | echo-сервер на `asio::awaitable`; корутины используют `try/catch` (исключения работают). |

Конфиг-зависимости — в `configs/esp32s3-cxx.frag` (C++-рантайм + `EXAMPLES_INTERCOM=y`).
Boost 1.93 **header-only** (asio + system не имеют compiled-источников), поэтому
`boost_build` в `boost.include.sh` — no-op (нужны только заголовки из `BOOST_SRC_PATH`,
их берёт Makefile через `BOOST_INCDIR`).

> ⚠️ Почему не OOT-ELF/`exec`: в PROTECTED `exec` резолвит символы через user-space
> таблицу; штатный `CONFIG_EXECFUNCS_SYSTEM_SYMTAB` линкуется в ядро и падает на
> `strcasecmp/strchrnul/strncasecmp` (user-only). Решили собирать builtin.

### `nuttx-xtensa-cxx-exception-ehframe.patch` (применять к `apache/nuttx`)
Починка C++-исключений на Xtensa (PROTECTED): без неё любое исключение
(включая `throw int`) падает в DWARF-анвиндере.

| Файл | Что делает |
|---|---|
| `boards/.../common/scripts/user-space.ld` | (из `.rodata` убран `*(.eh_frame)`; добавлена **отдельная** выходная секция `.eh_frame` с `__EH_FRAME_BEGIN__`/`__EH_FRAME_END__` + `KEEP`). Отдельная секция заставляет линкер сделать CIE-merge/FDE-sort; свёртка в `.rodata` давала крэш `strlen(garbage)`. |
| `libs/libc/misc/lib_cxx_initialize.c` | `__register_frame(__EH_FRAME_BEGIN__)` под `CONFIG_CXX_EXCEPTION && !__KERNEL__` (NuttX не линкует `crtbegin.o`, который это делает штатно). |

Почему это нужно: `_Unwind_Find_FDE()` ищет FDE по спискам, заполняемым
`__register_frame_info_bases` (обычно из `crtbegin.o`). Без регистрации возвращает
NULL → крэш `uw_update_context_1` (`context->ra == 0`). Ядру C++-фреймы не нужны,
поэтому регистрация только user-only, а `kernel-space.ld`/`esp32s3_sections.ld` не
трогаем (добавление `KEEP` туда ломало загрузку ядра).

---

## Патчи OTA через MCUboot (PROTECTED, вариант B — склеенный образ)

Патчи переводят PROTECTED-сборку с Simple Boot на **MCUboot** с подписью
**ECDSA P-256**. Апстрим не поддерживает PROTECTED+MCUboot, поэтому
линкер-скрипты PROTECTED-ядра повторяют раскладку FLAT-сборки MCUboot.
Подробности — `STATUS.md` §17.

### `nuttx-esp32s3-ota-userspace-offset.patch` (применять к `apache/nuttx`)
| Файл | Что делает |
|---|---|
| `arch/xtensa/src/esp32s3/esp32s3_userspace.c` | `USER_IMAGE_OFFSET` при MCUboot = `OTA_PRIMARY_SLOT_OFFSET + KERNEL_IMAGE_SIZE` (userspace лежит в primary-слоте после ядра, а не по фиксированному `KERNEL_OFFSET`). |

### `nuttx-esp32s3-ota-bootloader-sign.patch` (применять к `apache/nuttx`)
| Файл | Что делает |
|---|---|
| `arch/xtensa/src/esp32s3/Bootloader.mk` | При заданном `MCUBOOT_SIGN_KEY` добавить в `bootloader.conf`: `CONFIG_ESP_SIGN_EC256`, `CONFIG_ESP_USE_TINYCRYPT`, `CONFIG_ESP_SIGN_KEY_FILE=$(MCUBOOT_SIGN_KEY)` — MCUboot вшивает публичный ключ и проверяет подпись. Также добавляет `CONFIG_ESP_MAX_IMG_SECTORS = OTA_SLOT_SIZE / 4096` (иначе 6/4-МБ слоты переполняют карту секторов). |

### `mcuboot-max-img-sectors.patch` (применять к `mcu-tools/mcuboot`, коммит `8a07053d`)
| Файл | Что делает |
|---|---|
| `boot/espressif/hal/include/mcuboot_config/mcuboot_config.h` | `MCUBOOT_MAX_IMG_SECTORS` делается переопределяемым через `CONFIG_ESP_MAX_IMG_SECTORS` (default остаётся 512). Без этого слот > 2 МБ переполняет `dram_seg` загрузчика (StoreProhibited в `flash_area_get_sectors`). |

Применяется скриптом автоматически после клона mcuboot (`nuttx_apply_mcuboot_patches`
в `nuttx_build_ota`).

### `nuttx-esp32s3-ota-linker.patch` (применять к `apache/nuttx`)
| Файл | Что делает |
|---|---|
| `boards/.../common/scripts/protected_memory.ld` | Регионы `kernel_metadata` (0x20, 0x60) + `KERNEL_ROM` (0x80); `KIROM`→`0x42000000`, `KDROM`→`0x3c000080` (под `APP_FORMAT_MCUBOOT`), чтобы `VMA % 64K == LMA % 64K`. |
| `boards/.../common/scripts/kernel-space.ld` | Секция `.metadata` (magic `0xace637d3` + entry + IRAM/DRAM/IROM/DROM + LP_RTC_IRAM/LP_RTC_DRAM), `AT>KERNEL_ROM` у загружаемых секций, `ALIGN(0x10000)` у `.flash.text`/`.flash.rodata`, символы `_image_irom_*`/`_image_drom_*` (под MCUboot). Также Wi-Fi wildcard'ы (`.wifi0iram`/`.wifiextrairam`/`.wifiorslpiram`/`.wifirxiram`/`.wifislpiram`/`.wifislprxiram`) в `.flash.text` и RTC-секции `.rtc.text`→`rtc_iram_seg`, `.rtc.bss`/`.rtc.data`→`rtc_slow_seg` — иначе orphan-секции получают LMA со сдвигом (нарушение `VMA % 64K == LMA % 64K`) и Wi-Fi/RTC крашатся на железе (см. STATUS.md §17). |

### `nuttx-esp32s3-ota-configmk.patch` (применять к `apache/nuttx`)
| Файл | Что делает |
|---|---|
| `tools/esp32s3/Config.mk` | Для PROTECTED+MCUboot: `MKIMAGE` склеивает `nuttx.hex` + `nuttx_user.hex` (со сдвигом на `KERNEL_IMAGE_SIZE`) и подписывает `imgtool sign -k $(MCUBOOT_SIGN_KEY)`; user-образ не прошивается отдельно. |
| `tools/esp32s3/combine_mcuboot_image.py` | (новый) Склейка двух Intel HEX (kernel + user со сдвигом) через `intelhex`. |

## Порядок применения (OTA)

```bash
cd nuttx && git apply \
  intercom/patches/nuttx-esp32s3-ota-userspace-offset.patch \
  intercom/patches/nuttx-esp32s3-ota-bootloader-sign.patch \
  intercom/patches/nuttx-esp32s3-ota-linker.patch \
  intercom/patches/nuttx-esp32s3-ota-configmk.patch
```

`mcuboot-max-img-sectors.patch` применяется автоматически к клонированному
`mcuboot` (`nuttx_apply_mcuboot_patches`), вручную не нужен.

Затем `build-nuttx-esp32s3.sh phase6-ota-build` (нужен `MCUBOOT_SIGN_KEY` —
приватный ключ ECDSA P-256 вне репозитория).
