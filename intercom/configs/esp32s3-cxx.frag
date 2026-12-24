# C++ runtime (LLVM libc++) + приложение intercom (Фаза 4).
#
# intercom собирается как builtin-приложение (в nuttx_user.bin), использует
# boost::asio (header-only) + C++20 корутины (asio::awaitable / co_spawn).

# --- C++ компилятор + LLVM libc++ ---
CONFIG_HAVE_CXX=y
CONFIG_LIBCXX=y
CONFIG_LIBCXXABI=y
# исключения (intercom использует try/catch) + RTTI
CONFIG_CXX_EXCEPTION=y
CONFIG_CXX_RTTI=y
# LIBCXX требует TLS_NELEM > 0. В NuttX это же число лимитирует pthread-ключи
# (pthread_key_create идёт по ta_tlsdtor[CONFIG_TLS_NELEM]); boost::asio в
# posix_tss_ptr создаёт pthread-ключи, при 1 ключе повторный вызов даёт EAGAIN
# и кидает исключение на этапе статической инициализации. Ставим с запасом.
CONFIG_TLS_NELEM=8
# libc++ использует atexit() для регистрации деструкторов std::error_category
# (system_category/generic_category). При 0 atexit() не собирается.
CONFIG_LIBC_MAX_EXITFUNS=8

# --- приложение intercom (examples/intercom, boost::asio TCP echo :9000) ---
CONFIG_EXAMPLES_INTERCOM=y
