# NuttX + Wi-Fi на ESP32-S3-DevKit — статус

Дата: 2026-12-19 (обновлено 2026-12-24, Wi-Fi STA + dropbear SSH починены)

> **ТЕКУЩЕЕ РЕШЕНИЕ (2026-12-20):** KERNEL-режим **отложен** — Wi-Fi в KERNEL
> упирается в глубокий баг windowed-ABI + WCL/PMS + user-heap (`PC=0xdeadbeef`,
> корень сужен в §4.3). **Переход на PROTECTED выполнен и работает**: NSH
> загружается в `esp32s3-devkit:knsh` (`CONFIG_BUILD_PROTECTED=y`) на Simple Boot
> (без 2nd-stage bootloader). Всё дальнейшее — в PROTECTED-режиме (см. §9).

## 1. Цель

Собрать NuttX для платы **ESP32-S3-DevKit** (модуль **ESP32-S3-WROOM-2-N32R8**:
octal flash 32 МБ + octal PSRAM 8 МБ) в режиме сборки **KERNEL**, с Wi-Fi (STA
`<SSID>`), BLE, консолью NSH, SSH (dropbear) и отдельным ELF-приложением
`intercom` (TCP-echo на C++20 + boost::asio + корутины).

## 2. Окружение

| Компонент | Значение |
|---|---|
| Плата / чип | `esp32s3-devkit`, `ESP32-S3-WROOM-2-N32R8V` (octal 32МБ + PSRAM 8МБ, BLE) |
| Тулчейн | `xtensa-esp-elf-14.2.0_20241119` (GCC 14.2.0) → `/opt/src/xtensa-esp-elf-gcc` |
| NuttX | `apache/nuttx` @ **master**, pinned-коммит `a566134e` |
| nuttx-apps | `apache/nuttx-apps` @ **master**, pinned-коммит `f620266` |
| esp-hal-3rdparty | коммит `cf95a27f` (клонируется при сборке) |
| venv | `/opt/src/venv` (esptool 5.7.0, kconfiglib 14.1.0, pyserial) |
| genromfs | собран из исходников → `/opt/src/host-tools/bin` |
| Последовательный порт | `/dev/ttyUSB0` (CP210x), доступ через `sg dialout` |
| Flash | 32 МБ, octal (`opi_str`), `-fm dio` при прошивке |

> Тэг `nuttx-13.1.1` **не** содержит режим KERNEL для ESP32-S3 (конфиг
> `kernel_oct` добавлен в `master` после релиза 13.1.1) — поэтому используется
> `master`.

## 3. Что уже работает

### Фаза 1 — KERNEL + NSH ✅

- Конфигурация `esp32s3-devkit:kernel_oct` (`CONFIG_BUILD_KERNEL=y`) собирается
  и загружается.
- **Полная цепочка KERNEL обязательна**: `make → make export → (apps) mkimport
  -z -x → make import → mkromfsimg.sh → make`. Только `make` (ядро) **не**
  пересобирает приложения и ROMFS: `/system/bin/init` (NSH) остаётся stale из
  предыдущей сборки, и при несовпадении заголовков ядра/NSH NSH падает с
  `cache fault / LoadStoreError` при обращении к неинициализированному
  указателю в `nsh_vtbl_s` (симптом `EXCVADDR=0x80000000`).
- NSH загружается как ELF из ROMFS и отвечает по UART (115200):
  `NuttShell (NSH) NuttX-13.1.1`, `uname -a` → `... esp32s3-devkit`.
- Плата прошивается через `make flash ESPTOOL_PORT=/dev/ttyUSB0`.
- **`configure.sh -a` требует относительный путь** к apps (относительно каталога
  nuttx, напр. `../nuttx-apps`), иначе `CONFIG_APPS_DIR` не прописывается и
  Kconfig падает с `../apps/Kconfig not found`. Оркестратор
  `scripts/build-nuttx-esp32s3.sh` → `nuttx_configure_kernel` это учитывает
  (вычисляет `realpath --relative-to`).
- **Переключение Wi-Fi on/off требует `make clean`** (или `distclean`): объектные
  файлы esp-hal-3rdparty компилируются с `-include esp_hal_heap.h`, который
  force-include'ит `nuttx/config.h`, но make **не** отслеживает этот include как
  зависимость. При включении Wi-Fi после сборки без него `periph_ctrl.o` остаётся
  stale (`CONFIG_ESP_WIFI_ENABLED=0` → `wifi_module_enable/disable` вырезаны) →
  линковка падает с `undefined reference to wifi_module_enable/disable`.
  `nuttx_configure_kernel` делает `make distclean`, поэтому штатный сценарий
  (скрипт) эту проблему не воспроизводит.

### Фаза 2 — Wi-Fi: сборка ✅, init ✅, NSH ❌ (корень сужен)

Wi-Fi + сетевой стек **компилируется и линкуется** (требует патчей, см. §5).
`ENOMEM` решён (`CONFIG_PTHREAD_MUTEX_TYPES`, см. §4). Wi-Fi **инициализируется**
(`esp_wifi_init` проходит: PHY up, `net80211 rom version`, `wifi_init rx ba win`).
Крах NSH `PC=0xdeadbeef` сужен до чувствительности к раскладке памяти
(`INIT_STACKSIZE`/`DEFAULT_TASK_STACKSIZE`/`TLS_STACK_ALIGN`) — см. §4.3.

### Диагностика OpenOCD/GDB (справочно)

- OpenOCD: `-c "set ESP_ONLYCPU 1"` убирает таймаут CPU1 при `monitor reset halt`
  (в KERNEL-сборке без SMP второе ядро в reset/stall).
- В GDB: `set target-async off` обязателен, иначе `continue` не блокирует
  (`Cannot execute this command while the target is running`).
- Для flash/PSRAM использовать **только аппаратные** точки останова (`hb`), не
  программные (`b`).

## 4. Разобранные проблемы (решены)

Два симптома, которые маскировались друг под друга:

1. **`esp_wifi_init` → ENOMEM (-12 / `0x101`)** — это был **не** дефицит памяти.
   Через GDB (пошаговый дизассемблер `esp_wifi_init_internal`) локализовано:
   `CONFIG_PTHREAD_MUTEX_TYPES` был не задан → `pthread_mutexattr_settype(
   PTHREAD_MUTEX_RECURSIVE)` возвращает `ENOSYS` → `esp_recursive_mutex_create()`
   в адаптере NuttX возвращает `NULL` → Wi-Fi-блоб трактует `NULL` как
   `ESP_ERR_NO_MEM` (`0x101`). **Фикс (1 строка): `CONFIG_PTHREAD_MUTEX_TYPES=y`**
   → `esp_wifi_init_internal result=0x0`, очередь + Wi-Fi-таск созданы, PHY/net80211
   поднялись. 0 отказов `kmm`/`heap_caps` на инициализации — память не при чём.

2. **NSH (`/system/bin/init`) падал с `PC=deadbeef` / `EXCVADDR=0x80000000`**
   после «Initialize the user heap» — это был **stale ROMFS**: `/system/bin/init`
   (NSH ELF) оставался от предыдущей сборки, а ядро пересобиралось без
   пересборки приложений. При несовпадении заголовков ядра и NSH, NSH читал
   неинициализированный указатель из `nsh_vtbl_s`. **Фикс: полная цепочка
   KERNEL** (см. §3): `make → make export → (apps) make import → mkromfsimg →
   make`. Только `make` недостаточно.

