//***************************************************************************
// intercom/src/intercom_main.cxx
//
// intercom — TCP echo server for NuttX (ESP32-S3, PROTECTED build).
//
// C++20 + boost::asio (header-only) + coroutines (asio::awaitable / co_spawn)
// + exceptions. Listens on TCP port 9000 and echoes every received byte back.
//
// Boost 1.93 is header-only for asio + system (no compiled libs needed).
// Boost headers are picked up via BOOST_INCDIR in the Makefile.
//
// Licensed to the Apache Software Foundation (ASF) under one or more
// contributor license agreements.  See the NOTICE file distributed with
// this work for additional information regarding copyright ownership.  The
// ASF licenses this file to you under the Apache License, Version 2.0 (the
// "License"); you may not use this file except in compliance with the
// License.  You may obtain a copy of the License at
//
// http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
//***************************************************************************

#include <boost/asio.hpp>

#include <cstdio>
#include <exception>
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

extern "C" int main(int argc, char *argv[]) {
  (void)argc;
  (void)argv;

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
