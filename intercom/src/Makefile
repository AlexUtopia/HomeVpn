include $(APPDIR)/Make.defs

PROGNAME  = $(CONFIG_EXAMPLES_INTERCOM_PROGNAME)
PRIORITY  = $(CONFIG_EXAMPLES_INTERCOM_PRIORITY)
STACKSIZE = $(CONFIG_EXAMPLES_INTERCOM_STACKSIZE)
MODULE    = $(CONFIG_EXAMPLES_INTERCOM)

MAINSRC = intercom_main.cxx

# Boost 1.93 headers (header-only for asio + system; no compiled libs needed).
# NUTTX_BOOST_INCDIR is exported by the build orchestrator
# (intercom/lib/bash/packages/nuttx.include.sh).
BOOST_INCDIR ?= $(NUTTX_BOOST_INCDIR)

CXXFLAGS += ${INCDIR_PREFIX}$(BOOST_INCDIR)
# C++20 coroutines are experimental in GCC 14 and need an explicit flag.
CXXFLAGS += -fcoroutines

# NuttX provides POSIX threads, but boost::asio does not auto-detect them
# (it keys off __unix__/_POSIX_THREADS which NuttX does not define).
CXXFLAGS += -DBOOST_ASIO_HAS_PTHREADS
# NuttX uses emulated TLS (CONFIG_TLS_EMUTLS); the GNU xtensa toolchain emits
# native TLS (THREADPTR) for `thread_local`, but THREADPTR is not set up
# (CONFIG_SCHED_THREAD_LOCAL is off) -> crash. Force asio to use pthread keys
# (posix_tss_ptr) instead of the thread_local keyword.
CXXFLAGS += -DBOOST_ASIO_DISABLE_THREAD_KEYWORD_EXTENSION
# We use raw sockets, not socket streams; libc++ <streambuf> is incomplete
# on NuttX, so drop the iostream-based socket streambuf support.
CXXFLAGS += -DBOOST_ASIO_NO_IOSTREAM

include $(APPDIR)/Application.mk
