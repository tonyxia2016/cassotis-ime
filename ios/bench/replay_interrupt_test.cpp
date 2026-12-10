// Build on macOS with replay.cpp, -Iios/client -Imacos/src/embed and C++17.
// Real replay and timer, deterministic fake engine. A pending edit is followed
// by another edit and a commit whose handled poll must appear in the digest.
#include "replay.hpp"
#include "replay_interrupter.hpp"
#include "cassotis_core.h"
#include <cassert>
#include <condition_variable>
#include <iostream>

using namespace cassotis;
using namespace std::chrono_literals;
namespace {
std::mutex mutex;
std::condition_variable firedSignal;
unsigned callbacks = 0, polled = 0;
std::string commitPoll;
bool fire() {
    std::lock_guard lock(mutex);
    ++callbacks;
    firedSignal.notify_one();
    return true;
}
void awaitCalls(unsigned n) {
    std::unique_lock lock(mutex);
    assert(firedSignal.wait_for(lock, 2s, [&] { return callbacks >= n; }));
}
}
extern "C" int32_t cassotis_core_try_interrupt() { return fire(); }
extern "C" void nc_lm_measure_v1(int) {}
extern "C" void nc_lm_snapshot_v1(nc_lm_metrics_v1*) {}
extern "C" void cassotis_core_trim(int32_t) {}
extern "C" uint32_t cassotis_core_cache_census(char*, uint32_t) { return 0; }
void EngineClient::active(bool) {}
void EngineClient::disconnect() {}
void EngineClient::reset() {}
void EngineClient::surrounding(const std::string&, int32_t, bool) {}
Result EngineClient::key(const Key& k) {
    Result r;
    r.handled = true;
    if (k.special == 5) r.commit = "字"; else r.pending = true;
    return r;
}
Result EngineClient::poll() {
    Result r;
    r.handled = true;
    if (++polled == 1) awaitCalls(1); else r.completion = commitPoll;
    return r;
}
int main() {
    using Clock = ReplayInterrupter::Clock;
    {
        ReplayInterrupter timer(fire);
        const auto late = timer.arm(Clock::now() + 10s);
        const auto early = timer.arm(Clock::now());
        assert(!timer.disarm(late).fired);
        awaitCalls(1);
        assert(timer.disarm(early).hitPass);
        assert(!timer.disarm(early).fired && !timer.disarm(0).fired);
        const auto first = timer.arm(Clock::now() + 40ms);
        const auto later = timer.arm(Clock::now() + 10s);
        assert(!timer.disarm(first).fired);
        std::unique_lock lock(mutex);
        assert(!firedSignal.wait_for(lock, 80ms, [] { return callbacks > 1; }));
        assert(!timer.disarm(later).fired);
        timer.arm(Clock::now() + 10s);
    }
    assert(callbacks == 1);
    uint64_t previous = 0;
    for (const std::string value : {"甲", "乙"}) {
        callbacks = polled = 0; commitPoll = value;
        EngineClient client;
        ReplayOptions options;
        options.poll = true; options.paceMicros = 1000;
        auto r = replay(client, {{"字", "ab"}}, options);
        assert(r.error.empty() && r.keys == 3 && r.polls == 2 && r.firstHits == 1);
        assert(r.pollsInterrupted == 1 && r.pollsHitPass == 1 && r.pollsDiscarded == 1 && r.pollsApplied == 1);
        assert(!previous || r.digest != previous);
        previous = r.digest;
    }
    std::cout << "timer ownership, rearm, teardown, commit poll and digest passed\n";
}
