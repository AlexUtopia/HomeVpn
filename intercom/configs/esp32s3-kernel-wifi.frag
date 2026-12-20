# Фрагмент .config: сеть + Wi-Fi (STA) для esp32s3-devkit (KERNEL).
# Применяется поверх kernel_oct через: cat фрагмент >> .config && make olddefconfig
CONFIG_NET=y
CONFIG_NET_ICMP=y
CONFIG_NET_ICMP_SOCKET=y
CONFIG_NET_TCP=y
CONFIG_NET_TCP_WRITE_BUFFERS=y
CONFIG_NET_TCP_DELAYED_ACK=y
CONFIG_NET_UDP=y
CONFIG_NET_UDP_WRITE_BUFFERS=y
CONFIG_NET_ETH_PKTSIZE=1514
CONFIG_NET_SOCKOPTS=y
CONFIG_NET_BROADCAST=y
CONFIG_NETDEV_LATEINIT=y
CONFIG_NETDEV_PHY_IOCTL=y
CONFIG_NETDEV_WIRELESS_IOCTL=y
CONFIG_NETDB_DNSCLIENT=y
CONFIG_IOB_BUFSIZE=400
CONFIG_IOB_NBUFFERS=100
CONFIG_IOB_THROTTLE=40
CONFIG_WIRELESS=y
CONFIG_WIRELESS_WAPI=y
CONFIG_WIRELESS_WAPI_CMDTOOL=y
CONFIG_WIRELESS_WAPI_INITCONF=y
CONFIG_WIRELESS_WAPI_STACKSIZE=4096
CONFIG_DRIVERS_WIRELESS=y
CONFIG_DRIVERS_IEEE80211=y
CONFIG_ESPRESSIF_WIFI=y
CONFIG_TLS_TASK_NELEM=4
CONFIG_TIMER=y
CONFIG_RTC=y
CONFIG_RTC_DRIVER=y
# Reserve the top 2 MB of PSRAM for the kernel (Wi-Fi/PHY non-DMA
# allocations) instead of giving the whole 8 MB to the page pool.
# DMA buffers still come from internal SRAM (hardware limitation).
# Keep the Wi-Fi DMA buffer counts small: they must live in internal SRAM.
CONFIG_ESPRESSIF_WIFI_STATIC_RX_BUFFER_NUM=4
CONFIG_ESPRESSIF_WIFI_DYNAMIC_RX_BUFFER_NUM=4
CONFIG_ESPRESSIF_WIFI_DYNAMIC_TX_BUFFER_NUM=4
CONFIG_ESPRESSIF_WIFI_STATIC_TX_BUFFER_NUM=4
CONFIG_ESPRESSIF_WIFI_RX_MGMT_BUF_NUM_DEF=2
CONFIG_ESPRESSIF_WIFI_RX_BA_WIN=2
CONFIG_ESPRESSIF_WIFI_TX_BA_WIN=2
# AMPDU оставить включённым: ESPRESSIF_WIFI_RX_BA_WIN/TX_BA_WIN в Kconfig имеют
# "depends on ..._AMPDU_..._ENABLED", а sdkconfig.h маппит их безусловно.
# С AMPDU=n символы пропадают -> esp_wifi_api.c не компилируется.
CONFIG_ESPRESSIF_WIFI_AMPDU_TX_ENABLED=y
CONFIG_ESPRESSIF_WIFI_AMPDU_RX_ENABLED=y
# Уменьшить пул сетевых IOB-буферов (экономит SRAM)
CONFIG_IOB_NBUFFERS=16
CONFIG_IOB_BUFSIZE=400
CONFIG_IOB_THROTTLE=4
CONFIG_ALLOW_BSD_COMPONENTS=y
CONFIG_SYSTEM_DHCPC_RENEW=y
CONFIG_SYSTEM_PING=y
CONFIG_NETUTILS_CJSON=y

# Message queue max message size: the WiFi blob creates queues with
# item_size > 32 bytes (wifi task event messages), which otherwise fail
# with EINVAL and get misreported by the blob as ESP_ERR_NO_MEM (0x101).
CONFIG_MQ_MAXMSGSIZE=256

# WiFi blob uses recursive mutexes (esp_recursive_mutex_create). Without
# this, pthread_mutexattr_settype(PTHREAD_MUTEX_RECURSIVE) returns ENOSYS
# and the blob misreports it as ESP_ERR_NO_MEM (0x101).
CONFIG_PTHREAD_MUTEX_TYPES=y

# Увеличенные стеки ядра/прерываний/потоков: при Wi-Fi + сетевом стеке
# прерывания (libpp/libnet80211) срабатывают поверх syscall во время загрузки
# init. Стандартный interrupt stack (2048) переполняется, windowed-ABI читает
# STACK_COLOR (0xdeadbeef) в PC/PS/SP, и NSH падает с PC=0xdeadbeef
# (pms_violation_isr) на "Initialize the user heap".
CONFIG_ARCH_INTERRUPTSTACK=4096
CONFIG_PTHREAD_STACK_DEFAULT=4096
