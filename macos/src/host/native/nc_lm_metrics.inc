// Included once per runtime. Only benchmark clients or explicit tracing enable
// the counters. A scope belongs to one synchronous ABI call on one worker.
#include "nc_lm_metrics.h"
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstdarg>
#include <unistd.h>
#include <time.h>

namespace {
// Pascal and native workers share stderr. Each trace record uses a single
// write so that concurrent metrics always remain independently parseable.
void lmWrite(const char* format, ...) __attribute__((format(printf, 1, 2)));
void lmWrite(const char* format, ...) {
    char line[512];
    va_list args;
    va_start(args, format);
    const int size = std::vsnprintf(line, sizeof(line), format, args);
    va_end(args);
    if (size > 0 && static_cast<size_t>(size) < sizeof(line))
        (void)::write(STDERR_FILENO, line, static_cast<size_t>(size));
}
using LmClock = std::chrono::steady_clock;
const bool lmLogMetrics = [] {
    const char* setting = std::getenv("CASSOTIS_LM_TRACE");
    return setting && std::string_view(setting) == "1";
}();
std::atomic<bool> lmMeasuring{lmLogMetrics};
std::atomic<uint64_t> lmTotals[NC_LM_OPERATIONS][NC_LM_METRICS]{};
std::atomic<uint64_t> lmCallSequence{0};
struct LmCall;
thread_local LmCall* lmCurrent = nullptr;
thread_local std::array<uint64_t, 7> lmTraceId{};
struct LmCall {
    int operation;
    LmCall* parent;
    bool enabled;
    uint64_t sequence = 0;
    uint64_t local[NC_LM_METRICS]{};
    explicit LmCall(int op) : operation(op), parent(lmCurrent), enabled(lmMeasuring.load(std::memory_order_relaxed)) {
        lmCurrent = enabled ? this : nullptr;
        if (enabled) {
            add(NC_LM_CALLS, 1);
            if (lmLogMetrics) sequence = lmCallSequence.fetch_add(1, std::memory_order_relaxed) + 1;
        }
    }
    void add(int metric, uint64_t n) {
        lmTotals[operation][metric].fetch_add(n, std::memory_order_relaxed);
        if (lmLogMetrics) local[metric] += n;
    }
    ~LmCall() {
        if (enabled && lmLogMetrics)
            lmWrite("lm_call_v1 svc=%llu ctx=%llu inst=%llu gen=%llu key=%llu kind=%llu task=%llu seq=%llu op=%d runs=%llu graphs=%llu inputs=%llu converted=%llu lock_ns=%llu graph_ns=%llu convert_ns=%llu memo_lookup_hits=%llu\n",
                lmTraceId[0], lmTraceId[1], lmTraceId[2], lmTraceId[3], lmTraceId[4], lmTraceId[5], lmTraceId[6],
                sequence, operation, local[NC_LM_RUNS], local[NC_LM_GRAPHS], local[NC_LM_INPUT_ROWS],
                local[NC_LM_CONVERTED_ROWS], local[NC_LM_LOCK_NS], local[NC_LM_GRAPH_NS], local[NC_LM_CONVERT_NS], local[NC_LM_MEMO_LOOKUP_HITS]);
        lmCurrent = parent;
    }
};
inline void lmCount(int metric, uint64_t n = 1) {
    if (lmCurrent) lmCurrent->add(metric, n);
}
inline LmClock::time_point lmStart() { return lmCurrent ? LmClock::now() : LmClock::time_point{}; }
inline void lmElapsed(int metric, LmClock::time_point start) {
    if (lmCurrent) lmCount(metric, std::chrono::duration_cast<std::chrono::nanoseconds>(LmClock::now() - start).count());
}
// CLOCK_UPTIME_RAW shares the mach_absolute_time origin of the Pascal trace.
inline uint64_t lmTraceTime() { return lmLogMetrics ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0; }
inline void lmInterval(const char* name, uint64_t start, int64_t rows) {
    if (!lmLogMetrics) return;
    lmWrite("lm_interval_v1 task=%llu kind=%llu event=%s begin_ns=%llu end_ns=%llu rows=%lld\n",
        lmTraceId[6], lmTraceId[5], name, start, lmTraceTime(), rows);
}

}
extern "C" CASSOTIS_EXPORT void nc_lm_trace_id_v1(const uint64_t* id) { std::copy_n(id, lmTraceId.size(), lmTraceId.begin()); }
extern "C" CASSOTIS_EXPORT void nc_lm_measure_v1(int enabled) { lmMeasuring.store(enabled || lmLogMetrics); }
extern "C" CASSOTIS_EXPORT void nc_lm_snapshot_v1(nc_lm_metrics_v1* out) {
    if (!out) return;
    for (int op = 0; op < NC_LM_OPERATIONS; ++op)
        for (int m = 0; m < NC_LM_METRICS; ++m)
            out->values[op][m] = lmTotals[op][m].load(std::memory_order_relaxed);
}
