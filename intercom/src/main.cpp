// intercom — TCP echo server for NuttX (ESP32-S3)
//
// C++20 + boost::asio + coroutines (asio::awaitable / co_spawn).
// Listens on TCP port 9000 and echoes every received byte back.
//
// Build: CMake, cross-compiled for xtensa-esp32s3-elf against the NuttX
// export (kernel-mode user-space libs: libcxx, libc, libsched, ...).
//
// Run on target:  nsh> exec /data/intercom

#include <boost/asio.hpp>

#include <cstdio>
#include <exception>
#include <memory>
#include <utility>

namespace asio = boost::asio;
using asio::ip::tcp;

namespace {

constexpr unsigned short kListenPort = 9000;
constexpr std::size_t kBufferSize = 1024;

// Echo all incoming bytes back to the peer until the connection closes.
asio::awaitable<void> echo_session(tcp::socket socket) {
  try {
    char data[kBufferSize];
    for (;;) {
      const std::size_t n = co_await socket.async_read_some(
          asio::buffer(data, kBufferSize), asio::use_awaitable);
      if (n == 0) {
        break;  // orderly shutdown by the peer
      }
      co_await asio::async_write(socket, asio::buffer(data, n),
                                 asio::use_awaitable);
    }
  } catch (const std::exception& e) {
    std::fprintf(stderr, "echo_session: %s\n", e.what());
  }
}

asio::awaitable<void> listener() {
  const auto executor = co_await asio::this_coro::executor;
  tcp::acceptor acceptor(executor, tcp::endpoint(tcp::v4(), kListenPort));
  std::fprintf(stdout, "intercom: listening on TCP :%u\n", kListenPort);

  for (;;) {
    tcp::socket socket = co_await acceptor.async_accept(asio::use_awaitable);
    asio::co_spawn(executor, echo_session(std::move(socket)), asio::detached);
  }
}

}  // namespace

int main() {
  try {
    asio::io_context io;
    asio::co_spawn(io, listener(), asio::detached);
    io.run();
  } catch (const std::exception& e) {
    std::fprintf(stderr, "intercom: fatal: %s\n", e.what());
    return 1;
  }
  return 0;
}