3. **NSH `PC=0xdeadbeef` ПРИ Wi-Fi — корень сужен, фикс НЕ завершён**.

   На чистом `kernel_oct` (и с NET/RTC/TIMER/TLS, но без Wi-Fi) NSH работает.
   При `CONFIG_ESPRESSIF_WIFI=y` NSH падал на «Initialize the user heap»:
   ```
   exec_module: Initialize the user heap (heapsize=524288)
   pms_violation_isr: SIGSEGV (PMS) task /system/bin/init: PC=deadbeef
   ```

   **Наблюдения (эмпирически, полная цепочка на каждую итерацию):**
   - `up_initial_state` задаёт init **валидный** стек (`base=0x3fcb4000`,
     `SP=0x3fcb6000`), а SP/PC/PS замусориваются (`0xdeadbeef`) **позже**, на
     возврате из syscall `pgalloc`→`kmm_malloc`.
   - GDB-контекст (`regs=0x3fcb5d90`): `PC=0xdeadbeef`, `PS=0xdeadbeef`,
     `A1(SP)=0xdeadbeef`, но `A0=0x82c0386d` (валидный return в код init) —
     **селективное** замусоривание (PC/PS/SP, но не A0).
   - deadbeef происходит при **любом** размере стека init (8192 и 16384).
     Прежний вывод «`INIT_STACKSIZE=16384` убирает deadbeef» был **ложным**:
     там задача init просто не создавалась (`nxtask_init() failed: -22`).
   - `-22` = `stack_size > TLS_MAXSTACK`: `exec_spawn` берёт
     `attr.stacksize=CONFIG_INIT_STACKSIZE` → `task_spawn`→`nxtask_init` →
     `stack_size > TLS_MAXSTACK(8192)` (из `TLS_LOG2_MAXSTACK=13`).
   - Поднятие `TLS_LOG2_MAXSTACK=14` убирает `-22`, но **возвращает** deadbeef
     (меняется `TLS_STACK_ALIGN`); отключение `TLS_ALIGNED` → ранний краш.

   **Вывод:** крах **чувствителен к раскладке памяти** — размер `.data/.bss`,
   `INIT_STACKSIZE`/`DEFAULT_TASK_STACKSIZE`, `TLS_STACK_ALIGN`. Это **не**
   переполнение стека. Google-диагноз: «100% классический признак аппаратного
   конфликта кэша/MMU/PMS при переключении адресных пространств» (addrenv user↔
   kernel в syscall), либо неинициализированный/невыровненный буфер в
   PSRAM/cache. Ключевой нерешённый вопрос: почему `regs` содержит deadbeef в
   PC/PS/SP, но валидный A0.

   **GDB-разбор краха (контекст в `pms_violation_isr`, `context=0x3fcb9d90`):**
   - Контекст сохранён на **ядровом стеке** init-задачи (внутр. SRAM), значит
     async PMS-прерывание пришло, когда задача уже была в ядре (syscall), а не
     в user-режиме.
   - `regs[0..4]` = `PC=deadbeef, PS=deadbeef, A0=0x82c0386d, A1(SP)=deadbeef,
     A2=1` — **селективно** замусорены PC/PS/SP, а A0/A2/A3/A8/A12 валидны
     (`0x42c03560`, `0x82c0370d`, `0x82018544`=kmm_malloc).
   - Порядок записи `exception_entry`: regs[3](SP), regs[1](PS), regs[0](PC)
     пишутся **первыми** и все = deadbeef; regs[2](A0), regs[4](A2) — **позже**
     и валидны. Т.е. `mov a0,sp`/`ps_excp_read`/`rsr EPC1` дали deadbeef, а
     `rsr EXCSAVE1`/`a2` — валидны. Противоречие (SP=deadbeef ⇒ кадр должен быть
     по `0xdead9eef`, а не `0x3fcb9d90`) ⇒ либо SP **был** мусором ещё до
     прерывания, либо кадр перезаписан **после** сохранения (напр. spill-окон).
   - `pms_violation_isr` = `0x40375864` (не сдвинулся); `_world1_window_underflow4`
     = `0x40384c40`, `_window_underflow4` = `0x40374040`.

   **Точное место краха (addr2line):** стартап init-задачи, цепочка
   `_start` (crt0.c:186) → `atexit(exec_dtors)` → `atexit_register`
   (lib_atexit.c:85) → `nxrmutex_lock` → `nxrmutex_is_hold` → `_SCHED_GETTID()`=
   `gettid()` (**первый syscall**). Регистры окна: `A0`=return в `atexit`,
   `A3`=`exec_dtors` (указатель-аргумент), `A8`=return в `atexit_register`,
   `A12`=return в `kmm_malloc`. Т.е. крах в **первом syscall** задачи (регистрация
   exit-деструктора в `atexit`, идёт до `main`).

   **Сценарий «кадр перезаписан после сохранения» ПОДТВЕРЖДЁН:**
   дизассемблер `_xtensa_level1_handler`: `or a0,a1,a1` (SP) → `addmi/addi`
   (кадр 464 Б = `XCPTCONTEXT_SIZE`), `s32i a0,a1,12` пишет `regs[3]`=SP. Кадр по
   `0x3fcb9d90` ⇒ pre-interrupt SP = `0x3fcb9f60` (валидный), но `regs[3]`=
   `0xdeadbeef`. ⇒ `regs[0..1,3]` **перезаписаны после** `exception_entry`
   (кандидат — `SPILL_ALL_WINDOWS` в `_xtensa_context_save`, единственный пишущий
   в стек между save и `pms_violation_isr`).

   **Гипотеза dcache (проверена, НЕ подтвердилась):** `esp32s3_addrenv.c`
   использует `dcache_suspend(false)` (invalidate **без** writeback) в
   `up_addrenv_select`/`up_addrenv_select_kernel`/`esp32s3_addrenv_mapnew`, что
   выбрасывает «грязные» линии (window-spill в PSRAM-стек юзера). Замена на
   `dcache_suspend(true)` **не убрала** deadbeef ⇒ кэш-когерентность не корень.

   **Google-диагноз (уточнённый контекст, вариант C):**
   - `a12=return в kmm_malloc` (из idle) — **норма**: физ.регистры `AR[0..63]`
     при context-switch не чистятся, только текущее окно `a0-a15` из `xcp->regs`.
   - Краш: `SPILL_ALL_WINDOWS` при **первом syscall** выталкивает окна
     `_start`/`atexit`, WindowOverflow пишет в base-save-area `[SP-16..SP-4]`/
     `[SP..SP+15]` — а у `_start` начальный SP впритык к верху PSRAM-страницы
     (нет «red zone») → **вложенное PMS-violation внутри WindowOverflow** →
     повторный `exception_entry` (A1=0xdeadbeef) затирает `regs[0..3]`.
   - **Фикс 1**: отступить 64–128 Б от верха user-стека (red zone).
   - **Фикс 2**: перед первым входом в World 1 `WINDOWSTART = 1<<WINDOWBASE`
     (не выталкивать фантомные окна idle с SP во внутр.SRAM).
   - ⚠️ Оговорка: Google назвал **несуществующий** `esp32s3_addrenv_ustack.c`
     (галлюцинация); реально стек = `UMM_MALLOC` в `xtensa_createstack.c`, а
     `SPILL_ALL_WINDOWS` уже ставит `WINDOWSTART=1<<WINDOWBASE`. Оба фикса
     требуют проверки по факту. Надо проверить: (а) real red-zone/base-save-area
     над начальным SP; (б) WINDOWBASE SR vs PS.OWB=0 для новой задачи.

   **Вариант B (WINDOWBASE/WINDOWSTART) — проверен, фикс НЕ найден:**
   - GDB читает `windowbase`/`windowstart`/`psowb`/`pscallinc` через
     `info all-registers`. На syscall: `windowbase=0xb`, `windowstart=0xa00`,
     `psowb=0xb`, `pscallinc=0x2`.
   - `up_initial_state`/`SYS_task_start` ставят `PS_OWB=0` («pretend call4'd»),
     но **не** трогают `WINDOWBASE`/`WINDOWSTART` (SR ядра, общие между мирами,
     не восстанавливаются `_xtensa_context_restore`/`rfe`) → новая задача
     наследует `WINDOWBASE` ядра.
   - **Фикс-1 (C, `SYS_task_start`): `wsr WINDOWBASE/WINDOWSTART`** → крах
     сменился на `esp32s3_userfault_abort EXCVADDR=0xc4 PC=xtensa_swint:562`
     (NULL-deref в `tcb->xcp.regs[REG_PS]`). Причина: сброс окна **посреди
     C-кода** ломает собственное окно диспетчера. Откачен.
   - **Фикс-2 (asm, `_xtensa_context_restore`): пересчёт WINDOWBASE=OWB+CALLINC**
     → крах раньше, в `Idle_Task` (`WindowUnderflow12`, `CAUSE=0x1d`,
     `A0=deadbeef`): `wsr WINDOWBASE` в call0-контексте ломает окно обработчика.
     Откачен.
   - **Вывод:** окно (WINDOWBASE/WINDOWSTART) **чувствительно** к изменению
     (оба фикса меняли крах), но корректная точка/способ сброса не найдены —
     сброс окна возможен только в тщательно подготовленном ассемблерном
     контексте (как в spill-цикле), не «на лету». Корень глубже, чем простой
     WINDOWBASE.

   **ПЕРВОПРИЧИНА НАЙДЕНА (код-чек + GDB):** добавил в `_xtensa_context_save`
   (после `SPILL_ALL_WINDOWS`) чек `break 0,0`, если `regs[0]`(PC) или
   `regs[3]`(SP) == `0xdeadbeef`. Чек **сработал** (плата зависла на `break`,
   до pms_violation). GDB на `0x40375599` (`break`): `a3=0xdeadbeef`(PC),
   `a4=0xdeadbeef`(SP), кадр `0x3fcb9d90` = `deadbeef deadbeef 82c0386d
   deadbeef` (PC/PS/SP=deadbeef, A0=atexit валиден).
   ⇒ ~~`SPILL_ALL_WINDOWS` затирает `regs[0..1,3]`~~ — **ОПРОВЕРГНУТО**
   (см. «Кадр испорчен ДО spill», ниже).

   **КАДР ИСПОРЧЕН ДО SPILL (GDB на `break 1,0`, ПЕРЕД `SPILL_ALL_WINDOWS`):**
   дамп кадра `0x3fcb9d90` **до** spill уже даёт `deadbeef deadbeef 82c0386d
   deadbeef`. ⇒ `SPILL_ALL_WINDOWS` кадр **не** портит — он уже был испорчен на
   входе в `_xtensa_context_save`. Т.е. прерванный код **уже выполнялся** с
   `PC=deadbeef, PS=deadbeef, SP=deadbeef` (и `A0=atexit` валиден) — и именно
   этот мусорный `PC` вызвал PMS-violation (прыжок на `0xdeadbeef`).

   **Дамп 64 физ.регистров на `break 1,0` (чистая сборка):** в `ar0..ar63` **нет
   ни одного `deadbeef`** (все значения валидны/0). Ранее увиденный `ar10=deadbeef`
   был **артефактом моих же overflow-хуков** (`movi a2,0xdeadbeef` без
   save/restore → протекал в регистровый файл; откачено). ⇒ мусорные
   PC/PS/SP берутся **из памяти (STACK_COLOR)** через window-underflow, а не из
   «призрак-окна» в регистрах.

   **Underflow-хуки ядра (break 4/5/6) НЕ сработали** до `break 1,0` ⇒
   **ни один ЯДРОВЫЙ (WORLD0) window-underflow не восстановил `a0=deadbeef`**.
   Но underflow в **пользовательском (WORLD1)** контексте идёт через
   `_world1_window_underflow*` (`0x40384c40`, `esp32s3_world1_vectors.S`), которые
   хуками НЕ покрыты. **Гипотеза:** призрак загружается WORLD1-underflow'ом
   (после возврата из syscall, `retw` в user-коде) из STACK_COLOR-области
   user-стека — надо подтвердить хуком на WORLD1-векторах.

   **Уточнение (анализ записи overflow):** overflow разливает **фантомное**
   окно, у которого `a0,a1,a3 = deadbeef` (STACK_COLOR, никогда не писались),
   а `a2 = atexit` (застарелый return из цепочки init). Т.е. разливается окно,
   помеченное «живым» в `WINDOWSTART`, но физически не заполненное валидными
   регистрами. Признак — **битый бит `WINDOWSTART`** (окно-призрак), скорее
   всего оставленный первым `SPILL_ALL_WINDOWS` (при syscall) в связке
   WORLD0/WORLD1 + `PS_UM=1` в spill.

   **В работе:** добавил второй чек — перед `SPILL_ALL_WINDOWS` (после `addi
   sp,sp,XCPTCONTEXT_SIZE`) захват `WINDOWSTART`→`a3`, `WINDOWBASE`→`a4`, и
   `break 1,0`, если `old SP == 0x3fcb9f60` (кадр краха). Цель — увидеть
   `WINDOWSTART` **до** spill и подтвердить/опровергнуть битый бит. НЕ собрано/
   не проверено (на момент записи).

   **БИТЫЙ БИТ ПОДТВЕРЖДЁН (GDB на `break 1,0` перед spill):**
   `WINDOWSTART = 0x2b0` (биты 4,5,7,9), `WINDOWBASE = 0x9`. Перед spill — 4
   «живых» окна: 9 (текущее, gettid-диспетчер), 7, 5 и **4**. Окно 4 — призрак:
   регистры `[a0,a1,a2,a3]=[deadbeef,deadbeef,atexit,deadbeef]` (STACK_COLOR +
   застарелый `atexit` из цепочки init). `SPILL_ALL_WINDOWS` разливает его
   первым: overflow-вектор пишет в `[callee_SP-16..-4]`, `callee_SP`(окно 5) =
   `0x3fcb9da0` — внутри кадра → запись попадает в `regs[0..3]`.
   ⇒ ~~первый `SPILL_ALL_WINDOWS` (при syscall) оставил битый бит~~ — **ОПРОВЕРГНУТО**
   (см. следующий абзац).

   **ПЕРВЫЙ SPILL ЧИСТ (чек `break 2,0` = «`WINDOWSTART != 1<<WINDOWBASE`
   после spill»):** переделал чек с `a1 < 0x3f000000` (неверно — syscall-кадр
   во внутр.SRAM, а не в PSRAM) на прямое сравнение `WINDOWSTART == 1<<WINDOWBASE`
   (`rsr WINDOWSTART/WINDOWBASE → ssl/sll → beq → break 2,0`). Запуск: `break 2,0`
   (hw-breakpoint на `0x403755c9`) **не сработал** до `break 1,0` (кадр краха).
   ⇒ **каждый `SPILL_ALL_WINDOWS` до кадра краха (включая первый, при syscall)
   корректно схлопывал `WINDOWSTART` в `1<<WINDOWBASE`.** Битый бит НЕ оставляет
   первый spill.

   **Уточнение архитектуры (перепроверено):**
   - Ядро И пользователь — **windowed ABI** (`__XTENSA_WINDOWED_ABI__=1`,
     `XCHAL_NUM_AREGS=64`; `SPILL_ALL_WINDOWS` реально скомпилирован). Значит
     ядро в syscall-обработке само создаёт окна через `call4/8/12` (overflow).
   - **Векторы overflow/underflow в WORLD0 (`_window_overflow4`=0x40374000) и
     WORLD1 (`_world1_window_overflow4`=0x40384c00) ПОБАЙТОВО ИДЕНТИЧНЫ**
     (`s32e a0,a5,-16; s32e a1,a5,-12; s32e a2,a5,-8; s32e a3,a5,-4; rfwo`).
     ⇒ версия «неверный overflow-вектор при `PS_UM=1`» **отпадает** — оба
     разливают одинаково.

   **Вывод (уточнённый):** призрак-окно 4 рождается **между** первым и вторым
   spill — во время **ядровой** syscall-обработки (`pgalloc`→`kmm_malloc`,
   windowed ABI), а не при первом spill. У призрака `SP` указывает в ядровый
   кадр (`0x3fcb9da0`), а `a0/a1/a3=deadbeef` (STACK_COLOR), `a2=atexit`
   (застарелый user-return) — т.е. окно либо underflow'нуто из
   неинициализированного ядрового стека, либо `call`-переход на границе
   user/kernel оставил регистры от user-окна. Следующий шаг — поймать момент
   появления бита 4 в `WINDOWSTART` (окно 4 «оживает») между первым spill и
   `break 1,0`, и понять, чей это overflow/underflow.

   **Механизм порчи (анализ регистров призрака, cscope/objdump):**
   - Призрак разливается overflow-вектором в `[callee_SP-16..-4]`, где
     `callee_SP`(окно 5)=`0x3fcb9da0` = кадр+16 ⇒ запись попадает в
     `regs[0..3]` кадра. Т.е. окно 5 (ядровое, `SP` в ядровый стек) — легитимно,
     а разливаемое окно 4 несёт `[a0=deadbeef, a1=deadbeef, a2=atexit, a3=deadbeef]`.
   - **`a0=deadbeef` не может дать `call4/8/12`** (call всегда пишет a0=return):
     ⇒ окно 4 было **underflow'нуто** (восстановлено `l32e` из памяти), где
     `[SP-16..SP-4]` = STACK_COLOR + один застарелый `atexit` в слоте a2.
   - Т.е. корень — **window-UNDERFLOW читает неинициализированный ядровый стек**
     (неверный `SP` у окна на границе user↔kernel), а не overflow-спилл.
   - Syscall-путь идёт через `callx4` (`xtensa_dispatch_syscall`) и `call4`
     (`CALL xtensa_irq_dispatch`), создавая окна; `SYS_task_start` ставит
     `PS_CALLINC(1)` («pretend call4'd»). Кандидат на баг — рассогласование
     `WINDOWBASE/SP` при этих переходах: окно user-задачи «оживает» в ядре со
     смещённым `SP`, underflow подхватывает STACK_COLOR.

   **Открытый вопрос для фикса:** где именно `SP` призрака-окна портится на
   `0x3fcb9da0` (ядерный кадр) — в `xtensa_dispatch_syscall`/`xtensa_swint`
   (SYS_syscall_return), в `_xtensa_context_restore` (пересчёт OWB+CALLINC), или
   в `SYS_task_start` (`PS_CALLINC(1)` без сброса WINDOWBASE). Все три точки —
   ассемблерные переходы user↔kernel, где `WINDOWSTART/WINDOWBASE/SP` должны
   быть согласованы.

   **ИТЕРАЦИЯ (WORLD1 + overflow-хуки; итог — окна НЕ виноваты в загрузке deadbeef):**
   - Добавил хуки на **WORLD1**-underflow (`_world1_window_underflow4/8`,
     `break 9/10` в свободном месте `.world1_vectors.text`) с проверкой
     **и a0, и a1 (SP)** (`extui reg, aX, 30, 2; beqi reg, 3` — top-2 бита = 0b11
     = диапазон `0xc..-0xf..`, куда попадает STACK_COLOR; `beqi` imm 4-битный,
     поэтому проверка `30,2`+`=3`, а не `28,4`+`=13`).
   - Переписал ядровые underflow-хуки (break 4/5) на ту же проверку a0+a1
     (без `movi 0xdeadbeef`, без литеры). Overflow8/12-хуки (break 7/8) — тоже
     `extui+beqi` по scratch-`a0` (call[j-1].sp), scratch = `a1` (free), **без**
     протечки deadbeef (это был источник ложного `ar10=deadbeef`).
   - **Результат: ни один хук не сработал** до `break 1,0`. ⇒ **ни window-underflow
     (WORLD0/WORLD1, a0 и a1), ни overflow-scratch не загружают deadbeef.** Окна
     в загрузке STACK_COLOR **не виноваты**.

   **Полный дамп кадра `0x3fcb9d90` (break 1,0, 24 слова):**
   `regs[0..3]` = `deadbeef deadbeef 82c0386d deadbeef` (PC/PS/A0/SP);
   `regs[4..17]` (A2..A15) **валидны** (`1, 0x42c03560, 0, 0, 0x3fca4bd4,
   0x3fcb6718, 0x82c0370d, 0x3fcb9f40, 0, 0x3fcaa428, 0x82018544, 0x3fcb9f10,
   0x3fcae028, 0x1c`); `regs[18]`(SAR)=0xa; `regs[19..20]` (EXCCAUSE/EXCVADDR)=
   `deadbeef` — но это **неинициализированные** поля (level-1 handler их не
   пишет, стек был STACK_COLOR), не реальный cause.
   ⇒ прерванный код: **только `SP`(a1)=deadbeef**, а `a0/a2..a15` валидны.
   Окно с «дырявым» SP (при валидных остальных регистрах) — не полный
   underflow-из-STACK_COLOR (тот дал бы мусор во всех a0..a3), а точечная
   порча `SP`. `A0=0x82c0386d` — **user-адрес** (return в atexit) ⇒ прерывание
   пришло в **USER-режиме**, а не в ядре (поправка к прежнему выводу «в ядре»).

   **Синтез (сузили до WINDOWBASE/PS_OWB mismatch, Вариант B):** задача стартует
   с `PS_OWB=0` («pretend call4'd из окна 0») и `PS_CALLINC(1)`, но
   `WINDOWBASE` **наследуется** от ядра (не 0). Первый же `retw`/`entry` в
   user-коде крутит окно от **неверного** базиса → окно «оживает» со смещённым
   `SP` (точечно STACK_COLOR), дальше `retw`/`callx` прыгает на `0xdeadbeef`.
   Фиксы Варианта B (`wsr WINDOWBASE` в C и в `_xtensa_context_restore`) уже
   откачены как ломающие диспетчер; нужна точка сброса окна в чистом asm-
   контексте (как в spill-цикле) перед `rfe` в задачу.

   **ПРИМИРЕНИЕ с «SPILL_ALL_WINDOWS затирает кадр» (предыдущая находка НЕ
   отменена):** `break 2,0` (WINDOWSTART==1<<WINDOWBASE) не срабатывает ⇒ spill
   корректно схлопывает `WINDOWSTART`, **но** overflow при spill пишет окно в
   `[callee_SP-16..-4]`, где `callee_SP` **смещён** (указывает внутрь кадра) —
   т.е. spill пишет **мимо** (в кадр) при корректном `WINDOWSTART`. Эти два
   факта НЕ противоречат друг другу. Итоговая цепочка:
   WINDOWBASE/PS_OWB mismatch → окно со смещённым `SP` → `SPILL_ALL_WINDOWS`
   разливает его в кадр (`regs[0..3]`=deadbeef) → возврат из syscall
   (`exception_exit`+`rfe`) восстанавливает `PS/PC/SP`=deadbeef → прыжок на
   `0xdeadbeef` → асинхронное PMS-violation.

   **Уточнение про PMS-violation (`esp32s3_isolation.c:204-208`):** PMS-violation
   **асинхронно** (в отличие от точных cache-attribute fault). `pms_violation_isr`
   решает user/kernel по `regs[REG_PS] & PS_UM`; т.к. `regs[PS]` уже `deadbeef`,
   бит PS_UM в мусоре **случайно =1** ⇒ лог «SIGSEGV (PMS) task init» — это
   **артефакт** коррапченного PS, а не признак user-режима. Реальный режим
   прерывания по этому дампу не определяется.

   **Открытый вопрос (записано как загадка):** дамп кадра `0x3fcb9d90` на
   `break 1,0` даёт `regs[3]`(SP)=deadbeef, хотя `a1`=0x3fcb9f60 ⇒ pre-interrupt
   SP должен быть `0x3fcb9f60` (кадр по `0x3fcb9d90` = SP−464). Т.е. `regs[3]`
   выглядит перезаписанным deadbeef'ом ДО spill — но между `exception_entry` и
   `break 1,0` код regs[0..3] не пишет. Вероятно, это кадр **предыдущего**
   syscall'а (gettid), уже испорченный его spill'ом, а не PMS-кадра; либо
   вложенное исключение. Требует single-step для точного разрешения.

   **ИТОГ верификации «бьётся ли WORLD1-underflow/overflow»:** временно сделал
   WORLD1-uf4-хук **безусловным** (`break 9,0`), плюс добавил WORLD1-**overflow**
   8/12-хуки (`break 11/12`, `extui+beqi` по scratch-`a0`=call[j-1].sp) — **ни
   один не сработал** до `break 1,0`. ⇒ **user-цепочка
   `_start→atexit→nxrmutex_lock→gettid` (4-5 окон) влезает в 16 окон БЕЗ
   window-underflow/overflow** (цепочка только вперёд, `retw` до syscall нет).
   Итого **НИ ОДИН window-exception (uf/of, WORLD0/WORLD1) не срабатывает** до
   краха. Т.е. SP/PS/PC=deadbeef портятся **НЕ** окнами — а прямым write или
   `rfe`/`exception_exit` при старте задачи из STACK_COLOR-кадра.

   **Уточнение режима прерывания:** `A0=0x82c0386d` — валидный **user**-return
   (в `atexit`), т.е. прерванный код был в **USER-режиме**, а не в ядре (поправка
   к прежнему «в ядре»; кадр всегда на ядровом стеке, это не признак режима).
   `pms_violation_isr` лог «SIGSEGV ... PC=deadbeef» — артефакт (PS_UM в
   deadbeef-мусоре случайно=1). Т.е. крах — в user-коде, до/на первом syscall.

   **ЗАДАЧА СТАРТУЕТ ЧИСТОЙ (GDB на user `_start` 0x42c03584):** `SP=0x3fcb9fc0`
   (валиден), `PS=0x50020` = `WOE|CALLINC(1)|UM` (валиден), `WINDOWBASE=4`,
   `WINDOWSTART=0x10` (=1<<4, **чисто, без битого бита**). ⇒ **старт задачи и
   WINDOWSTART-миф о «битом бите» НЕ виноваты** — порча происходит **позже**, в
   user-коде `_start→atexit→nxrmutex_lock→gettid`, при этом НИ ОДИН
   window-exception не срабатывает (цепочка 4-5 окон влезает в 16). Т.е. SP/PS/PC
   портит **прямой write** (или первый syscall entry/return) — требуется
   single-step user-цепочки или watchpoint на `a1`(SP) для точного места.

   **Локализация точки краха (hb на user-функции):** `_start`(0x42c03584,
   SP=0x3fcb9fc0) → `atexit`(0x42c0385c, SP=0x3fcb9fa0) → `atexit_register`
   (0x42c03704, SP=0x3fcb9f80) — все **чистые**; `nxrmutex_lock`(0x42c04b94)
   **НЕ достигается**. ⇒ крах в `atexit_register` до `nxrmutex_lock`, в
   `call8 task_get_info`(0x42c0370a) или null-чеках. `task_get_info` читает
   `[sp & ~0x1fff]` (TLS base = `0x3fcb8000`) — а там **все нули** (task_info =
   **NULL**). Т.е. TLS/task-info **не инициализирован** → `task_get_info` даёт
   NULL → `atexit_register` возвращает ERROR. Прерванный `SP=0x3fcb9f60`
   (= task_get_info после `entry a1,32`) ⇒ крах (прыжок на 0xdeadbeef) в
   `task_get_info`/его `retw.n`. Связь с прежним «TLS-чувствительностью»
   (§4.3): TLS_LOG2_MAXSTACK/TLS_ALIGNED меняют раскладку.

   **ТОЧКА ПАДЕНИЯ (hb на `pms_violation_isr` 0x4037592c, ПРОПУСТИВ break 1,0/0,0):**
   `pms_violation_isr(cpuint=94, context=0x3fcb9d90, arg=0)`. ⇒ **cpuint=94 =
   `ETS_CACHE_CORE0_ACS_INTR_SOURCE`** (кэш-монитор access-mask, а не MMU-entry
   `CACHE_IA`); **`context` = `0x3fcb9d90` — это ТОТ ЖЕ кадр, что ловит
   `break 1,0`** (ядерный стек; прежнее «0x3fca2990/интеррапт-стек» — артефакт
   глючного GDB-signature на чужом `break`, откачено). Регистры нарушения:
   `EXTMEM_CACHE_ILG_INT_ST`(0x600C40E4)=0 → **«PMS» (refused)**, не «MMU-entry»;
   `EXTMEM_CORE0_ACS_CACHE_INT_ST`(0x600C40F0) bit0 `IBUS_ACS_MSK_ICACHE` →
   **FETCH (инструкция)**, упёршийся в icache access-mask. Итог: код прыгнул на
   `0xdeadbeef`, instruction-fetch по нему запрещён кэш-монитором → PMS-irq.

   **TLS/task-info НЕ инициализирован (GDB + код):** `task_get_info`
   (libs/libc/tls/task_getinfo.c) = `tls_get_info()->tl_task`. В user-коде
   `tls_get_info()` = `TLS_INFO(up_getsp())` = `(sp & ~0x1fff)` (TLS_ALIGNED).
   Дамп `[0x3fcb8000]` (= `sp & ~0x1fff`) = **0 → `tl_task` = NULL**. Цепочка:
   `tls_init_info` (sched/tls/tls_initinfo.c:77) ставит `tl_task =
   tcb->group->tg_info`; `tg_info` ставится в `task_init_info`
   (sched/tls/task_initinfo.c:133) через `group_zalloc(group, sizeof(task_info_s))`
   (при `CONFIG_MM_KERNEL_HEAP`). ⇒ **`group_zalloc` не выделил `tg_info`** (или
   user-heap не готов) → `tl_task=NULL`. `atexit`(0x42c0385c) → `call8
   atexit_register`(0x42c0386a, ret=0x42c0386d=A0) → `call8 task_get_info` →
   NULL → `atexit_register` возвращает ERROR (null-чек). Т.е. цепочка «чистая»
   (нет краха в ней) — но `tg_info=NULL` и user-heap не готов указывают на
   корень в **инициализации user-heap** (крах-сообщение «Initialize the user
   heap» из §3). Связь прыжка на `0xdeadbeef` с этим — открытый вопрос.

   **`task_get_info.retw.n` (hb на 0x42c15bd4) ЧИСТ:** на возврате `a0=0x82c0370d`
   (return в atexit_register, валиден), `a1(sp)=0x3fcb9f40` (**валиден, НЕ
   deadbeef**), `a2=0` (NULL), `wb=11 ws=0xab0`. ⇒ **прыжок на `0xdeadbeef`
   происходит ПОСЛЕ возврата из `task_get_info`** (не в самом `retw.n`), и
   `SP` на этом участке ещё валиден. Первый вызов `task_get_info` идёт на
   `wb=11` (не из `atexit_register` на wb=7 — т.е. раньше его зовёт конструктор
   `exec_ctors`/иная функция). Порча `SP/PS/PC→deadbeef` — дальше по цепочке.

   **ИТОГ расследования (решено отложить, фикс не завершён).** Корень сужен
   жёстко: крах = **FETCH-violation по `0xdeadbeef`** (кэш-монитор
   `CACHE_CORE0_ACS`, cpuint=94, «PMS»/refused), прерванный код — `atexit`-цепочка
   с `SP/PS/PC=deadbeef` (STACK_COLOR) при валидном `A0`; старт задачи и все
   window-вектора (uf/of, WORLD0/WORLD1) **чисты**, окна не виноваты; `tl_task`/
   `tg_info` = NULL (user-heap/task-info не готов). Это специфично **windowed-ABI +
   WCL/PMS + user-heap в KERNEL-режиме** (раскладка-чувствительно). Граф пути
   краха — [`docs/crash_path.svg`](docs/crash_path.svg) (исходник `docs/crash_path.dot`).
   **Решение: KERNEL-режим отложен, переходим на PROTECTED** (`esp32s3-devkit:knsh`,
   `CONFIG_BUILD_PROTECTED=y`) — см. §7/§9.

   Исключено (проверено по одной причине за полную пересборку, не помогло):
   `--wrap=free`+`esp_kheap.c` (рекурсия heap_caps_free), `TLS_TASK_NELEM`
   (нужен Wi-Fi-адаптеру), RTC/TIMER (нужны), вырезка PSRAM (no-op),
   `ARCH_KERNEL_STACKSIZE`/`ARCH_INTERRUPTSTACK`/`IDLETHREAD_STACKSIZE` (не те
   стеки), наезд `.bss/.data` (`_sheap=0x3fca6010`, куча ~232 КБ до
   `0x3FCE0000`), перекрытие `.iram1/.dram0`. `-include esp_hal_heap.h` вообще
   **не применяется** (hal.mk `$(src)_CFLAGS` сломан — make-переменная не может
   содержать `/`), но Wi-Fi init всё равно проходит.

### Анализ памяти

- Код ядра исполняется **XIP из flash** (iROM 617 КБ), в SRAM только 69 КБ IRAM
  и 146 КБ `.data/.bss`.
- Ядровая куча = внутренняя SRAM от `_sheap` (~`0x3fcca600`) до
  `dram0_rtos_reserved_start` (`0x3FCE0000`) → **~86 КБ**.
- Wi-Fi драйверу нужно ~90–100+ КБ (PHY-калибровка, DMA-буферы RX/TX,
  структуры).
- PSRAM 8 МБ в KERNEL-режиме — это **page pool** (кучи пользовательских
  процессов); **DMA-буферы в PSRAM не бывают** (аппаратное ограничение).

## 5. Сделанные правки (Wi-Fi в KERNEL; вырезка PSRAM отключена)

Сохранены в `intercom/patches/`:

- **`nuttx-esp32s3-kernel-wifi.patch`** (11 файлов):
  - `libs/libc/tls/Kconfig` — разрешить `TLS_TASK_NELEM` в KERNEL (нужен
    `task_tls_*` для Wi-Fi-адаптера).
  - `esp32s3/Make.defs` — глобальный `-include esp_hal_heap.h` (чтобы
    `CONFIG_ESPRESSIF_*` доходили до HAL) + новый файл PSRAM-кучи.
  - `esp_hal_heap.h` — редирект `malloc/calloc/realloc/memalign/zalloc` →
    `heap_caps_*(MALLOC_CAP_SPIRAM)`.
  - `common/espressif/Make.defs` — подключение `esp_kheap.c` + `--wrap=free`
    (в KERNEL-режиме).
  - `esp_kheap.c` (новый) — `__wrap_free` → `heap_caps_free` (`--wrap=free`).
  - `esp_wireless.c` — PHY-калибровочные данные → `heap_caps_malloc(SPIRAM)`.
  - `esp32s3/Kconfig` — `select ARCH_HAVE_EXTRA_HEAPS if ARCH_ADDRENV`.
  - `esp32s3_kernel_psram.c/.h` (новые) — отдельная PSRAM-куча ядра.
  - `esp32s3_pgalloc.c` — page pool уменьшен до `CONFIG_ARCH_PGPOOL_SIZE`,
    регион PSRAM **выше** пула остаётся замапленным для ядра.
  - `esp32s3_extraheaps.c` — инициализация PSRAM-кучи.
- **`esp-hal-3rdparty-kernel-wifi.patch`**:
  - `nuttx/src/heap_caps.c` — маршрутизация non-DMA → PSRAM-куча, DMA → SRAM.

Конфиг-фрагмент **`intercom/configs/esp32s3-kernel-wifi.frag`** (сеть + Wi-Fi +
`CONFIG_PTHREAD_MUTEX_TYPES=y`, `CONFIG_MQ_MAXMSGSIZE=256`, RTC/TIMER, AMPDU=y).
Вырезка 2 МБ PSRAM под ядро (`CONFIG_ARCH_PGPOOL_SIZE=6225920`) **не нужна**:
инициализация Wi-Fi успешно проходит на внутренней SRAM (kmm, ~286 КБ свободных),
поэтому `CONFIG_ARCH_PGPOOL_SIZE` оставлен как в `kernel_oct` (`8323072`), а код
PSRAM-кучи (`esp32s3_kernel_psram.c`) остаётся dormant (no-op при size=0).

## 6. ENOMEM — решение

Причина найдена (см. §4): `CONFIG_PTHREAD_MUTEX_TYPES` не был задан →
`esp_recursive_mutex_create()` возвращал `NULL` → блоб сообщал `ESP_ERR_NO_MEM`.
Память и DMA-буферы ни при чём (0 отказов аллокаций). Фикс добавлен во фрагмент.

## 7. Что ещё не сделано

- **dropbear SSH** — ✅ сделано (2026-12-24): `ssh root@192.168.0.157` →
  NSH. См. §11.
- **BLE** — драйверы не включались (план: после Wi-Fi/dropbear).
- **Приложение `intercom`** (boost::asio, C++20) — исходник и CMake готовы,
  кросс-сборка boost 1.93.0 не начата.
- **libc++/exceptions/RTTI** — не включались (отложены до сборки приложения).
- **Разметка flash MCUboot/OTA** — ✅ реализована (вариант B — склеенный
  образ, ECDSA P-256). См. §17.

## 8. Деливераблы в репозитории (`intercom/`)

```
intercom/
├── STATUS.md                              ← этот файл
├── src/                                   # приложение intercom (NuttX-apps, симлинк в nuttx-apps)
│   ├── intercom_main.cxx                  # TCP-echo: C++20 + boost::asio + корутины
│   ├── Kconfig                            # EXAMPLES_INTERCOM
│   ├── Make.defs                          # регистрация в CONFIGURED_APPS
│   ├── Makefile                           # MAINSRC + boost include + флаги asio
│   └── .gitignore                         # build-артефакты (пишутся через симлинк)
├── configs/esp32s3-kernel-wifi.frag       # фрагмент .config (KERNEL: сеть + Wi-Fi + PSRAM)
├── configs/esp32s3-n32r8v.frag            # фрагмент .config (плата N32R8V: flash/PSRAM octal + Simple Boot)
├── patches/
│   ├── README.md
│   ├── nuttx-esp32s3-kernel-wifi.patch
│   ├── esp-hal-3rdparty-kernel-wifi.patch
│   ├── nuttx-esp32s3-protected-psram-user-heap.patch
│   ├── nuttx-esp32s3-wlan-rx-done-usefree.patch
│   └── esp-hal-3rdparty-protected-psram-heapcaps.patch
├── scripts/build-nuttx-esp32s3.sh         # оркестратор (использует lib/bash)
└── lib/bash/packages/
    ├── nuttx.include.sh
    └── boost.include.sh
```

## 9. Следующие шаги (PROTECTED-режим)

**KERNEL-режим отложен** (корень `PC=0xdeadbeef` в §4.3). Переход на PROTECTED
**выполнен**: NSH загружается (см. ниже ✅). Дальше — Wi-Fi/BLE/dropbear/intercom.

1. ✅ Откатить дебаг-инструментацию в `/opt/src/nuttx` (window-хуки, `break 0/1/2`,
   world1-хуки) — только дебаг-файлы.
2. ✅ `./tools/configure.sh esp32s3-devkit:ksta_softap` (`CONFIG_BUILD_PROTECTED=y`,
   Wi-Fi STA+SoftAP + сетевой стек уже включены).
3. ✅ Собрать+прошить PROTECTED+NSH, проверить `nsh>` — **работает** (2026-12-20).
4. ✅ Wi-Fi STA работает (ksta_softap уже несёт Wi-Fi; поверх — фрагмент платы
   `esp32s3-n32r8v.frag` + патчи `psram-user-heap` и `wlan-rx-done-usefree`).
   Дальше: C++ (LIBCXX/LIBCXXABI/EXCEPTION/RTTI/TLS) + BLE + dropbear — отдельным
   фрагментом `esp32s3-ble-cxx-dropbear.frag`.
5. Далее по `target.txt` (Фазы 1–5): NSH → Wi-Fi STA + BLE → dropbear → intercom
   (C++20/boost::asio) → интеграция (LittleFS, автозапуск).

### Wi-Fi STA в PROTECTED — прогресс и найденные проблемы (2026-12-20)

- **Сборка ✅**: базис `ksta_softap` (PROTECTED + Wi-Fi STA+SoftAP + сетевой стек)
  + фрагмент платы `esp32s3-n32r8v.frag` компилируется/линкуется. (Раньше, на
  подходе `knsh` + `esp32s3-protected-wifi.frag`, требовались `KERNEL_IMAGE_SIZE=
  0x100000` + `KERNEL_RAM_SIZE=0x30000` — knsh задаёт 0x80000/0x10000, KDROM/KDRAM
  переполнялись; на ksta_softap эти значения уже в дефолте.)
- **Драйвер инициализируется ✅**: `wlan0` UP, MAC `68:b6:b3:3d:15:08`,
  `wapi` работает, `ifconfig`/`free` отвечают.
- **✅ PSRAM = user heap (8 МБ)**: hang PSRAM+Wi-Fi был вызван KERNEL-наработками
  (`--wrap=free`/`esp_kheap.c`, `esp32s3_kernel_psram.c`, `phy_malloc→SPIRAM` в
  `esp_wireless.c`). После их полного отката Wi-Fi и PSRAM работают вместе.
  Реализация `SPIRAM_USER_HEAP` дописана в `esp32s3_allocateheap.c` (патч
  `nuttx-esp32s3-protected-psram-user-heap.patch`): в PROTECTED-ветке
  `up_allocate_heap` при `SPIRAM_USER_HEAP` user-куча = диапазон
  `esp_spiram_allocable_vaddr_*()`. `free` → `Umem` ~8 388 604 Б (~8 МБ), `Kmem`
  ~100 КБ. WC/PMS для PSRAM в PROTECTED не программируются (PSRAM открыт обоим
  мирам), поэтому доп. настройка изоляции не нужна.
- **✅ Cross-heap free (исправлен)**: mbedtls `esp_mem.c` (ветка `#else` без
  `CONFIG_MBEDTLS_*_MEM_ALLOC`) аллоцирует через `calloc()` в user-heap
  (PSRAM 8 МБ), а освобождает через `heap_caps_free()` (kernel-heap check).
  Это **штатный** cross-heap free для PROTECTED (kernel SRAM ~100 КБ мала для
  WPA-handshake, переводить mbedtls на kernel heap нельзя). `heap_caps_free`
  корректно роутит не-kernel указатель в `free()` (память не теряется), но
  раньше шумно логировал `LOG_ERR`. Фикс — убран лог в `heap_caps.c`
  (патч `esp-hal-3rdparty-protected-psram-heapcaps.patch`, заменил
  `…-crossheap-log.patch`). Флуд = 0.
  ⚠️ Роут non-DMA в `heap_caps_malloc/calloc` в user-heap/PSRAM даёт boot-loop
  (`RTCWDT_RTC_RST`) — буферы Wi-Fi/PHY, требующие SRAM, попадают в PSRAM.
  Плюс `SPIRAM_MEMTEST` (write/read 8 МБ на 40 МГц) превышает таймаут
  RTC-вотчдога → boot-loop: отключить MEMTEST + `SPIRAM_SPEED_80M`.
- **🔴 SIGSEGV при DHCP (`renew wlan0`) — upstream-баг, НЕ наша регрессия.**
  Корень локализован точно (JTAG + программная инструментация fault-хендлера,
  2026-12-24, см. ниже). После `wapi psk`/`essid` (STA connect с флудом
  cross-heap) `renew` (DHCP) даёт `esp32s3_userfault_abort: SIGSEGV task wifi:
  EXCCAUSE=28 EXCVADDR=0 PC=4207b7f0` = `iob_add_queue`. **EXCCAUSE 28 =
  LoadProhibited** (не LoadStoreError). Краш — в цикле обхода цепочки
  `iob_add_queue+0x24` (`l32i.n a11,a8,0`) при `A8=0` (NULL). Не связан с
  mbedtls/heap/PSRAM. Детальный разбор — подраздел «Корень SIGSEGV iob_add_queue».
  `wifi`-задача — kernel-thread в user world (world 1, `PS.UM=1`), поэтому
  kernel `syslog`/`_err`-хуки в `iob_add_queue` не выводят; `SCHED_BACKTRACE`/
  `DEBUG_ASSERTIONS`/`ALLSYMS` ломают ранний boot (чувствительность к раскладке,
  как в KERNEL §4.3).

### Чистый эксперимент `ksta_softap` (✅ 2026-12-24): воспроизведено на vanilla master

**Цель:** проверить, воспроизводится ли SIGSEGV `iob_add_queue` без наших
патчей (PSRAM-user-heap и heapcaps) и без PSRAM. Итог: **воспроизводится** →
это баг апстрима (регрессия в PROTECTED-нетворкинге), а не следствие наших
правок.

- **База:** nuttx master `1cc0cbb740`, конфиг `esp32s3-devkit:ksta_softap` +
  board `WROOM2N32R8V` + `FLASH_MODE_OCT` + `SIMPLE_BOOT=y` + `KERNEL_OFFSET=0x0`.
  Тулчейн только `xtensa-esp-elf-14.2.0_20241119`.
- **Link error `_data_start/_data_end`** (Simple Boot + PROTECTED): `bootloader_esp32s3.o`
  (`bootloader_init`, `assert(&_data_start <= &_data_end)`) требует символы,
  определённые только в FLAT-линкере `esp32s3_sections.ld` (PROTECTED-ветка
  `Make.defs` подключает лишь `protected_memory.ld`+`kernel-space.ld`). `assert`
  активен только при `!NDEBUG`. Обход — **`CONFIG_NDEBUG=y`** (конфиг, не кодовый
  патч); esp-hal-3rdparty не отслеживает CFLAGS → нужен полный `make clean`.
- **Результат:** `nsh>` грузится, `Octal Flash Mode Enabled`, `free`/`ifconfig`/
  `ifup wlan0`/`wapi psk`/`wapi essid` OK. STA ассоциируется (флуд cross-heap —
  штатно, лог подавляется только нашим патчем). **`renew wlan0` → тот же SIGSEGV
  `iob_add_queue` (EXCCAUSE=28, PC=4207b7f0, null `qh_tail`)** — без PSRAM и без
  наших патчей. ⇒ upstream-баг в RX-пути `wlan_rx_done`/`iob_add_queue`.

### Корень SIGSEGV `iob_add_queue` (✅ локализован 2026-12-24)

Диагностика **JTAG + OpenOCD + gdb** развёрнута в `/tmp/opencode/jtag/`:
- OpenOCD: `/tmp/opencode/jtag/openocd-esp32/bin/openocd` (`esp32s3-builtin.cfg`).
- gdb: `/tmp/opencode/jtag/xtensa-esp-elf-gdb/bin/xtensa-esp32s3-elf-gdb`.
- Адаптер `303a:1001` (встроенный USB-JTAG).
- ⚠️ `monitor reset halt` через встроенный USB-JTAG **сбрасывает сам USB-JTAG
  периферию чипа** (ресет → ре-энумерация `LIBUSB_ERROR_PIPE`) — gdb рвётся на
  `continue`. Обход: **программная инструментация** `esp32s3_userfault_abort`
  (печать `A0/A2/A3/A8/A9` + содержимого очереди через `_alert`), т.к. serial
  надёжен. После снятия дампа инструментация откачена.

**Дамп краха (instrumented fault-хендлер):**
```
SIGSEGV task wifi: EXCCAUSE=28 EXCVADDR=0 PC=4207b848 A0=8202f2c9
                   A2=3fca8bf0 A3=3fcabf68 A8=0 A9=3fca8bf0
  iobq[3fcabf68]: qh_head=3fca8d98 qh_tail=3fca8d98
  head->io_flink=0  tail->io_flink=0  iob(A2)->io_flink=1
```
Разбор:
- **PC** = `iob_add_queue+0x24` (`l32i.n a11,a8,0`) — цикл `while
  (!IOB_FLAG_TEST(tail, IOB_CHAIN_END)) tail = IOB_LINK_GET(tail)`.
- **A0 = 0x8202f2c9 → 0x4202f2c9 = `wlan_rx_done`** (`esp_wlan_netdev.c`), бит 30
  накручен из-за user-world-взгляда на flash. ⇒ caller — **RX-путь**, не TX.
- **A3 (iobq) = 0x3fcabf68** = `netdev_rx_queue` (RX-очередь lower-half, НЕ `d_txq`).
- **qh_head = qh_tail = 0x3fca8d98** (один элемент), но **`head->io_flink = 0`** —
  нет флага `IOB_CHAIN_END` и нет ссылки. Добавляемый буфер `A2=0x3fca8bf0`
  корректен (`io_flink=1` = `CHAIN_END`).
- Цикл: `tail = qh_tail = 0x3fca8d98` → `IOB_FLAG_TEST` = 0 (нет флага) →
  `tail = IOB_LINK_GET = io_flink & ~3 = 0` → чтение `[0]` → **LoadProhibited**.

**Настоящий механизм (уточнён 2026-12-24, после отброса гипотез о гонке):**
это **use-after-free**, а не гонка и не «user world». В `wlan_rx_done`
(`esp_wlan_netdev.c`):

1. `netpkt_copyin()` (= `iob_trycopyin` → `iob_copyin_internal`) на успехе
   возвращает **`total` — число скопированных байт (положительное)**, а не `OK`.
2. После `netpkt_add_queue()` стоит `if (ret != OK) goto out;` — при положительном
   `ret` это срабатывает, и дальше `if (ret != OK && pkt != NULL) netpkt_free(...)`
   **освобождает пакет, который только что был добавлен в `netdev_rx_queue`**.
3. Освобождённый буфер уходит в пул, его `io_flink` обнуляется при следующей
   аллокации, а `qh_head/qh_tail` остаются висячими → следующий `iob_add_queue`
   обходит freed-буфер по `io_flink=0` → LoadProhibited.

Подтверждено кольцевым буфером `iob_alloc`/`iob_free` в SRAM (dump из
fault-хендлера, т.к. из PS.UM=1 ни syslog, ни прямой UART не печатают):
`ALLOC 3fcaa598 → RXADD(io_flink=1) → FREE 3fcaa598 (caller=netpkt_free) →
RXADD(head=3fcaa598, io_flink=0) → crash`.

**История:** коммит `2e39707f3a` (Espressif, сен-2025) уже чинил `if (ret != OK)`
→ `if (ret < 0)`, но только проверку copyin. После refactor'а `netpkt_tryadd_queue`
(возвращал результат) → `netpkt_add_queue` (void), **после** add снова появился
висячий `if (ret != OK)`, который и освобождает пакет.

**Фикс (✅ применён, патч `nuttx-esp32s3-wlan-rx-done-usefree.patch`):**
в `wlan_rx_done` после успешного `netpkt_add_queue` — `ret = OK` (нормализация
положительного возврата copyin), а `if (ret != OK && pkt != NULL)` →
`if (ret < 0 && pkt != NULL)` (free только при реальной ошибке copyin).

**Результат (✅ 2026-12-24):** `renew wlan0` не падает (SIGSEGV=0), DHCP выдаёт
реальный лиз `inet addr:192.168.0.157 / DRaddr:192.168.0.1 / Mask:255.255.255.0`
(заменил статический дефолт `10.0.0.2`), `ping 192.168.0.1` — 3/3 (time 0–10 мс).
Wi-Fi STA работает. (Косметика: `wapi show` отдаёт `Flag: WAPI_ESSID_OFF` даже при
установленном соединении — недочёт геттера `esp_wifi_sta_essid`, не влияет.)

**Следующий шаг (Wi-Fi):** ping до `10.0.0.1`, затем BLE / libc++ / dropbear.

### PROTECTED+NSH — что сделано (✅ 2026-12-20)

- **Базис** `esp32s3-devkit:knsh`, board-вариант сменён на
  `ARCH_CHIP_ESP32S3WROOM2N32R8V` (32 МБ octal flash + 8 МБ octal PSRAM).
- **Flash/PSRAM**: `ESP32S3_FLASH_MODE_OCT`, `ESP32S3_SPIRAM`,
  `ESP32S3_SPIRAM_MODE_OCT` (см. `configs/esp32s3-n32r8v.frag`).
- **Boot**: форсирован **Simple Boot** (`ESPRESSIF_SIMPLE_BOOT=y`,
  `ESP32S3_APP_FORMAT_LEGACY=n`) — `knsh` по умолчанию включает LEGACY
  (`default y if BUILD_PROTECTED`), что требует ESP-IDF bootloader. Проект
  исторически использует Simple Boot (STATUS §7 «пока Simple Boot»), поэтому
  bootloader не нужен: прошивка = `0x0 nuttx.bin` + `0x80000 nuttx_user.bin`.
- **Сборка PROTECTED — один `make`** (2PASS: kernel + user-образ). Цепочка
  `export → import → mkromfsimg` — только для KERNEL, в PROTECTED не нужна
  (и не работает: `make import` в apps ломается на `-T$(LDNAME)` со
  списком linker-скриптов и на дубликатах `g_builtin_count`).
- **`kconfig-merge` отсутствует** (kconfig-frontends не установлен, root для apt
  нет). PROTECTED-сборка вызывает его в `prebuild` (`tools/esp32s3/Config.mk`)
  для подстановки `CONFIG_NUTTX_USERSPACE`. Сделан стаб
  `/opt/src/host-tools/bin/kconfig-merge` (мержит `CONFIG_NUTTX_USERSPACE=…` в
  `.config`).
- **Итог**: `nsh>` отвечает, `uname -a` → `NuttX 13.1.1 … esp32s3-devkit`,
  `free` → Umem ~281 КБ + Kmem ~49 КБ, `ps` → Idle_Task/init_main/sh.
  Лог ROM-bootloader содержит «Octal Flash Mode Enabled» и
  «SHA-256 comparison failed … Attempting to boot anyway» — последнее
  штатно для Simple Boot (`--ram-only-header`, SHA-дайджест не добавляется).

### Инструменты навигации по исходникам

- ✅ `cscope` (база 115 МБ) и `ctags` (956k тегов) — сгенерированы в `/opt/src/nuttx`.
- ✅ apt-пакеты установлены: `cscope universal-ctags cflow graphviz clangd ripgrep`.
- ⚠️ `compile_commands.json` — `compiledb` даёт 0 записей (NuttX скрывает команды
  `$(Q)`); `make -n -B V=1` выдаёт в основном `-M`-зависимости. Для clangd нужен
  отдельный парсер реальных `-c`-команд (V=1 полной сборки). Не блокер — флаги
  известны через `V=1`.

## 10. Ключевые технические факты (справочно)

- Код ядра — XIP из flash; ограничение — **данные** во внутренней SRAM (~416 КБ
  всего, ~86 КБ свободно под кучу).
- DMA ESP32-S3 не работает с PSRAM → DMA-буферы Wi-Fi только во внутренней SRAM.
- В KERNEL-режиме PSRAM = page pool; вырезка 2 МБ PSRAM под ядро (Вариант B)
  оказалась **не нужна** — Wi-Fi инициализируется на внутренней SRAM (kmm),
  `CONFIG_ARCH_PGPOOL_SIZE` оставлен полным (`8323072`), код PSRAM-кучи dormant.
- `ESP32S3_SPIRAM_COMMON_HEAP` в NuttX **запрещён** с Wi-Fi (`!ESPRESSIF_WIFI`)
  — именно из-за DMA; поэтому сделана отдельная куча + маршрутизация по
  капабилити.
- `free` нельзя редиректить макросом (`m->free(m)` в wpa_supplicant) → сделан
  `--wrap=free`.
- Сброс платы для чтения лога: `DTR=False` (норм. загрузка) + импульс `RTS`
  (EN); прошивка — `sg dialout -c "make flash ESPTOOL_PORT=/dev/ttyUSB0"`.

## 11. dropbear SSH (✅ 2026-12-24)

**Результат:** `ssh root@192.168.0.157` → пароль → NSH (`uname -a` отвечает).
Баннер `SSH-2.0-dropbear_2026.91`, KEX curve25519, cipher chacha20-poly1305 /
aes128-ctr, MAC hmac-sha2-256. dropbear-процесс живёт в `nuttx_user.bin`
(NSH-builtin), драйверы (`/dev/crypto`, PTY, `/dev/urandom`) — в `nuttx.bin`.

**Конфиг** — фрагмент `configs/esp32s3-dropbear.frag` (применяется как
`NUTTX_CONFIG_FRAGMENT`). Помимо очевидных зависимостей
(`PSEUDOTERM`, `DEV_URANDOM`, `CRYPTO_*`, `FSUTILS_PASSWD`, `NETUTILS_CODECS`/
`CODECS_BASE64`, `LIBC_GAISTRERROR`, `NETUTILS_DROPBEAR`, `NSH_DROPBEAR`) —
четыре неочевидных фикса:

- **`CONFIG_ARCH_SETJMP_H=y`** — `setjmp`/`longjmp`. С `=n` NuttX полагается на
  libc тулчейна (newlib), которая **не** линкуется в user-образ → undefined
  reference. Включает собственную реализацию xtensa
  (`libs/libc/machine/xtensa/arch_setjmp.S`).
- **`CONFIG_FS_LINKS=y`** — `link()` (gensignkey.c, атомарная установка
  host-key); гейтится `CONFIG_FS_LINKS` (syscall proxy `PROXY_link.c`).
- **`# CONFIG_TLS_ALIGNED is not set`** — ключевой фикс. `TLS_ALIGNED` (default
  `BUILD_PROTECTED`) хранит TLS-инфо в начале стека, выровненного по
  `2^TLS_LOG2_MAXSTACK` (=8КБ), и `task_init`/`pthread_create` отклоняют стек
  `> TLS_MAXSTACK` с **EINVAL**. dropbear (стек 64КБ) и scp (32КБ) падали с
  `command not found` (реальная причина — EINVAL от spawn). Глобально поднять
  `TLS_LOG2_MAXSTACK` нельзя — выравнивание касается и ядерных стеков
  (~100КБ SRAM, не влезут → hang до NSH). Отключение `TLS_ALIGNED` переводит
  на unaligned TLS (через syscall); `TLS_TASK_NELEM` (нужен Wi-Fi) не зависит.
- **`CONFIG_FS_TMPFS=y`** — writable `/tmp` (tmpfs в PSRAM) под host-key;
  без него dropbear не может создать `/tmp/dropbear_ecdsa_host_key`.

**Board-фрагмент** (`esp32s3-n32r8v.frag`): добавлен **`CONFIG_NDEBUG=y`** —
обход link-ошибки `_data_start`/`_data_end` (`bootloader_esp32s3.o` содержит
`assert(&_data_start <= &_data_end)`; assert активен только при `!NDEBUG`).

**Host-key/пароль:** ECDSA host-key генерится на лету в `/tmp` (tmpfs) —
пересоздаётся каждый boot → для клиента `ssh -o StrictHostKeyChecking=no -o
UserKnownHostsFile=/dev/null`. Пароль `root` хэшируется на этапе сборки в
`/etc/passwd` (`BOARD_ETC_ROMFS_PASSWD_ENABLE`, PBKDF2-HMAC-SHA256). Порт 22.

**Не авто-стартует:** сеть инициализируется вручную (`ifup`/`wapi`/`renew`),
поэтому dropbear запускается после Wi-Fi вручную (`dropbear &`). Авто-старт
по Wi-Fi-up — следующий шаг (rcS-скрипт).

**Правки сборочного скрипта:** `nuttx_apply_esp_hal_patches` теперь применяет
только `esp-hal-3rdparty-protected-*.patch` (старый `…-kernel-wifi.patch` для
KERNEL-режима конфликтовал с psram-heapcaps). Плюс стаб host-инструмента
`/opt/src/host-tools/bin/kconfig-tweak` (`sethost.sh` требует его, kconfig-
frontends не установлен) — аналог уже имеющегося стаба `kconfig-merge`.

## 12. Wi-Fi + SSH автозапуск, креды на writable-флешке (✅ 2026-12-24)

**Результат:** холодный boot **без единой ручной команды** → Wi-Fi STA
ассоциируется (креды из `/data/wapi.conf`) → DHCP `192.168.0.157` → dropbear
на `:22` → `ssh root@...` работает. Креды Wi-Fi и host-key SSH лежат на
LittleFS (`/data`), а **не** в конфиге/коммите.

**Writable-флешка `/data`** (фрагмент `esp32s3-storage.frag`):
`CONFIG_ESP32S3_SPIFLASH_LITTLEFS=y` — auto-bringup монтирует LittleFS на
`/data` поверх storage-MTD (1 МБ @ `0x200000`) через `board_spiflash_init()`
(`setup_littlefs`, с `forceformat` на первое монтирование). Там лежат:
`wapi.conf` (креды) и `dropbear_ecdsa_host_key` (переживает reboot — больше
не нужен `StrictHostKeyChecking=no`).

**Загрузка кредов из файла** (фрагмент `esp32s3-wifi.frag`):
`CONFIG_WIRELESS_WAPI_INITCONF=y` (команды `wapi reconnect`/`save_config`,
JSON через cJSON) + `CONFIG_NETINIT_NETLOCAL=y` (netinit — только локально,
сеть поднимается скриптом). Первичная настройка один раз:
`wapi essid`+`wapi psk`+`wapi save_config` → пишет `/data/wapi.conf`.

**Формат `/data/wapi.conf`** (JSON, по одному объекту на интерфейс):
```json
{"wlan0":{"mode":2,"auth":8,"cmode":8,"alg":3,"ssid":"<SSID>","bssid":"<AP-MAC>","psk":"<PSK>"}}
```
Поля (маппятся в `struct wpa_wconfig_s`, `apps/include/wireless/wapi.h`):

| Поле | Тип | Значение | Что это |
|---|---|---|---|
| `mode` | int | 2 | `sta_mode`, `IW_MODE_INFRA` (Infrastructure) |
| `auth` | int | 8 | `auth_wpa`, битовая маска `IW_AUTH_WPA_VERSION_*`: WPA=2, WPA2=4, WPA3=8 |
| `cmode` | int | 8 | `cipher_mode`, `IW_AUTH_CIPHER_CCMP` |
| `alg` | int | 3 | `alg`, `WPA_ALG_CCMP` |
| `ssid` | str | `<SSID>` | имя сети |
| `bssid` | str | `<AP-MAC>` | MAC точки (заполняется после ассоциации) |
| `psk` | str | `<PSK>` | пароль (plaintext — файл лежит на writable-флешке, не в git) |

Пишется `wapi save_config wlan0`, читается `wapi reconnect wlan0`
(`wapi_load_config` → `wpa_driver_wext_associate`).

**Автозапуск — два патча:**
- `nuttx-esp32s3-autowifi-initrc.patch`: `init.rc` `service console sh` →
  `nsh`. Иначе boot запускает `sh` (`sh_main`→`nsh_system_ctty`), который
  **не** вызывает `nsh_initialize` → rcS не выполняется (выяснено: rcS молча
  не запускался, wlan0 оставался DOWN).
- `nuttx-esp32s3-autowifi-rcs.patch`: в rcS при `NETINIT_NETLOCAL` —
  `ifup wlan0` + `wapi reconnect wlan0` + `renew wlan0` + `dropbear &`.

**LittleFS фикс:** `nuttx-esp32s3-littlefs-strchrnul.patch` — `strchrnul()`
нет в ESP32-S3 ROM, а arch выбирает `LIBC_PREVENT_STRCHRNUL_KERNEL` (ждёт
ROM-версию) → undefined reference в `lfs_vfs.c`. Заменён ручным сканом.

**dropbear host-key** перенесён с `/tmp` (tmpfs) на `/data` (персистентный);
`CONFIG_NETUTILS_DROPBEAR_HOSTKEY_PATH="/data/dropbear_ecdsa_host_key"`.

**Сборочный скрипт:** `nuttx_configure_protected` применяет список фрагментов
(`NUTTX_CONFIG_FRAGMENT` — пробел-разделённый: `storage wifi dropbear`).

## 13. SSH по ed25519-ключу, пароль отключён (✅ 2026-12-24)

**Результат:** `ssh -i ~/.ssh/intercom root@192.168.0.157` → NSH без пароля;
`ssh root@...` без ключа → `Permission denied (publickey)` (парольная
аутентификация отключена на этапе компиляции).

**Патч `nuttx-apps-dropbear-pubkey.patch`** (nuttx-apps):
- `localoptions.h`: `DROPBEAR_SVR_PUBKEY_AUTH=1`, `DROPBEAR_SVR_PASSWORD_AUTH=0`,
  `DROPBEAR_ED25519=1`.
- `Makefile`: в CSRCS добавлены `ed25519.c`, `gened25519.c`, `svr-authpubkey.c`
  (порт не компилировал их — undefined `svr_auth_pubkey`/`gen_ed25519_priv_key`).
- `nuttx_auth.c`: `dropbear_getpwnam/getpwuid` → делегируют в NuttX `getpwnam`
  (читает `/etc/passwd` через `CONFIG_LIBC_PASSWD_FILE`) — реальный uid/home
  каждого юзера; `dropbear_nshsession.c`: `setgid`+`setuid` перед NSH-сессией.

**Права authorized_keys — штатно (без заглушки).** Включены
`CONFIG_SCHED_USER_IDENTITY` + `PSEUDOFS_ATTRIBUTES` + `FS_PERMISSION`
(`FS_LITTLEFS_ATTR_UPDATE` уже y) → LittleFS хранит mode/uid/gid в custom-атрибутах,
NSH `chmod` работает. dropbear проверяет права штатным `checkpubkeyperms`:
`chmod 700 /data/home/intercom{,.ssh}` + `chmod 600 authorized_keys` → вход по
ключу ок; при 777 — `Permission denied (publickey)` (проверено). Заглушка
`patch/0005-skip-pubkey-perm-check` **откачена**.

**Ключ/каталог:** у каждого юзера свой home + свой `authorized_keys` (см. §14).
Первичная загрузка ключа — по UART:
`echo "<pubkey>" > <home>/.ssh/authorized_keys`. Для этого `CONFIG_LINE_MAX=256`
(ed25519-ключ 97 симв. > дефолтных 80 — NSH режет строку).

**Грабли по пути:** `-A` в dropbear — опция `DROPBEAR_PLUGIN` (не
authorized_keys_dir); путь задаётся только через `pw_dir`. `ssh-copy-id` не
работает (NSH не умеет `;`/`&&`/`~`/`umask`) — ключ грузим `echo`/UART. `echo`
с кавычками ломается в NSH → писать без кавычек (3 аргумента). Объекты dropbear
не пересобираются при правке `localoptions.h` (нет dependency) → после правки
нужен `find netutils/dropbear -name '*.o' -delete` + `make`.

**Хост-ключи:** `~/.ssh/intercom` (юзер intercom) и `~/.ssh/intercom_root`
(юзер root), ed25519 без passphrase.

## 14. Отдельные пользователи SSH (✅ 2026-12-25)

**Результат:** два юзера с раздельными ключами, home и привилегиями:

| Юзер | uid/gid | home | ключ |
|---|---|---|---|
| `root` | 0/0 | `/data/home/root` | `~/.ssh/intercom_root` |
| `intercom` | 1000/1000 | `/data/home/intercom` | `~/.ssh/intercom` |

`ssh -i <ключ> <user>@ip` работает для обоих; чужой ключ — `Permission denied
(publickey)`. setuid работает: из-под intercom `ls /data/home/root` →
`opendir failed: 13` (EACCES), из-под root — ок.

**Механизм:**
- `/etc/passwd` — статический файл (патч `nuttx-esp32s3-multiuser-passwd.patch`:
  файл `boards/.../esp32s3-devkit/src/etc/passwd` + `RCRAWS` в Make.defs), не
  mkpasswd, пароли `x` (парольная аутентификация отключена).
- `CONFIG_LIBC_PASSWD_FILE=y` + `PATH="/etc/passwd"` → NuttX `getpwnam` читает
  passwd; `dropbear_getpwnam` делегирует в него (реальный uid/home).
- `DROPBEAR_SVR_MULTIUSER=1` (вытекает из `SCHED_USER_IDENTITY`): dropbear читает
  `authorized_keys` через `seteuid(pw_uid)` — **от имени юзера**, поэтому
  `authorized_keys`+`.ssh`+home должны принадлежать юзеру (не root).
- `dropbear_nshsession.c`: `setgid`+`setuid` перед `nsh_session`.

**Грабли:**
- В NuttX `fs_checkmode` **нет root-обхода** для user-потоков → демон (euid=0)
  не читает файлы, принадлежащие uid 1000. Отсюда: с `MULTIUSER=1`
  `authorized_keys` читается через `seteuid` юзером → файл должен быть
  **chown юзеру**, а не root (иначе `Permission denied`).
- Права: `chown 1000:1000 /data/home/intercom{,.ssh,/authorized_keys}` +
  `chmod 700/700/600`. Для root аналогично с uid 0.

## 15. Приложение intercom (✅ 2026-12-25)

**Результат:** builtin-приложение `intercom` (C++20 + boost::asio + корутины)
собирается, линкуется и работает: TCP echo на `:9000`, проверено текстом и
бинарём (до 64 КБ), `ssh`/NSH не затронуты. OOT-ELF/`exec` сознательно отложен
(нужен свой генератор user-space symtab — см. ниже).

**Стек:** LLVM libc++ 21.1.8 + libc++abi + exceptions + RTTI + TLS, GCC 14.2
(`-std=gnu++20 -fcoroutines`), boost 1.93 header-only (asio + system).

**Файлы:**
- `configs/esp32s3-cxx.frag` — C++-рантайм + `EXAMPLES_INTERCOM=y`
  (`HAVE_CXX`, `LIBCXX`, `LIBCXXABI`, `CXX_EXCEPTION`, `CXX_RTTI`,
  `TLS_NELEM=8`, `LIBC_MAX_EXITFUNS=8`). Добавлен в `NUTTX_CONFIG_FRAGMENT`.
- `src/` — приложение `intercom` (Kconfig/Make.defs/Makefile/intercom_main.cxx),
  в `nuttx-apps` кладётся **симлинк** `examples/intercom -> src`
  (`nuttx_link_intercom_app`), не патч. Корутины используют `try/catch`
  (исключения работают). Boost-путь — переменная `NUTTX_BOOST_INCDIR`.
- `patches/nuttx-xtensa-cxx-exception-ehframe.patch` — починка C++-исключений
  на Xtensa (см. ниже).

**Грабли (Xtensa + NuttX), всё решено:**
- **`thread_local` → нативный TLS (THREADPTR) ≠ emutls.** GNU-тулчейн
  xtensa генерит нативный TLS (`rur.threadptr`), а NuttX в PROTECTED user-образе
  использует emutls (`CONFIG_TLS_EMUTLS`, без `CONFIG_SCHED_THREAD_LOCAL`),
  поэтому THREADPTR=0 → SIGSEGV на `threadptr+0x8`. Boost.Asio использует
  `thread_local` (`keyword_tss_ptr`) по умолчанию. Решение: `-DBOOST_ASIO_DISABLE_THREAD_KEYWORD_EXTENSION`
  (asio → `posix_tss_ptr` = pthread-ключи).
- **`pthread_key_create` лимитируется `CONFIG_TLS_NELEM`** (итерирует
  `ta_tlsdtor[CONFIG_TLS_NELEM]`). При `TLS_NELEM=1` повторный ключ даёт EAGAIN →
  исключение на этапе статической инициализации → крэш анвиндера. Решение:
  `CONFIG_TLS_NELEM=8`.
- **`CONFIG_SCHED_THREAD_LOCAL` НЕ подходит** (нативный TLS): `user-space.ld`
  (PROTECTED user-образ) не содержит TLS-секций `.tdata/.tbss/_thread_local_start`,
  они есть только в `esp32s3_sections.ld` (FLAT) и `kernel-space.ld` (ядро).
- **Исключения не работали — `.eh_frame` не регистрировался в анвиндере.**
  NuttX не линкует `crtbegin.o`/`crtend.o` (которые в штатном GCC вызывают
  `__register_frame_info_bases`), поэтому `_Unwind_Find_FDE()` возвращал NULL →
  крэш `uw_update_context_1` (`context->ra == 0`, `EXCVADDR=-12`). Решение
  (`nuttx-xtensa-cxx-exception-ehframe.patch`): отдельная выходная секция
  `.eh_frame` (линкер делает CIE-merge/FDE-sort, чего не делает при свёртке в
  `.rodata`) + символы `__EH_FRAME_BEGIN__`/`__EH_FRAME_END__` в `user-space.ld`
  + вызов `__register_frame(__EH_FRAME_BEGIN__)` в `lib_cxx_initialize`
  (под `CONFIG_CXX_EXCEPTION && !__KERNEL__`). Промежуточные грабли: свёртка
  `.eh_frame` в `.rodata` → крэш `strlen(garbage)` (парсинг augmentation);
  `KEEP`+символы в `kernel-space.ld` → крэш ядра `nxsem_post_slow` (ядру C++-фреймы
  не нужны — откачено).
- **`MAINSRC` C++-расширение — `.cxx`, не `.cpp`** (`CXXEXT ?= .cxx`); `main` в
  builtin обязан быть `extern "C" int main(...)` (иначе манглится в
  `_Z13intercom_mainiPPc` и не резолвится реестром).
- **libc++ требует `LIBC_MAX_EXITFUNS > 0`** (иначе `atexit` не собирается,
  undefined reference из `std::__1::system_category`). Значение `8`.

**Ограничения (не критично):** под лавиной одновременных подключений часть
получает RST — это лимит backlog (`CONFIG_NET_TCPBACKLOG_CONNS=8`), а не крэш.

**Отложено (по решению):** OOT-ELF/`exec`-запуск. Причина: в PROTECTED-режиме
`exec` резолвит символы через user-space таблицу, а штатный
`CONFIG_EXECFUNCS_SYSTEM_SYMTAB` (libc/libm/syscall CSV) линкуется в ядро и
падает на `undefined reference to strcasecmp/strchrnul/strncasecmp` (user-only
функции). Нужен свой генератор symtab из `User.map`. См. §7.

## 16. Firewall (iptables/netfilter) (✅ 2026-12-25)

**Результат:** открыты только TCP 22 (SSH), TCP 9000 (intercom), UDP 68
(DHCP-ответы) и ICMP (ping). Всё прочее входящее — DROP, FORWARD — DROP,
OUTPUT — ACCEPT. Правила применяются в `rcS` **до** поднятия интерфейса
(нет окна, когда устройство в сети без фильтра).

**Механизм:** NuttX-овый stateless packet filter:
- `CONFIG_NET_IPFILTER` (`net/ipfilter/`) — фильтр.
- `CONFIG_NET_IPTABLES` (`net/netfilter/`) — iptables-совместимый интерфейс.
- `CONFIG_SYSTEM_IPTABLES` (`system/iptables/`) — builtin-команда `iptables`.
Фильтр в ядре (`libnet.a`), команда из user-пространства конфигурирует его
через `socket(NET_SOCK_FAMILY)` + `setsockopt(IPT_SO_SET_REPLACE)` — не требует
поднятого интерфейса, поэтому работает до `ifup`.

**Файлы:**
- `configs/esp32s3-firewall.frag` — `NET_IPFILTER` + `NET_IPTABLES` +
  `SYSTEM_IPTABLES`. Добавлен в `NUTTX_CONFIG_FRAGMENT`.
- `patches/nuttx-esp32s3-autowifi-rcs.patch` (обновлён) — firewall-блок в
  `rcS` (`#ifdef CONFIG_SYSTEM_IPTABLES`), перед `#ifdef CONFIG_NETINIT_NETLOCAL`.

**Правила (в rcS):**
```
iptables -t filter -P INPUT DROP
iptables -t filter -P FORWARD DROP
iptables -t filter -P OUTPUT ACCEPT
iptables -t filter -A INPUT -p tcp --dport 22 -j ACCEPT
iptables -t filter -A INPUT -p tcp --dport 9000 -j ACCEPT
iptables -t filter -A INPUT -p udp --dport 68 -j ACCEPT
iptables -t filter -A INPUT -p icmp -j ACCEPT
```

**Проверено:** `ssh` (22) ✓, intercom echo (9000) ✓, `ping` ✓, порты
80/23/443/8080 — таймаут (DROP) ✓. `iptables -t filter -L` на плате показывает
цепочки INPUT/FORWARD/OUTPUT и правила.

**Замечание:** фильтр stateless — «established»-трекинга нет; для сервера это
ок (входящие по `--dport`, ответы идут через OUTPUT ACCEPT). DHCP-продление
аренды работает (UDP 68 открыт).

## 17. OTA через MCUboot (вариант B — склеенный образ) (2026-12-25)

**Результат:** PROTECTED-сборка переведена с Simple Boot на **MCUboot**;
ядро (`nuttx.bin`) и userspace (`nuttx_user.bin`) склеиваются в **один**
подписанный образ и кладутся в primary-слот. Подпись — **ECDSA P-256**,
приватный ключ **вне репозитория** (`MCUBOOT_SIGN_KEY`).

**Flash-раскладка (32 МБ):**
```
0x0        — MCUboot bootloader (mcuboot-esp32s3.bin, ~32 КБ)
0x10000    — vefuse.bin (виртуальный e-fuse, пустышка)
0x20000    — primary slot (4 МБ): [imgtool-заголовок][ядро][padding][user]
0x420000   — secondary slot (4 МБ)
0x820000   — scratch (256 КБ)
0x860000   — storage MTD /data (1 МБ, LittleFS)
```
Образ в primary-слоте: imgtool-заголовок (0x20) + MCUboot `.metadata`
(`esp_image_load_header`, 0x60) + IRAM/DRAM (загрузка) + IROM/DROM (XIP);
далее — padding `0xFF` до `KERNEL_IMAGE_SIZE` (1 МБ), затем userspace-образ
(его `.metadata` — `user_image_load_header_s`). Итого ~1.4 МБ < 4 МБ.

**Почему слоты 4 МБ, а не 6:** MCUboot держит карту секторов слота в DRAM
загрузчика (`boot_sector_buffer`, `dram_seg` всего ~38 КБ). Слот 6 МБ = 1536
секторов × 8 байт × 3 массива = 36 КБ — не влезает (link: «dram_seg overflowed»),
а при урезанном `MCUBOOT_MAX_IMG_SECTORS=512` — StoreProhibited в
`flash_area_get_sectors`. Решение: слот 4 МБ (1024 сектора) + конфигурируемый
`MCUBOOT_MAX_IMG_SECTORS` (патч `mcuboot-max-img-sectors.patch`). Образ ~1.4 МБ —
запас 2.8×.

**Почему это был нестандартный путь.** Апстрим не поддерживает
PROTECTED+MCUboot (`ESP32S3_APP_FORMAT_LEGACY: default y if BUILD_PROTECTED`);
MCUboot/OTA документирован только для FLAT. Поэтому потребовалась «хирургия»
линкер-скриптов PROTECTED-ядра, повторяющая раскладку FLAT-сборки:
- `protected_memory.ld` — регионы `kernel_metadata`/`KERNEL_ROM` + сдвиг
  `KIROM`→`0x42000000`, `KDROM`→`0x3c000080` (чтобы `VMA%64K == LMA%64K`).
- `kernel-space.ld` — секция `.metadata` (magic `0xace637d3` + entry + дескрипторы
  IRAM/DRAM/IROM/DROM), `AT>KERNEL_ROM` у загружаемых секций, `ALIGN(0x10000)` у
  `.flash.text`/`.flash.rodata`, символы `_image_irom_*`/`_image_drom_*`.

**Сборка (скрипт `build-nuttx-esp32s3.sh phase6-ota-build`):**
`make context` → esp-hal-3rdparty-патчи → `make bootloader` (клонирует mcuboot,
вшивает публичный ключ) → mcuboot-патчи (`MCUBOOT_MAX_IMG_SECTORS`) → повторный
`make bootloader` → `make` (MKIMAGE склеивает `nuttx.hex` + `nuttx_user.hex` со
сдвигом на `KERNEL_IMAGE_SIZE` через `tools/esp32s3/combine_mcuboot_image.py`,
затем `imgtool sign -k $MCUBOOT_SIGN_KEY`).

**Прошивка:** `make flash ESPTOOL_BINDIR=./` → `0x0 mcuboot-esp32s3.bin`,
`0x10000 vefuse.bin`, `0x20000 nuttx.bin` (склеенный подписанный образ).

**Файлы:**
- `configs/esp32s3-ota.frag` — `APP_FORMAT_MCUBOOT=y` + слоты 4 МБ + перенос
  `STORAGE_MTD_OFFSET` на `0x860000` (default `0x260000` попадает внутрь primary).
- `patches/nuttx-esp32s3-ota-userspace-offset.patch` — `USER_IMAGE_OFFSET =
  primary + KERNEL_IMAGE_SIZE` (`esp32s3_userspace.c`).
- `patches/nuttx-esp32s3-ota-bootloader-sign.patch` — `ESP_SIGN_EC256` +
  `ESP_USE_TINYCRYPT` + `ESP_SIGN_KEY_FILE` + `ESP_MAX_IMG_SECTORS` в
  `Bootloader.mk`.
- `patches/mcuboot-max-img-sectors.patch` — `MCUBOOT_MAX_IMG_SECTORS`
  переопределяемый через `CONFIG_ESP_MAX_IMG_SECTORS` (к клонированному mcuboot).
- `patches/nuttx-esp32s3-ota-linker.patch` — `kernel-space.ld` +
  `protected_memory.ld` (в т.ч. Wi-Fi wildcard'ы — фикс orphan-сдвига, см. ниже).
- `patches/nuttx-esp32s3-ota-configmk.patch` — `Config.mk` (склейка + `-k`) +
  новый `tools/esp32s3/combine_mcuboot_image.py`.

**Проверено:** `imgtool verify -k <ключ> nuttx.bin` → «Image was correctly
validated». Загрузка на железе ✅ (после фикса Wi-Fi wildcard'ов, см. ниже):
MCUboot грузит primary-слот → NSH, `wlan0` MAC `68:b6:b3:3d:15:08` UP. Осталось
проверить полное OTA-обновление (переключение primary/secondary), см.
апстрим-док `Documentation/platforms/xtensa/esp32s3/index.rst`
(«MCUBoot and OTA Update»).

### Загрузка на железе — 3 блокера найдено и исправлено (2026-12-25)

Прошивка `0x0 mcuboot-esp32s3.bin` + `0x10000 vefuse.bin` + `0x20000 nuttx.bin`
(склеенный подписанный образ 4 МБ). Локализация шла по цепочке — каждый
следующий баг маскировался предыдущим:

1. **Загрузчик со stale-конфигом (слот 1 МБ).** `mcuboot-esp32s3.bin` был
   пересобран при FLAT-эксперименте (`mcuboot_nsh`, слот 1 МБ) и не пересобран
   для PROTECTED. MCUboot отвергал образ 4 МБ:
   `boot_is_header_valid` → `img_size (1 480 065) >= slot_size (1 048 576)`
   → `Image in the primary slot is not valid!`. **Фикс** — `make bootloader`
   под PROTECTED-конфигом (даёт `CONFIG_ESP_APPLICATION_SIZE=0x400000`,
   `MAX_IMG_SECTORS=1024`) + обязательное применение `mcuboot-max-img-sectors.patch`
   (иначе `MCUBOOT_MAX_IMG_SECTORS=512` — не хватает на 1024 сектора).

2. **`map_rom_segments` в IROM, а не IRAM.** В `kernel-space.ld` записи
   `esp_loader`/`mmu_hal`/`esp_mmu_map`/`mpu_hal`/`uart_hal` клались в IRAM
   только под `CONFIG_ESPRESSIF_SIMPLE_BOOT`, не под MCUboot (в отличие от
   FLAT-скрипта `mcuboot_sections.ld`). `map_rom_segments()` сам мапит IROM,
   но вызывается из IROM (0x4200dbc0) → курица-яйцо, зависание до
   `IROM segment aligned`.

3. **Octal-flash инициализация в IROM.** `spi_flash_oct_flash_init`/
   `esp_rom_spiflash` (`esp_opiflash_init`, `esp_rom_opiflash_cache_mode_config`)
   реконфигурируют флеш/кэш на ходу из XIP → `IllegalInstruction` (EXCCAUSE=0)
   в `s_flash_init_mxic`. Тоже сидели внутри блока `SIMPLE_BOOT`.

**Фикс 2+3** — в `kernel-space.ld` добавлен MCUboot-блок в `.iram0.text`/`.rodata`
(патч `nuttx-esp32s3-ota-linker.patch` перегенерирован):
`esp_loader`, `mmu_hal`, `esp_mmu_map`, `mpu_hal`, `uart_hal`,
`esp_rom_spiflash`, `spi_flash_oct_flash_init`, `mspi_timing_tuning`,
`mspi_timing_config`, `esp32s3_spi_timing`, `spi_flash_hpm_enable`,
`flash_qio_mode`. Итог: ядро грузит IRAM/DRAM, мапит IROM/DROM
(`IROM segment aligned lma 0x40000`), поднимает octal-flash.

### 🔴 Осталось: SIGSEGV Wi-Fi на инициализации (до NSH)

Ядро доходит до запуска Wi-Fi и падает ДО `nsh>`:
```
esp32s3_userfault_abort: SIGSEGV task wifi: EXCCAUSE=28 EXCVADDR=00000018 PC=4209e264
```
`PC=4209e264` = `esf_buf_alloc_dynamic` (Wi-Fi ESF-буфер, секция
`.wifiextrairam.4`), `EXCVADDR=0x18` = NULL+24 (битый указатель дескриптора
буфера). В fault-кадре return-адреса `A0=0x8208d620`, `A8=0x8208d4ca`, `A2=8` —
это **НОРМА `call8`**: биты [31:30] адреса возврата хранят `CALLINC` (`0b10` для
`call8`), поэтому `0x4208d620` в регистре выглядит как `0x8208d620` (см. ниже
«Windowed ABI, не порча»), а не порча окна. Это **не** документированный в §9
`iob_add_queue` (тот на `renew`, `EXCVADDR=0`, `PC=4207b7f0`).

**A/B-тест (2026-12-25):** Simple Boot PROTECTED (`ksta_softap` + `n32r8v.frag`,
та же плата/PSRAM/octal) собран и прошит — **NSH грузится, Wi-Fi инициализируется
без краша**. Т.е. краш специфичен для MCUboot-раскладки.

**A/B FLAT+Wi-Fi на MCUboot (2026-12-25):** `sta_softap` (FLAT) + N32R8/octal +
`APP_FORMAT_MCUBOOT` собран и прошит — **Wi-Fi работает** (`wlan0` UP, MAC
`68:b6:b3:3d:15:08`, STA `10.0.0.2`; `Kmem` ~282 КБ). При этом FLAT и PROTECTED
под MCUboot имеют **одинаковую** IROM/DROM-раскладку (`vma 0x42000000`/`0x3c0b0000`).
⇒ краш **PROTECTED-специфичен**, не общий для MCUboot и не flash-LMA.

**Гипотезы, проверенные и отброшенные:**
- APB-частота 40 vs 80 МГц — **ложный след** (UART на XTAL 40 МГц корректен).
- PSRAM-маршрутизация буферов — **нет**: `heap_caps_malloc` роутит в `kmm_malloc`.
- Смещение 0x20 (IROM/DROM base) — сдвиг кода не убрал краш.
- **Размер kernel-heap** — `KERNEL_RAM_SIZE` 192→224 КБ (heap ~98→130 КБ) **не
  помог** (краш тот же `PC=4209e264`); у FLAT `Kmem` ~282 КБ, но использует ~60 КБ,
  так что и 130 КБ должно хватать → не дефицит SRAM.
- **WCL/PMS-изоляция** — `esp32s3_isolation.c` конфигурирует split-линии от
  **linker-символов** (`_world1_vectors`, `_iram_end`, ROM-layout), а не от
  bootloader ⇒ настройка одинакова для Simple Boot и MCUboot (сдвиг `_iram_end`
  на ~1.7 КБ из-за большего IRAM не влияет на DRAM-области ядра).
- **PSRAM / user-heap** — полное отключение PSRAM (`SPIRAM=n`, user-heap → SRAM)
  **не убрало краш** (тот же `esf_buf_alloc_dynamic`, `PC=4209de00`) ⇒ не PSRAM и
  не user-heap.

**Текущий статус:** NULL-разыменование `EXCVADDR=0x18` в `esf_buf_alloc_dynamic`
(инициализация ESF-пулов Wi-Fi), PROTECTED-специфично. Отброшены: APB-клок,
PSRAM-маршрутизация и PSRAM целиком, 0x20-смещение, flash-LMA, kernel-heap,
WCL/PMS-раскладка, «порча return-адресов» (это Windowed ABI, см. ниже).

**Сравнение `bootloader_init()` (Simple Boot) vs MCUboot (2026-12-25):** часы
**идентичны** — `bootloader_clock_configure()` у MCUboot-загрузчика (911dbec)
и NuttX-варианта одинаковы, оба зовут `rtc_clk_init(clk_cfg)` с 80 МГц (полный
PLL/RTC slow-clock инит); `CONFIG_BOOTLOADER_CPU_CLK_FREQ_MHZ=80` ==
`CPU_CLK_FREQ_MHZ_BTLD=80`. Прочие функции `bootloader_init()` (mem/APM-фильтры,
efuse virtual, console, ext_mem/cache+MMU, flash XMC, WDT) дублируются NuttX-путём
MCUboot (`configure_cpu_caches`/`esp_mmu_map_init`/`spi_flash_init_chip_state`/
`esp32s3_lowsetup`/`esp32s3_wdt_early_deinit`) ⇒ **трасса загрузки не различает
часы/инициализацию**, root-cause не здесь.

**Открытый след (главный кандидат):** в fault-кадре `PS=0x60530` → **PS.UM=1**
(Wi-Fi-таск в user-мире WORLD1, как в §9), а WCL/PMS (`isolation_configure_dram`)
даёт WORLD1 `ACCESS_NONE` на весь DRAM. Wi-Fi-таск (user-мир) не может достучаться
до SRAM-пула буферов (kernel-heap WORLD0) → `esf_buf_alloc_dynamic` ловит NULL-дескриптор
(`A2=8`). Почему на Simple Boot это не проявляется (или проявляется иначе) — не
выяснено. Дальше: сравнить PS.UM/world Wi-Fi-таска между Simple Boot и MCUboot,
либо разбор §4.3 (windowed-ABI + user-heap + WCL/PMS).

**Уточнение (2026-12-25): PS.UM=1 — это норма, не корень.** `up_initial_state()`
ставит `xcp->regs[REG_PS] = PS_UM` **всем** задачам (и ядро-тредам тоже, не только
user-таскам); а WCL/PMS-изоляция (`isolation_configure_iram/dram`) скомпилирована
**только под `CONFIG_BUILD_KERNEL`** (`#ifdef CONFIG_BUILD_KERNEL`, строки 76/237/469
`esp32s3_isolation.c`) — в PROTECTED она **не активна**. Т.е. гипотеза «PS.UM=1 →
WCL/PMS запрещает SRAM → NULL-дескриптор» **неверна**; PS.UM=1 у Wi-Fi-таска — штат,
и одинаков в Simple Boot и MCUboot.

**JTAG-отладка (2026-12-25→26): `+0x40000000` — это НЕ порча, а Windowed ABI.** В
fault-кадре return-адреса `A0`/`A8` выглядят как IROM-адреса со «сломанными» старшими
битами: `0x4208cfe0`→`0x8208cfe0`, `0x4208ce8a`→`0x8208ce8a`, `0x4208d620`→`0x8208d620`.
Раньше это читалось как «порча адресов кода +0x40000000». На деле это **штатное
поведение Windowed ABI**: `call8` аппаратно пишет в биты [31:30] адреса возврата
значение `CALLINC` (=2 для `call8`, `0b10`), поэтому адрес `0x42xxxxxx` (`0b01…`) в
регистре превращается в `0x82xxxxxx` (`0b10…`); `retw` восстанавливает биты [31:30]
из собственного PC. `+0x40000000` = ровно смена `01→10` в [31:30], не коррупция.

⇒ **гипотеза «порча PC/функционального указателя» закрыта.** SRAM-адреса в кадре
(`A1/A5/… = 0x3fcx`) тоже не тронуты. Остаётся единственный факт: `EXCVADDR=0x18` =
чтение `NULL+24` внутри `esf_buf_alloc_dynamic`.

**Статический разбор (2026-12-26, дизассемблер + map + readelf + JTAG):**
- `esf_buf_alloc_dynamic` исполняется из IROM (`0x4209de00`, секция `.wifiextrairam.4`).
- Функция читает контекст пула `a2` (`+8/+12/+14/+16`) и ROM-глобалы
  `g_osi_funcs_p` (`0x3fcef940`), `g_wifi_global_lock` (`0x3fcef91c`), `g_lmac_cnt`
  (`0x3fc9ec90`, `.bss`) и вызывает через них функции (`l32i a8,a8,84; callx8 a8`).
- `g_osi_funcs_p`/`g_wifi_global_lock`/`g_lmac_cnt_ptr` — **легитимные абсолютные
  символы** из `esp32s3.rom.ld` (ROM-reserved DRAM), не «битые»; `g_lmac_cnt` —
  обычный `.bss` OBJECT.
- **`USER_IMAGE_OFFSET` корректен** (проверено байт-в-байт по `nuttx.bin`): заголовок
  user-образа лежит ровно на флеш `0x120000` = `USER_IMAGE_OFFSET`. `imgtool
  --pad-header -H 32` перезаписывает зарезервированные 0x20 байт (линкер уже оставил
  `.metadata` на LMA `0x20`), а не сдвигает содержимое. Гипотеза «off-by-0x20» закрыта.

### ✅ КОРЕНЬ: orphan-секции `.wifiextrairam.*` нарушают выравнивание MMU (2026-12-26)

JTAG-кадр на входе в `esf_buf_alloc_dynamic`: `PC=0x4209de00`, `EXCCAUSE=28`,
`EXCVADDR=0x18`, `a2=8`. Первая инструкция функции — `l16ui a5, a2, 16`
(= адрес `8+16 = 0x18`) → краш на чтении `0x18`.

Решающая улика — **сдвиг кода на 3 байта** между ELF и платой:
- ELF `nuttx` в `0x4209de00` содержит `entry a1, 48` (байты `36 61 00`), за ним
  `l16ui a5, a2, 16` в `0x4209de03`.
- На плате (через JTAG, в состоянии краша) в `0x4209de00` лежит уже `l16ui`
  (байты `52 12 08`) — т.е. **пролог `entry` пропущен**, код сдвинут на 3 байта.

Причина — **orphan-секция `.wifiextrairam.4` не описана в `kernel-space.ld`**
(в отличие от `mcuboot_sections.ld`, где есть `*(.wifiextrairam .wifiextrairam.*)`).
GNU ld кладёт её как orphan с `VMA 0x4209dc48` / `LMA 0x000bdc45`: младшие 16 бит
`0xdc48` vs `0xdc45` **различаются на 3**, что нарушает требование внешнего-flash MMU
`VMA % 64KB == LMA % 64KB`. MMU мапит по 64 КБ-страницам и «съедает» эти 3 байта →
XIP-код читается со сдвигом, `entry`-пролог теряется, регистры окна разъезжаются
(`a2=8` вместо указателя дескриптора `0x3fcadeb0`). В FLAT-сборке секция явно лежит в
`.flash.text` (выровнена) — поэтому Wi-Fi там работает.

**Фикс** — в `kernel-space.ld` в секцию `.flash.text` добавлены те же Wi-Fi wildcard'ы,
что и в `mcuboot_sections.ld` (`.wifi0iram`, `.wifiextrairam`, `.wifiorslpiram`,
`.wifirxiram`, `.wifislpiram`, `.wifislprxiram`), чтобы секции получили 64 КБ-выравнивание
`VMA/LMA`. Патч `nuttx-esp32s3-ota-linker.patch` перегенерирован.

### Страховка: пост-линк-проверка выравнивания (2026-12-26)

Чтобы не ловить такие сдвиги на железе (особенно при включении новых драйверов —
BLE и т.п.), добавлен скрипт `intercom/scripts/check-map-alignment.py`: он парсит
`nuttx.map` и падает при нарушении `VMA % 64KB == LMA % 64KB` у любой flash-mapped
секции (окна IROM `0x42000000`/DROM `0x3C000000`). Вызывается из `nuttx_build_ota`/
`nuttx_build_protected` (функция `nuttx_check_map_alignment`) после `make`.

**Сразу нашёл второй экземпляр того же класса — исправлен полноценно:** orphan-секции
`.rtc.data.0` (`VMA 0x3c0c8768` / `LMA 0xd8764`, сдвиг 4 байта) и `.rtc.force_slow.3`
из `esp_rtc.o`/`sleep_modes.o` не были описаны в PROTECTED `kernel-space.ld`.
Фикс (в `nuttx-esp32s3-ota-linker.patch`): добавлены `.rtc.text` → `rtc_iram_seg`
(0x600FE000, RTC fast), `.rtc.bss`/`.rtc.data` (с `.rtc.force_slow.*`/`.rtc.data.*`/
`.rtc.rodata.*`) → `rtc_slow_seg` (0x50000000, RTC slow) с `AT>KERNEL_ROM`, и заполнены
поля `LP_RTC_IRAM`/`LP_RTC_DRAM` в `.metadata` (раньше 0). MCUboot теперь валидирует
`lp_rtc_iram` в RTC fast / `lp_rtc_dram` в RTC slow и грузит сегмент:
`RTC_RAM segment: paddr=000f8740h, vaddr=50000000h, size=00040h (64) load`. Проверка
`check-map-alignment.py` после фикса проходит (0 нарушений).

**Замечания:**
- Ключ подписи — `/opt/src/ota-keys/mcuboot-ecdsa.pem` (СЕКРЕТ, вне git;
  `.gitignore` игнорирует `*.pem`/`*.key`/`ota-keys/`/`nuttx+user.bin`).
- `KERNEL_IMAGE_SIZE=0x100000` (1 МБ): ядро сейчас ~819 КБ, user-образ лежит
  по смещению 1 МБ. При росте ядра > 1 МБ — поднять `KERNEL_IMAGE_SIZE`.
- MCUboot загружает только IRAM/DRAM и прыгает на entry (`__start`); IROM/DROM
  XIP-мапит сам `__start()` через `_image_*`; userspace загружает ядро через
  `esp32s3_userspace.c` по `USER_IMAGE_OFFSET`.
- **Переезд `/data` (storage MTD):** Simple Boot держал `/data` на `0x200000`,
  что при OTA попадает внутрь primary-слота (затёрло бы креды Wi-Fi/SSH). В
  `esp32s3-ota.frag` `STORAGE_MTD_OFFSET` перенесён на `0x860000`.

## 18. Атомики в PSRAM: `S32C1I` UB → PSRAM-aware `__atomic_*` (2026-12-27)

### Проблема

В PROTECTED user-heap лежит в PSRAM (`CONFIG_ESP32S3_SPIRAM_USER_HEAP=y`), а
`std::atomic` / `_Atomic` / NuttX-`atomic_*` компилируются в инлайн `S32C1I`
(аппаратная атомарная инструкция Xtensa), которая на PSRAM — **undefined
behaviour**. boost::asio (`scheduler::outstanding_work_` = `std::atomic<long>`)
аллоцирует счётчики в PSRAM → латентный риск (на 1 ядре «повезло»). ESP32-S3
в NuttX сидит на `LIBC_ATOMIC_TOOLCHAIN` (голый `S32C1I`), в отличие от
ESP32-S2/ESP32, которым дали `LIBC_ATOMIC_IRQ`.

### Решение

Новый режим `CONFIG_LIBC_ATOMIC_PSRAM` + провайдер
`libs/libc/machine/xtensa/arch_atomic_psram.c`, построенный по принципу
`arch_atomic_spinlock.c`: берёт **машинку `ARCH_ATOMIC_DEFINE`/`ARCH_SYNC_DEFINE`**
из `arch_atomic.h`, **спинлок-лок `atomic_lock`/`atomic_unlock`** (SMP-safe, как у
`arch_atomic_spinlock.c`), и добавляет **только** маршрутизацию SRAM/PSRAM через
новые no-op-хуки `ARCH_ATOMIC_HW_*` (вставлены в `arch_atomic.h`; для остальных
архитектур — ноль изменений поведения). Рантайм-диспетчер `atomic_in_sram()`
(границы из линкер-скрипта): **SRAM → builtin `__atomic_*`** (провайдер собран с
per-file `-mno-disable-hardware-atomics`, поэтому builtin инлайнит `S32C1I` с
правильными `memory_order`-барьерами), **PSRAM → спинлок-критическая секция**.
Флаг `-mdisable-hardware-atomics` — глобально (ядро + libc + apps). Спинлок
`g_atomic_spinlock` в секции `.dram1.atomic` → KDRAM/UDRAM (внутр. SRAM) —
требование корректности: `in_sram(спинлок)=true` разрывает рекурсию.

### Матрица (build/домен × память × SMP)

**1/2/4-байтные атомики:**

| Build | Домен | SRAM | PSRAM, SMP=off | PSRAM, SMP=on |
|---|---|---|---|---|
| FLAT | kernel | `S32C1I` | `up_irq_save()` | `spin_lock_irqsave()` |
| PROTECTED | kernel | `S32C1I` | `up_irq_save()` | `spin_lock_irqsave()` |
| PROTECTED | user | `S32C1I` | `sched_lock()` | `sched_lock()` + спинлок |
| KERNEL | kernel | `S32C1I` | `up_irq_save()` | `spin_lock_irqsave()` |
| KERNEL | user | `S32C1I` | `sched_lock()` | `sched_lock()` + спинлок |

**8-байтные (всегда критическая секция — 64-битного `S32C1I` нет):**

| Build | Домен | SMP=off | SMP=on |
|---|---|---|---|
| FLAT / PROTECTED / KERNEL | kernel | `up_irq_save()` | `spin_lock_irqsave()` |
| PROTECTED / KERNEL | user | `sched_lock()` | `sched_lock()` + спинлок |

**Примитивы:** `S32C1I` — аппаратный CAS (только внутр. SRAM); `up_irq_save()`
— запрет IRQ на этом ядре (single-core); `spin_lock_irqsave()` — спинлок+IRQ
(SMP-safe); `sched_lock()` — запрет вытеснения (single-core user);
`sched_lock()`+спинлок — SMP-safe user.

### Ключевые решения

- **Провайдер в libc** (`libs/libc/machine/xtensa/`, собирается в `libkc.a` и
  `libc.a`) — покрывает и ядро, и user; `atomic_*` (NuttX API) в TOOLCHAIN-режиме
  это `#define` на `__atomic_*` (`compiler.h`), поэтому `__atomic_*` закрывает
  сразу NuttX-`atomic_*`, C `_Atomic` и C++ `std::atomic`.
- **Границы SRAM из линкер-скрипта** (`__atomic_sram_start/end` = `SRAM_DRAM_START`/
  `SRAM_DRAM_END`, экспортируются в `flat_memory.ld` и `protected_memory.ld`),
  а не хардкод — линкер сам учитывает Simple Boot/MCUboot-различия `SRAM_DRAM_END`.
- **Критическая секция — спинлок** (копипаста `atomic_lock`/`atomic_unlock` из
  `arch_atomic_spinlock.c`, SMP-safe), не single-core `sched_lock`/`up_irq_save`:
  SMP для атомиков готов сразу.
- **Функции генерятся машинкой**: `ARCH_ATOMIC_DEFINE` (1/2/4/8 — store/load/
  exchange/cas/fetch_add/sub/and/or/xor/nand) и `ARCH_SYNC_DEFINE` (`__sync_*`),
  как в `arch_atomic_spinlock.c`; маршрутизация — через no-op-хуки
  `ARCH_ATOMIC_HW_*` (5 шт, по умолчанию `((void)0)`). Для nand в `arch_atomic.h`
  добавлен `ARCH_ATOMIC_NAND_FETCH` (симметрично `ARCH_SYNC_NAND_FETCH`).
  NEW-варианты (`add_fetch`/`nand_fetch`) **не** генерим — GCC их не эмитит:
  `__atomic_add_fetch` сводится к `fetch_add + add`, `__atomic_nand_fetch` — к
  `fetch_nand` (проверено эмпирически). 8-байтные генерируются **до** установки
  хуков → всегда спинлок (64-битного `S32C1I` нет, builtin бы рекурсил).
- **`__sync_*` — роутится тем же механизмом, что и `__atomic_*`** (хуки
  `ARCH_SYNC_HW_*`), а не обёртками над `__atomic_*`: обёртка
  `__sync_fetch_and_add = __atomic_fetch_add` инлайнит builtin `S32C1I`
  **в обход диспетчера** (UB на PSRAM) — поэтому только хук-диспетчер, где
  SRAM-ветка **намеренно** зовёт size-suffixed NEW-value builtin
  (`__atomic_add_fetch_N` и т.п., инлайнит `S32C1I`, возврат NEW) с
  `__ATOMIC_SEQ_CST`, а PSRAM — спинлок-фолбэк из `ARCH_SYNC_*`. Для этого в
  `arch_atomic.h` добавлены 4 no-op хука `ARCH_SYNC_HW_*` + параметр `atom` в
  `ARCH_SYNC_OP_FETCH`/`NAND_FETCH`/`BOOL_CMP_SWAP`/`VAL_CMP_SWAP`. 8-байтные
  `__sync_*` — до хуков → всегда спинлок (как и 8-байтные `__atomic_*`).
  Соответствие семантик: `__sync_add_and_fetch`(NEW)→`__atomic_add_fetch_N`(NEW),
  `nand_and_fetch`→`nand_fetch_N`, `bool_compare_and_swap`→
  `__atomic_compare_exchange_N`(bool), `val_compare_and_swap`→то же + вернуть
  `expected_` (значение «до»).
- **Компилтайм-стражи** (три уровня, в `arch_atomic_psram.c`):
  1. `_Static_assert(__atomic_always_lock_free(1/2/4,0))` — ловит сборку с
     `-mdisable-hardware-atomics` (иначе builtin в SRAM-ветке стал бы вызовом).
  2. Позитивный `#if !__has_builtin(__atomic_*_1/2/4)` (store/load/exchange/
     compare_exchange/fetch_add/fetch_nand + NEW-value `add/sub/and/or/xor/nand_fetch`
     для `__sync_*`-хуков) — имена в хуках — реальные builtin'ы.
  3. Негативный `#if __has_builtin(__atomic_flags_test_and_set_1)` — это NuttX-имя,
     мы зовём его как weak-спинлок-функцию, builtin'ом быть **не** должно (иначе
     вызов бы инлайнился в обход диспетчера). Поэтому хук
     `ARCH_ATOMIC_HW_FLAGS_TEST_AND_SET` убран, `__atomic_flags_test_and_set_N`
     остаётся spinlock-only, без рекурсии.
- **`atomic_flag` (байт, без суффикса размера) — без ручных диспетчеров**:
  `__atomic_clear(p,mo) = __atomic_store_1(p,0,mo)` (store, а не RMW → без
  `S32C1I`, безопасен на PSRAM); `__atomic_test_and_set(p,mo) =
  __atomic_flags_test_and_set_1(p,mo) != 0` (RMW → берём weak-спинлок-функцию,
  а НЕ builtin `__atomic_exchange_1`, который инлайнит `S32C1I` → UB на PSRAM).
  Ручным остаётся только `__sync_synchronize`.
- **`arch_atomic_psram.c` заменяет `arch_atomic_spinlock.c`** (иначе дубли
  `__atomic_*_1/2/8`).
- **Провайдер собирается без флага**: per-file `-mno-disable-hardware-atomics`
  (идёт после глобального `-mdisable-hardware-atomics` и перебивает его), иначе
  builtin в SRAM-ветке стал бы вызовом → рекурсия. Поэтому SRAM-ветка — builtin
  `__atomic_*` (НЕ рукописный `S32C1I`/`memw`), а `memory_order` генерит сам GCC.
- **Аппаратного спинлока у ESP32-S3 нет** (проверено: нет `spinlock_reg.h`,
  ESP-IDF крутит `spinlock_t` на `S32C1I`).
- **load/store 1/2/4 не диспетчеризуются** (2026-12-29): `s8i/s16i/s32i` и
  `l8ui/l16ui/l32i` — одиночный шинный доступ, атомарны и в SRAM, и в PSRAM.
  GCC для load/store никогда не эмитит `S32C1I`, поэтому даже с
  `-mdisable-hardware-atomics` он инлайнит plain-инструкцию и **не вызывает**
  weak-функции `__atomic_store_1/2/4`/`__atomic_load_1/2/4` (проверено:
  0 релокаций на них в `nuttx` и `nuttx_user.elf`; они — лишь fallback для
  libatomic ABI). Поэтому хуки `ARCH_ATOMIC_HW_STORE`/`_LOAD` всегда зовут
  builtin, **без** `atomic_in_sram()`; диспетчер SRAM→S32C1I / PSRAM→спинлок
  остаётся только для RMW (exchange/fetch/compare_exchange).

### Эмпирически установлено (тулчейн GCC 14.2.0)

`-mdisable-hardware-atomics` превращает в вызовы `__atomic_*` **только RMW**
(`fetch_add/sub/and/or/xor/nand`, `exchange`, `compare_exchange`, `test_and_set`)
для всех размеров 1/2/4/8, а также `load_8`/`store_8`. `load/store` 1/2/4 GCC
инлайнит (обычный load/store, на PSRAM безопасен), `add_fetch` сводит к
`fetch_add + add`. `is_lock_free()` для 1/2/4 становится `false` (флаг честно
говорит компилятору «не lock-free») — для boost::asio неважно.

### Файлы

- `libs/libc/machine/xtensa/arch_atomic_psram.c` — провайдер (новый).
- `include/nuttx/lib/arch_atomic.h` — no-op-хуки `ARCH_ATOMIC_HW_*` (5 шт) +
  `ARCH_SYNC_HW_*` (4 шт) + `ARCH_ATOMIC_NAND_FETCH` + параметр `atom` в
  `ARCH_SYNC_*`.
- `libs/libc/machine/Kconfig` — `config LIBC_ATOMIC_PSRAM`.
- `arch/xtensa/Kconfig` — `select LIBC_ATOMIC_PSRAM` в `ARCH_CHIP_ESP32S3`.
- `libs/libc/machine/Make.defs` + `libs/libc/machine/xtensa/Make.defs` — подмена
  + per-file `machine/xtensa/arch_atomic_psram.c_CFLAGS += -mno-disable-hardware-atomics`.
- `boards/.../common/scripts/flat_memory.ld` + `protected_memory.ld` — `__atomic_sram_start/end`.
- `boards/.../esp32s3-devkit/scripts/Make.defs` — `ARCHCPUFLAGS += -mdisable-hardware-atomics`.
- Патч: `patches/nuttx-esp32s3-atomic-psram.patch`.

### Проверка (сборка ✅)

- `CONFIG_LIBC_ATOMIC_PSRAM=y` + `CONFIG_LIBC_ATOMIC_TOOLCHAIN=y` (оба).
- `__atomic_*` — сильные символы в `libkc.a` и `libc.a`; undefined в `nuttx_user.elf` нет.
- `__atomic_sram_start=0x3fc88000`, `__atomic_sram_end=0x3fcdc700` (в kernel и user map).
- `arch_atomic_psram.o` без undefined `__atomic_*` (builtin инлайнится, per-file
  флаг сработал). Дизассемблер `__atomic_load_4`: SRAM → `memw; l32i; memw`
  (seq_cst, как у GCC); PSRAM → `rsil 3` (IRQ-disable) + load. Корректно для
  single-core.
- `g_atomic_spinlock` выкинут линкером (single-core `CONFIG_SPINLOCK=n` → критическая
  секция = `up_irq_save`/`sched_lock`); при SMP появится в `.dram1.atomic` → SRAM.
- **Железо ✅**: плата грузится, Wi-Fi поднят (`192.168.0.157`), `intercom` стартует
  и слушает `:9000` (boost::asio-атомики в PSRAM работают). Эхо-тест с хоста не
  выполнен — хост в сети `10.166.51.x`, плата в `192.168.0.x`.
- **`/data/wapi.conf`** записан (автоподключение Wi-Fi): `wapi reconnect` требует
  поле `bssid`; корректный JSON генерится сам — `wapi save_config wlan0` после
  ручного подключения.

### Ограничения / следующие шаги

- `is_lock_free()` формально `false` → атомик не signal-safe (спинлок); для
  intercom сигналы на атомиках не используются.
- `sched_lock()` в user — syscall (лёгкий оверхед на каждый PSRAM-атомик).
- **SMP — отдельная задача** (не проверять сейчас): вся ОС запускается на CPU0,
  CPU1 выделяется под DSP-подобный поток (математика). Тогда критическая секция
  переключится на спинлок автоматически (см. матрицу выше).

## 19. SMP: включение + прибивка к CPU0 (2026-12-27)

### Цель

Включить SMP (`CONFIG_SMP=y`, `CONFIG_NCPUS=2`), прибить **все** потоки (ОС +
nuttx-apps) к CPU0, CPU1 оставить свободным под ЦОС/intercom (следующий шаг).

### Конфигурация

- `configs/esp32s3-smp.frag` (добавлен в `NUTTX_CONFIG_FRAGMENT` в
  `build-nuttx-esp32s3.sh`):
  ```
  CONFIG_SMP=y
  CONFIG_NCPUS=2
  CONFIG_SMP_DEFAULT_CPUSET=0x1
  ```
  `CONFIG_SPINLOCK`/`CONFIG_IRQCOUNT` тянутся автоматически (`select`).
- Прибивка к CPU0 — **одной опцией** `CONFIG_SMP_DEFAULT_CPUSET=0x1`: affinity
  idle-тасков = только CPU0, все задачи наследуют его (родитель всех задач —
  idle-таск, `nx_start.c`/`task_setup.c`). CPU1 остаётся с собственным
  `CPU_LOCKED` idle-таском.

### ✅ КОРЕНЬ 1: `g_startup_fn[1]` = мусор (JTAG + OpenOCD + GDB)

- Симптом: CPU1 fault-loop `EXCCAUSE=20 (FETCH_CACHE_ATTRIBUTE) PC=0x03020100`.
- JTAG-дамп исключительного фрейма: `A0=xtensa_appcpu_start`, `A8=sys_startup_fn`,
  `A9=g_startup_fn`; по `mdw 0x3c0c2ec8` — `g_startup_fn[1] = 0x03020100`
  (линкер-заливка `00010203…` вместо `start_cpu_other_cores`).
- Причина: `esp-hal-3rdparty/startup.o` собран в **single-core** (устаревший
  объект не пересобрался при включении `CONFIG_SMP`; логика в `sdkconfig.h`
  корректна — `#ifdef CONFIG_SMP` → dual-core, но make не отследил `config.h`).
- Фикс: чистая пересборка (`make distclean` в build-скрипте). `start_cpu_other_cores`
  скомпилирован, `g_startup_fn[1]` корректен.

### ✅ КОРЕНЬ 2: idle-стек вторичных CPU (патч)

- `up_initial_state()` для idle-таска ставил `stack_alloc_ptr = g_idlestack`
  (единый статический стек CPU0) для **всех** ядер. CPU1 получал чужой стек.
- Фикс (`nuttx-esp32s3-smp-idlestack.patch`): `g_idlestack` только для `tcb->cpu==0`,
  вторичные CPU сохраняют стек из `up_cpu_idlestack()` (как arm64/riscv).

### Проверка

- Сборка SMP+PROTECTED ✅ (комбинация без референса в дереве).
- JTAG: CPU1 стабильно в `up_idle` (idle-цикл), fault исчез.

### ✅ РЕШЕНО: шторм прерываний на CPU0 (2026-12-28)

- **Симптом (было)**: CPU0 непрерывно в `_xtensa_level1_handler` →
  `xtensa_int_decode`; `a2=6` (`XTENSA_IRQ_DEMUX`), консоль молчит. Гипотезы:
  SYSTIMER/Wi-Fi ISR под SMP, «смещение `core_id*23` в `g_handle_map`».
- **Обе гипотезы опровергнуты**:
  - «`core_id*23`» — неверная трактовка дизассемблера `xtensa_int_decode`.
    Xtensa `subx4 a8,a8,a5` = `(a8<<2) − a5`, а не `a8 − (a5<<2)`: при
    `a8=27*cpu` (из `addx2`/`addx8`) получаем `108*cpu − cpu = 107*cpu`, т.е.
    шаг `= NR_IRQS (107)` — индексация `g_handle_map[cpu][irq]` **корректна**
    для обоих ядер. Ошибки в `esp_cpuint_to_irq`/`xtensa_int_decode` нет.
  - Шторма нет: система грузится полностью (MCUboot → kernel → rcS → `ifup
    wlan0` → Wi-Fi), планировщик и тик работают.
- **Причина**: устаревшие объекты/неполная пересборка (тот же класс, что и
  КОРЕНЬ 1 — stale single-core `startup.o`). Лечится полной чистой пересборкой
  (`make distclean` → `phase6-ota-build`).
- **Проверка (JTAG)**: CPU0 = `xtensa_lowputc` (печать), CPU1 = `up_idle`
  (`a0 = nx_idle_trampoline`) — прибивка к CPU0 работает, CPU1 свободен.
- **Вне SMP-скоупа** (не трогаем, Wi-Fi «починен» пользователем): WPA3-SAE
  зацикленно печатает `heap_caps_free ... not in kernel heap` — cross-heap free
  PSRAM-буферов mbedtls, лог пользовательского user-heap патча.
- Консоль: UART0 (GPIO43/44) через CP210x → `/dev/ttyUSB0`; ROM/MCUboot лог на
  встроенном USB-serial (`/dev/ttyACM0`, `303a:1001`).

### Файлы

- `patches/nuttx-esp32s3-smp-idlestack.patch` — фикс idle-стека.
- `configs/esp32s3-smp.frag` + `scripts/build-nuttx-esp32s3.sh` — SMP-фрагмент.

## 20. Kernel heap: 92 КБ → 186 КБ (`KERNEL_RAM_SIZE`) (2026-12-29)

### Проблема

Kernel heap (свободный KDRAM после статики) был всего **~92 КБ**, а пиковое
использование под Wi-Fi — **~82 КБ (89%)** (JTAG, `mm_maxused`). Запас ~10 КБ —
риск OOM. Wi-Fi DMA-буферы выделяются в рантайме из kernel heap (`kmm_malloc`),
статикой не покрываются.

### Решение

`CONFIG_ESP32S3_KERNEL_RAM_SIZE=0x47800` (286 КБ, было 0x30000/192 КБ) в
`configs/esp32s3-n32r8v.frag`. Итог: heap **~186 КБ**, пик **~73 КБ (39%)**.
UDRAM при этом 51.75 КБ — user `.data`/`.bss` нужно всего 10.5 КБ (user-heap в
PSRAM 8 МБ).

### 🔴 Потолок: 64КБ-блоки PMS-SRAM (0x48000 падает)

`UDRAM_START = 0x3fc98000 + KERNEL_RAM_SIZE` не должен попадать в тот же
64КБ-блок `g_sram_rg3_level_hlimits`, что и ROM-reserved
(`dram0_rtos_reserved_start = 0x3fceee34`, блок 8 = `0x3fce0000..0x3fceffff`).
Иначе два PMS split-лайна в одном блоке → ломается разграничение DRAM →
`SIGSEGV init_main EXCCAUSE=28 (LoadProhibited)`, `sem->waitlist.head=0x5` (мусор)
на старте. `0x48000` даёт `UDRAM_START=0x3fce0000` (= начало блока 8) и падает;
потолок `0x47f00`, взято `0x47800` с запасом.
