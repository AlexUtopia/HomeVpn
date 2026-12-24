# dropbear SSH server (nuttx-apps netutils/dropbear) + auth-инфраструктура.
# Фаза 3 (STATUS.md §7): SSH-вход с хоста.
#
# dropbear — NSH-builtin, линкуется в user-образ (nuttx_user.bin). Драйверы,
# которыми он пользуется (/dev/crypto, PTY, /dev/urandom), — kernel-side
# (nuttx.bin). Host-key и /etc/passwd — см. ниже.

# --- tmpfs (writable /tmp для host-key dropbear) ---
CONFIG_FS_TMPFS=y

# --- PTY (ssh-сессии поверх псевдотерминала) ---
CONFIG_PSEUDOTERM=y
CONFIG_PSEUDOTERM_RXBUFSIZE=1024
CONFIG_PSEUDOTERM_TXBUFSIZE=2048

# --- /dev/urandom (энтропия для крипто) ---
CONFIG_DEV_URANDOM=y
CONFIG_DEV_URANDOM_RANDOM_POOL=y

# --- Crypto (/dev/crypto): hmac-sha2-256 + chacha20-poly1305 + AES ---
CONFIG_CRYPTO=y
CONFIG_CRYPTO_RANDOM_POOL=y
CONFIG_CRYPTO_CRYPTODEV=y
CONFIG_CRYPTO_CRYPTODEV_SOFTWARE_CRYPTO=y
CONFIG_CRYPTO_SW_AES=y

# --- base64 (для /etc/passwd, PBKDF2-HMAC-SHA256 хэш) ---
CONFIG_NETUTILS_CODECS=y
CONFIG_CODECS_BASE64=y

# --- /etc/passwd (FSUTILS_PASSWD, read-only в ROMFS) ---
CONFIG_FSUTILS_PASSWD=y
CONFIG_FSUTILS_PASSWD_READONLY=y

# gai_strerror (зависимость dropbear)
CONFIG_LIBC_GAISTRERROR=y

# --- убрать лимит стека задач (dropbear/scp) ---
# CONFIG_TLS_ALIGNED (default BUILD_PROTECTED) хранит TLS-инфо в начале стека,
# выровненного по TLS_STACK_ALIGN=2^TLS_LOG2_MAXSTACK (по умолчанию 8КБ), и
# task_init/pthread_create отклоняют стек > TLS_MAXSTACK с EINVAL. dropbear
# (64КБ) и scp (32КБ) не проходят. Глобально поднимать TLS_LOG2_MAXSTACK
# нельзя — выравнивание касается и ядерных стеков (~100КБ SRAM, не влезут).
# Отключаем TLS_ALIGNED: TLS-инфо берётся через syscall (unaligned), а
# TLS_TASK_NELEM (нужен Wi-Fi-адаптеру) от этого не зависит.
# CONFIG_TLS_ALIGNED is not set

# --- libc-символы, нужные dropbear, но не включённые в ksta_softap ---
# setjmp/longjmp: с ARCH_SETJMP_H=n NuttX полагается на libc тулчейна (newlib),
#   которая НЕ линкуется в user-образ; включаем собственную реализацию xtensa
#   (libs/libc/machine/xtensa/arch_setjmp.S).
CONFIG_ARCH_SETJMP_H=y
# link(): dropbear использует link() для атомарной установки host-key
#   (gensignkey.c); гейтится CONFIG_FS_LINKS (syscall proxy PROXY_link.c).
CONFIG_FS_LINKS=y

# --- dropbear ---
CONFIG_NETUTILS_DROPBEAR=y
CONFIG_NSH_DROPBEAR=y
CONFIG_NETUTILS_DROPBEAR_PORT=22
# Парольная аутентификация ОТКЛЮЧЕНА (только ключи): в патче
# nuttx-apps-dropbear-pubkey.patch localoptions.h выставляет
# DROPBEAR_SVR_PUBKEY_AUTH=1, DROPBEAR_SVR_PASSWORD_AUTH=0, DROPBEAR_ED25519=1.
# authorized_keys: ~/.ssh/authorized_keys, где ~ = pw_dir юзера из /etc/passwd
# (nuttx_auth.c -> NuttX getpwnam). root -> /data/home/root, intercom ->
# /data/home/intercom. Права штатно (FS_PERMISSION): chmod 700 home/.ssh +
# chmod 600 authorized_keys; homes должны быть chown соответствующему юзеру.

# --- длинная командная строка (запись authorized_keys через echo) ---
# ed25519-ключ (97 симв.) не влезает в дефолтный LINE_MAX=80; нужно >97 для
# `echo <key> > /data/home/intercom/.ssh/authorized_keys` при первичной
# настройке (ключ потом хранится на /data, персистентен).
CONFIG_LINE_MAX=256
# Host-key на writable-флешке /data (LittleFS): dropbear сам генерирует ECDSA
# P-256 при первом старте (NETUTILS_DROPBEAR_GENERATE_HOSTKEY=y) и сохраняет —
# ключ переживает reboot (нет смены host-key, StrictHostKeyChecking не нужен).
CONFIG_NETUTILS_DROPBEAR_HOSTKEY_PATH="/data/dropbear_ecdsa_host_key"

# --- /etc/passwd: статический файл (не mkpasswd) ---
# Парольная аутентификация отключена, но /etc/passwd нужен для getpwnam —
# чтобы dropbear брал реальные uid/gid/home каждого юзера. Файл запечён в
# ROMFS /etc (board-патч nuttx-esp32s3-multiuser-passwd.patch), пароли — "x".
CONFIG_LIBC_PASSWD_FILE=y
CONFIG_LIBC_PASSWD_FILEPATH="/etc/passwd"
