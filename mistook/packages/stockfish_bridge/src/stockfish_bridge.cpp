// In-process Stockfish with UCI over in-memory streams. See stockfish_bridge.h.

#include "stockfish_bridge.h"

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <iostream>
#include <memory>
#include <mutex>
#include <streambuf>
#include <string>
#include <thread>

#include "stockfish/src/attacks.h"
#include "stockfish/src/misc.h"
#include "stockfish/src/position.h"
#include "stockfish/src/tune.h"
#include "stockfish/src/uci.h"

namespace {

// A thread-safe FIFO of text lines. close() wakes every waiter; pop() then
// drains what is left and reports end of stream.
class LineQueue {
   public:
    void push(std::string line) {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            lines_.push_back(std::move(line));
        }
        cv_.notify_one();
    }

    // Returns 1 with a line, 0 on timeout, -1 when closed and empty.
    int pop(std::string& out, int timeout_ms) {
        std::unique_lock<std::mutex> lock(mutex_);
        auto ready = [this] { return !lines_.empty() || closed_; };
        if (timeout_ms < 0)
            cv_.wait(lock, ready);
        else if (!cv_.wait_for(lock, std::chrono::milliseconds(timeout_ms), ready))
            return 0;
        if (lines_.empty())
            return -1;
        out = std::move(lines_.front());
        lines_.pop_front();
        return 1;
    }

    void open() {
        std::lock_guard<std::mutex> lock(mutex_);
        closed_ = false;
    }

    void close() {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            closed_ = true;
        }
        cv_.notify_all();
    }

   private:
    std::mutex              mutex_;
    std::condition_variable cv_;
    std::deque<std::string> lines_;
    bool                    closed_ = false;
};

LineQueue g_input;   // app -> engine
LineQueue g_output;  // engine -> app

// std::cin replacement: each underflow blocks for the next queued command.
class InputBuf : public std::streambuf {
   protected:
    int_type underflow() override {
        if (gptr() < egptr())
            return traits_type::to_int_type(*gptr());
        std::string line;
        if (g_input.pop(line, -1) != 1)
            return traits_type::eof();
        current_ = std::move(line);
        current_.push_back('\n');
        setg(&current_[0], &current_[0], &current_[0] + current_.size());
        return traits_type::to_int_type(*gptr());
    }

   private:
    std::string current_;
};

// std::cout replacement: splits the byte stream into lines for g_output.
class OutputBuf : public std::streambuf {
   protected:
    int_type overflow(int_type ch) override {
        if (!traits_type::eq_int_type(ch, traits_type::eof()))
        {
            char c = traits_type::to_char_type(ch);
            xsputn(&c, 1);
        }
        return traits_type::not_eof(ch);
    }

    std::streamsize xsputn(const char* s, std::streamsize n) override {
        std::lock_guard<std::mutex> lock(mutex_);
        for (std::streamsize i = 0; i < n; ++i)
        {
            if (s[i] == '\n')
            {
                g_output.push(std::move(pending_));
                pending_.clear();
            }
            else if (s[i] != '\r')
                pending_.push_back(s[i]);
        }
        return n;
    }

    int sync() override { return 0; }

   private:
    std::mutex  mutex_;
    std::string pending_;
};

InputBuf          g_in_buf;
OutputBuf         g_out_buf;
std::atomic<bool> g_running{false};
std::mutex        g_start_mutex;

char  g_arg0[] = "stockfish";
char* g_argv[] = {g_arg0, nullptr};

void engine_main() {
    using namespace Stockfish;

    static bool tables_ready = false;
    if (!tables_ready)
    {
        Attacks::init();
        Position::init();
        tables_ready = true;
    }

    std::cout << engine_info() << std::endl;

    {
        auto uci = std::make_unique<UCIEngine>(CommandLine(1, g_argv));
        Tune::init(uci->engine_options());
        uci->loop();
    }

    g_running = false;
    g_output.close();
}

}  // namespace

extern "C" {

int32_t sf_start(void) {
    std::lock_guard<std::mutex> lock(g_start_mutex);
    if (g_running)
        return 1;

    std::cin.rdbuf(&g_in_buf);
    std::cout.rdbuf(&g_out_buf);
    g_input.open();
    g_output.open();
    g_running = true;
    std::thread(engine_main).detach();
    return 0;
}

void sf_send(const char* line) {
    if (line == nullptr)
        return;
    std::string s(line);
    while (!s.empty() && (s.back() == '\n' || s.back() == '\r'))
        s.pop_back();
    g_input.push(std::move(s));
}

int32_t sf_read_line(char* buf, int32_t cap, int32_t timeout_ms) {
    std::string line;
    int         r = g_output.pop(line, timeout_ms);
    if (r == 0)
        return -1;
    if (r < 0)
        return -2;
    if (buf != nullptr && cap > 0)
    {
        size_t n = line.size() < static_cast<size_t>(cap - 1) ? line.size()
                                                               : static_cast<size_t>(cap - 1);
        std::memcpy(buf, line.data(), n);
        buf[n] = '\0';
    }
    return static_cast<int32_t>(line.size());
}

int32_t sf_is_running(void) { return g_running ? 1 : 0; }

}  // extern "C"
