// Host-app benchmark of the production native continuation entry point.
#import "TabRowsProbe.h"
#include "../replay.hpp"
#include "../../../macos/src/host/native/nc_lm_metrics.h"
#include <array>
#include <charconv>
#include <chrono>
#include <cstring>
#include <fstream>
#include <memory>
#include <stdexcept>
#include <string_view>
#include <sys/resource.h>

extern "C" void* nc_lm_create(const char*, int, char*, int);
extern "C" void nc_lm_destroy(void*);
extern "C" int nc_lm_continue_threshold(void*, const char16_t*, const char16_t*, int, double,
    char16_t*, int, float*, int, char*, int);

namespace {
struct Request { double cutoff; std::u16string context, prefix; };
struct Result {
    std::array<char16_t, 8> text{};
    std::array<float, 3> logp{};
    int count{};
    double ms{};
};

std::u16string decode(std::string_view hex) {
    if (hex.size() % 4) throw std::runtime_error("incomplete UTF-16 unit");
    std::u16string text;
    for (size_t i = 0; i < hex.size(); i += 4) {
        uint16_t unit{};
        const char* end = hex.data() + i + 4;
        const auto r = std::from_chars(hex.data() + i, end, unit, 16);
        if (r.ec != std::errc{} || r.ptr != end) throw std::runtime_error("invalid UTF-16 hex");
        text.push_back(static_cast<char16_t>(unit));
    }
    return text;
}

std::vector<Request> loadRequests(NSString* path) {
    std::ifstream input(path.fileSystemRepresentation);
    std::vector<Request> requests;
    for (std::string line; std::getline(input, line);) {
        std::string_view row(line);
        const auto a = row.find('\t'), b = a == row.npos ? row.npos : row.find('\t', a + 1);
        if (b == row.npos) throw std::runtime_error("invalid request fields");
        const auto cutoff = row.substr(0, a);
        if (cutoff != "0.7" && cutoff != "0.85") throw std::runtime_error("invalid cutoff");
        requests.push_back({cutoff == "0.7" ? 0.70 : 0.85, decode(row.substr(a + 1, b - a - 1)), decode(row.substr(b + 1))});
    }
    if (requests.size() != 530) throw std::runtime_error("expected 530 public Tab requests");
    return requests;
}

void invoke(void* model, const Request& request, Result& result) {
    char error[1024]{};
    result.count = nc_lm_continue_threshold(model, request.context.c_str(), request.prefix.c_str(),
        3, request.cutoff, result.text.data(), result.text.size(), result.logp.data(), 0, error, sizeof error);
    if (result.count < 0 || result.count > 3) throw std::runtime_error(error[0] ? error : "invalid continuation count");
}

double cpuSeconds() {
    rusage usage{};
    if (getrusage(RUSAGE_SELF, &usage) != 0) throw std::runtime_error("getrusage failed");
    return usage.ru_utime.tv_sec + usage.ru_stime.tv_sec + (usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6;
}

NSDictionary* run(NSString* directory, NSString* path) {
    using Clock = std::chrono::steady_clock;
    const auto requests = loadRequests(path);
    char error[1024]{};
    std::unique_ptr<void, decltype(&nc_lm_destroy)> model(
        nc_lm_create(directory.fileSystemRepresentation, 1, error, sizeof error), nc_lm_destroy);
    if (!model) throw std::runtime_error(error);
    Result warmup;
    for (size_t i = 0; i < 3; ++i) invoke(model.get(), requests[i], warmup);
    std::vector<Result> outputs(requests.size());
    nc_lm_metrics_v1 before{}, after{};
    nc_lm_snapshot_v1(&before);
    nc_lm_measure_v1(1);
    struct StopMeasurement { ~StopMeasurement() { nc_lm_measure_v1(0); } } stop;
    const auto startMemory = cassotis::memorySnapshot();
    const auto startEnergy = cassotis::taskEnergyNanojoules();
    const double startCPU = cpuSeconds();
    const auto start = Clock::now();
    for (size_t i = 0; i < requests.size(); ++i) {
        const auto key = Clock::now();
        invoke(model.get(), requests[i], outputs[i]);
        outputs[i].ms = std::chrono::duration<double, std::milli>(Clock::now() - key).count();
    }
    const double seconds = std::chrono::duration<double>(Clock::now() - start).count();
    const double cpu = cpuSeconds() - startCPU;
    const auto endEnergy = cassotis::taskEnergyNanojoules();
    const auto endMemory = cassotis::memorySnapshot();
    nc_lm_snapshot_v1(&after);
    auto delta = [&](int metric) { return after.values[NC_LM_CONTINUE][metric] - before.values[NC_LM_CONTINUE][metric]; };
    NSMutableArray* cases = [NSMutableArray arrayWithCapacity:outputs.size()];
    NSMutableArray* times = [NSMutableArray arrayWithCapacity:outputs.size()];
    for (const auto& result : outputs) {
        NSString* text = [[NSString alloc] initWithCharacters:reinterpret_cast<const unichar*>(result.text.data())
            length:std::char_traits<char16_t>::length(result.text.data())];
        NSMutableArray* bits = [NSMutableArray arrayWithCapacity:result.count];
        for (int i = 0; i < result.count; ++i) {
            uint32_t value;
            std::memcpy(&value, &result.logp[i], sizeof value);
            [bits addObject:@(value)];
        }
        [cases addObject:@[text, bits]];
        [times addObject:@(result.ms)];
    }
    return @{@"cases":cases, @"call_ms":times, @"seconds":@(seconds), @"cpu_s":@(cpu),
        @"process_energy_nj":@(startEnergy && endEnergy >= startEnergy ? endEnergy - startEnergy : 0),
        @"start_bytes":@(startMemory.footprint), @"end_bytes":@(endMemory.footprint), @"peak_bytes":@(endMemory.footprintPeak),
        @"calls":@(delta(NC_LM_CALLS)), @"graphs":@(delta(NC_LM_GRAPHS)), @"input_rows":@(delta(NC_LM_INPUT_ROWS)),
        @"converted_rows":@(delta(NC_LM_CONVERTED_ROWS)), @"convert_ns":@(delta(NC_LM_CONVERT_NS)), @"graph_ns":@(delta(NC_LM_GRAPH_NS))};
}
}

@implementation TabRowsProbe
+ (NSString *)runModel:(NSString *)directory requests:(NSString *)path label:(NSString *)label {
    NSDictionary* report;
    try { report = @{@"label":label, @"tab_rows":run(directory, path)}; }
    catch (const std::exception& e) { report = @{@"label":label, @"error":[NSString stringWithUTF8String:e.what()]}; }
    NSData* json = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
    return [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
}
@end
