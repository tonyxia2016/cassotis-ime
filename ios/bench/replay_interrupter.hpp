// A timer belongs to exactly one editing key. disarm returns its outcome once.
// An unarmed key (e.g. space) cannot consume the preceding edit's result.
#pragma once
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <mutex>
#include <thread>
#include <utility>

namespace cassotis {
class ReplayInterrupter {
public:
    using Clock = std::chrono::steady_clock;
    using Ticket = uint64_t;
    struct Outcome { bool fired = false, hitPass = false; };

    explicit ReplayInterrupter(std::function<bool()> interrupt)
        : interrupt_(std::move(interrupt)), worker_([this] { run(); }) {}
    ~ReplayInterrupter() {
        {
            std::lock_guard lock(mutex_);
            quit_ = true;
        }
        changed_.notify_one();
        worker_.join();
    }
    Ticket arm(Clock::time_point deadline) {
        std::lock_guard lock(mutex_);
        deadline_ = deadline;
        ++ticket_;
        armed_ = true;
        outcome_ = {};
        changed_.notify_one();
        return ticket_;
    }
    Outcome disarm(Ticket ticket) {
        std::lock_guard lock(mutex_);
        if (!ticket || ticket != ticket_) return {};
        armed_ = false;
        changed_.notify_one();
        return std::exchange(outcome_, {});
    }
private:
    void run() {
        std::unique_lock lock(mutex_);
        while (!quit_) {
            changed_.wait(lock, [this] { return quit_ || armed_; });
            if (quit_) break;
            const auto ticket = ticket_;
            const auto deadline = deadline_;
            if (changed_.wait_until(lock, deadline, [&] { return quit_ || !armed_ || ticket_ != ticket; }))
                continue;
            // Only signals the engine. Keep ownership through this short call
            // so disarm cannot return before a fired interrupt has been issued.
            outcome_ = {true, interrupt_()};
            armed_ = false;
        }
    }
    std::function<bool()> interrupt_;
    std::mutex mutex_;
    std::condition_variable changed_;
    Ticket ticket_ = 0;
    Clock::time_point deadline_{};
    bool armed_ = false, quit_ = false;
    Outcome outcome_{};
    std::thread worker_;
};
}
