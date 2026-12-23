# Wi-Fi STA + network stack for PROTECTED mode (esp32s3-devkit:knsh)
#
# Применяется поверх esp32s3-protected-base.frag. Опции взяты из эталонной
# PROTECTED-конфигурации esp32s3-devkit:ksta_softap (STA+SoftAP), здесь
# оставлен только STA-режим (default ESPRESSIF_WIFI_MODE).
#
# Пока БЕЗ BLE / libc++ / dropbear — они добавляются отдельными шагами.

# --- Kernel memory layout (knsh задаёт 0x80000/0x10000 — мало для Wi-Fi) ---
# Значения по умолчанию (как в ksta_softap): KDROM/KDRAM должны вместить
# драйвер Wi-Fi (~590KB flash, ~91KB SRAM).
CONFIG_ESP32S3_KERNEL_IMAGE_SIZE=0x100000
CONFIG_ESP32S3_KERNEL_RAM_SIZE=0x30000

# --- PSRAM = userspace heap (отдельная user-куча) ---
# База включает octal PSRAM (SPIRAM + SPIRAM_MODE_OCT). Здесь PSRAM работает
# как user heap (CONFIG_ESP32S3_SPIRAM_USER_HEAP, default для BUILD_PROTECTED).
# Реализация дописана в esp32s3_allocateheap.c (патч
# nuttx-esp32s3-protected-psram-user-heap.patch).
#
# Раньше PSRAM+Wi-Fi вешал загрузку (RTC WDT reset) — причиной были KERNEL-
# наработки (--wrap=free / esp32s3_kernel_psram / phy_malloc→SPIRAM). После их
# отката Wi-Fi и PSRAM работают вместе: free показывает Umem ~8 МБ.

# --- Wi-Fi driver (STA) ---
CONFIG_ESPRESSIF_WIFI=y
CONFIG_ESPRESSIF_WIFI_STATION=y
CONFIG_DRIVERS_IEEE80211=y
CONFIG_DRIVERS_WIRELESS=y
CONFIG_WIRELESS=y
CONFIG_WIRELESS_WAPI=y
CONFIG_WIRELESS_WAPI_CMDTOOL=y
CONFIG_WIRELESS_WAPI_INITCONF=y
CONFIG_WIRELESS_WAPI_STACKSIZE=8192

# --- Network stack ---
CONFIG_NET=y
CONFIG_NET_BROADCAST=y
CONFIG_NET_ETH_PKTSIZE=1514
CONFIG_NET_ICMP_SOCKET=y
CONFIG_NET_TCP=y
CONFIG_NET_TCP_DELAYED_ACK=y
CONFIG_NET_TCP_WRITE_BUFFERS=y
CONFIG_NET_UDP=y
CONFIG_NET_UDP_WRITE_BUFFERS=y
CONFIG_NETDB_DNSCLIENT=y
CONFIG_NETDEV_LATEINIT=y
CONFIG_NETDEV_PHY_IOCTL=y
CONFIG_NETDEV_WIRELESS_IOCTL=y

# --- IOB (сетевые буферы) ---
CONFIG_IOB_BUFSIZE=400
CONFIG_IOB_NBUFFERS=100
CONFIG_IOB_THROTTLE=40

# --- System utils ---
CONFIG_NETUTILS_CJSON=y
CONFIG_SYSTEM_DHCPC_RENEW=y
CONFIG_SYSTEM_PING=y

# --- Sched / work queue ---
CONFIG_SCHED_LPWORK=y
CONFIG_PTHREAD_MUTEX_TYPES=y

# --- RTC / timer ---
CONFIG_RTC=y
CONFIG_RTC_DRIVER=y
CONFIG_TIMER=y

# --- TLS (Wi-Fi-адаптеру нужен task TLS) ---
CONFIG_TLS_TASK_NELEM=4

# --- Прочее (из ksta_softap) ---
CONFIG_ALLOW_BSD_COMPONENTS=y
CONFIG_LIBM=y
CONFIG_LIBC_STRERROR=y
CONFIG_LIBC_PERROR_STDOUT=y
CONFIG_NAME_MAX=48
CONFIG_BOARDCTL_RESET=y
CONFIG_DEFAULT_TASK_STACKSIZE=4096
CONFIG_ARCH_INTERRUPTSTACK=4096
CONFIG_START_DAY=6
CONFIG_START_MONTH=12
CONFIG_START_YEAR=2011
