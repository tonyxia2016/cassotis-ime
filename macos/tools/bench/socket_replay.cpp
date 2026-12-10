// Replays a corpus against a running cassotis-engine over its socket, the way the
// macOS input method drives it: one key at a time, the next one a fixed pace after
// the previous result, and in between the input method's 25 ms tick, which sends a
// poll while a result is pending and takes its answer on a later tick
// (EngineClient::sendPoll / takePoll). Each key is timed from the moment it is due
// to its result, so a key held up behind a poll counts in full.
//
//   socket_replay --socket ./s/engine.sock --corpus ../../ios/bench/corpus.tsv \
//       [--keys 1519] [--pace-us 170000] [--label name] [--output result.json]
//
// Whole sentences are replayed, from the first and round again, until at least
// --keys keys: 1519 is ios/bench/corpus.tsv once. --pace-us 0 types continuously
// and times each key from when it is sent.
//
// To compare what two engine configurations show rather than how fast:
// --settle-ms N polls after every key until nothing is pending (at most N ms) and
// only then waits the pace; --completions FILE writes, for every key once settled,
// the composition, the first candidate and the Tab completion with its source.
//
// --frame-order state-key includes the preflight used by the input session.
// --events FILE records numeric per-key timings and settlement without text.
// --edit-pattern retype deletes and retypes the last letter before every commit.
// Build: xcrun clang++ -std=c++20 -O2 tools/bench/socket_replay.cpp
//        src/macos/EngineClient.cpp -o build/socket_replay
#include "../../src/macos/EngineClient.hpp"
#include "prediction_replay.hpp"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <fstream>
#include <iomanip>
#include <string>
#include <thread>
#include <vector>

using namespace cassotis;
using clock_type = std::chrono::steady_clock;

namespace {
struct Sentence {
    std::string target, keys;
};

std::vector<Sentence> load(const std::string &path) {
    std::vector<Sentence> rows;
    std::ifstream in(path);
    std::string line;
    while (std::getline(in, line)) {
        auto tab = line.find('\t');
        if (tab == std::string::npos) continue;
        rows.push_back({line.substr(0, tab), line.substr(tab + 1)});
    }
    return rows;
}

double percentile(std::vector<double> values, double q) {
    if (values.empty()) return 0;
    std::sort(values.begin(), values.end());
    return values[std::min(values.size() - 1, size_t(q * double(values.size())))];
}
}  // namespace

// A field of the --completions log: tabs and line breaks would split it.
std::string field(std::string text) {
    std::replace_if(text.begin(), text.end(), [](char c) { return c == '\t' || c == '\n' || c == '\r'; }, ' ');
    return text;
}

int main(int argc, char **argv) {
    std::string socket, corpus, label = "socket", output, completions, tracePath, eventsPath, frameOrder = "direct";
    std::string editPattern = "plain";
    unsigned maxKeys = 1519, predictionRuns = 0;
    long paceMicros = 170000, settleMillis = 0;
    for (int i = 1; i + 1 < argc; i += 2) {
        std::string name = argv[i], value = argv[i + 1];
        if (name == "--prediction-replay") predictionRuns = unsigned(std::stoul(value));
        else if (name == "--socket") socket = value;
        else if (name == "--corpus") corpus = value;
        else if (name == "--keys") maxKeys = unsigned(std::stoul(value));
        else if (name == "--pace-us") paceMicros = std::stol(value);
        else if (name == "--settle-ms") settleMillis = std::stol(value);
        else if (name == "--input-trace") tracePath = value;
        else if (name == "--events") eventsPath = value;
        else if (name == "--frame-order") frameOrder = value;
        else if (name == "--edit-pattern") editPattern = value;
        else if (name == "--completions") completions = value;
        else if (name == "--label") label = value;
        else if (name == "--output") output = value;
        else { std::fprintf(stderr, "unknown option %s\n", name.c_str()); return 2; }
    }
    if (frameOrder != "direct" && frameOrder != "state-key") return 2;
    if (editPattern != "plain" && editPattern != "retype") return 2;
    if (predictionRuns) return runPredictionReplay(socket, predictionRuns);
    auto rows = load(corpus);
    if (socket.empty() || rows.empty()) { std::fprintf(stderr, "need --socket and --corpus\n"); return 2; }
    EngineClient client;
    if (!client.connect(socket)) { std::fprintf(stderr, "cannot connect to %s\n", socket.c_str()); return 1; }

    const auto pace = std::chrono::microseconds(paceMicros);
    const auto tick = std::chrono::milliseconds(25);
    std::vector<double> latency, settleWait, editLatency, commitLatency;
    unsigned settleTimeouts = 0;
    std::ofstream events;
    if (!eventsPath.empty()) {
        events.open(eventsPath);
        if (!events) return 2;
        events << "key\tkind\tgeneration_before\tgeneration_after_key\tgeneration_final\tpoll_outstanding"
                  "\tstate_ms\tkey_ms\tend_to_end_ms\twait_ms\tsettled\tpending\tsettle_timeout\tcompletion_source\tcandidate_revision\n";
    }
    auto ms = [](auto interval) { return std::chrono::duration<double, std::milli>(interval).count(); };
    unsigned keys = 0, sentences = 0, firstHits = 0, pendingKeys = 0;
    unsigned pollsSent = 0, pollsAnswered = 0, pollsApplied = 0, pollsDropped = 0;
    unsigned backspaces = 0, tabsBeforeCommit = 0;
    bool pending = false;
    Result shown;  // what the input method would draw: a key's result, then each poll's
    auto ready = clock_type::now();
    std::ofstream trace;
    if (!tracePath.empty()) {
        trace.open(tracePath);
        if (!trace) { std::fprintf(stderr, "could not open input trace\n"); return 2; }
    }
    std::ofstream log;
    if (!completions.empty()) log.open(completions);

    auto take = [&](const Result &answer) {
        ++pollsAnswered;
        if (!answer.handled) return false;
        ++pollsApplied;
        pending = answer.pending;
        shown = answer;
        return true;
    };
    // The input method's tick until the next key is due: poll while pending.
    auto waitUntil = [&](clock_type::time_point due) {
        while (clock_type::now() < due) {
            if (pending) {
                Result answer;
                if (client.takePoll(answer)) {
                    take(answer);
                } else if (!client.pollOutstanding()) {
                    client.sendPoll();
                    ++pollsSent;
                }
            }
            std::this_thread::sleep_until(std::min(due, clock_type::now() + tick));
        }
    };
    // --settle-ms: poll until nothing is pending. An answer with nothing new (a
    // background task still running) is asked again a tick later.
    auto settle = [&] {
        auto until = clock_type::now() + std::chrono::milliseconds(settleMillis);
        while (pending && clock_type::now() < until) {
            if (!client.pollOutstanding()) { client.sendPoll(); ++pollsSent; }
            Result answer;
            if (client.takePoll(answer, 25) && !take(answer)) std::this_thread::sleep_for(tick);
        }
    };
    auto press = [&](const Key &key) {
        auto due = ready + pace;
        waitUntil(due);
        if (key.special == 5 && !shown.completion.empty()) ++tabsBeforeCommit;
        bool outstanding = client.pollOutstanding();
        auto start = paceMicros ? due : clock_type::now();
        const auto generationBefore = client.generation();
        const auto stateStart = clock_type::now();
        if (frameOrder == "state-key") (void)client.state(false);
        const auto keyStart = clock_type::now();
        Result r = client.key(key);  // an outstanding poll's answer is read and dropped first
        const auto keyEnd = clock_type::now();
        const auto generationAtKey = client.generation();
        if (outstanding) ++pollsDropped;
        latency.push_back(ms(keyEnd - start));
        (key.special == 5 ? commitLatency : editLatency).push_back(latency.back());
        ready = keyEnd;
        ++keys;
        pending = r.pending;
        shown = r;
        if (r.pending) ++pendingKeys;
        // As the input method: a pending result starts its poll at once.
        if (r.pending && !client.pollOutstanding()) { client.sendPoll(); ++pollsSent; }
        double waited = 0;
        if (settleMillis) {
            const auto before = clock_type::now();
            settle();
            ready = clock_type::now();
            waited = ms(ready - before);
            settleWait.push_back(waited);
            if (pending) ++settleTimeouts;
        }
        if (events.is_open())
            events << keys << '\t' << (key.special == 5 ? "commit" : key.special == 1 ? "backspace" : "edit") << '\t' << generationBefore
                   << '\t' << generationAtKey << '\t' << client.generation() << '\t' << outstanding
                   << '\t' << ms(keyStart - stateStart) << '\t' << ms(keyEnd - keyStart)
                   << '\t' << latency.back() << '\t' << waited << '\t' << !pending << '\t' << pending
                   << '\t' << (settleMillis && pending) << '\t' << int(shown.completionSource)
                   << '\t' << shown.candidateRevision << '\n';
        if (log.is_open())
            log << sentences << '\t' << keys << '\t' << field(shown.preedit) << '\t'
                << field(shown.candidates.empty() ? "" : shown.candidates.front().text) << '\t'
                << field(shown.completion) << '\t' << int(shown.completionSource) << '\n';
        if (trace.is_open()) {
            trace << keys << ' ' << r.handled << ' ' << std::quoted(r.commit) << ' '
                  << std::quoted(shown.preedit) << ' ' << std::quoted(shown.query) << ' '
                  << std::quoted(shown.completion) << ' ' << int(shown.completionSource) << ' '
                  << shown.selected << ' ' << shown.page << ' ' << shown.pages;
            for (const auto &candidate : shown.candidates)
                trace << ' ' << std::quoted(candidate.text) << ' ' << std::quoted(candidate.comment)
                      << ' ' << int(candidate.source) << ' ' << int(candidate.kind);
            trace << '\n';
            // A manual typist ignores the menu drawn after the normal commit.
            if (r.predictionMode == PredictionMode::Commit)
                client.observePrediction(r.predictionToken, sentences + 1, keys, r.commit);
        }
        return r;
    };

    client.active(true);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wfor-loop-analysis"
    for (size_t i = 0; keys < maxKeys; i = (i + 1) % rows.size()) {  // press() counts keys
        const Sentence &s = rows[i];
        client.reset();
        pending = false;
        for (char c : s.keys) {
            Key k; k.text = std::string(1, c);
            press(k);
        }
        if (editPattern == "retype" && !s.keys.empty()) {
            Key erase;
            erase.special = 1;
            press(erase);
            ++backspaces;
            Key repeat;
            repeat.text = s.keys.back();
            press(repeat);
        }
        Key space; space.special = 5;
        Result r = press(space);
        firstHits += r.commit == s.target;
        ++sentences;
    }
#pragma clang diagnostic pop

    char json[2048];
    std::snprintf(json, sizeof json,
        "{\"measurement_version\": 2, \"label\": \"%s\", \"keys\": %u, \"sentences\": %u, \"first_hits\": %u, \"first_rate\": %.4f,\n"
        " \"pace_us\": %ld, \"pending_keys\": %u, \"p50_ms\": %.2f, \"p95_ms\": %.2f, \"p99_ms\": %.2f, \"worst_ms\": %.2f,\n"
        " \"polls_sent\": %u, \"polls_answered\": %u, \"polls_applied\": %u, \"polls_dropped\": %u,\n"
        " \"frame_order\": \"%s\", \"settle_budget_ms\": %ld, \"settle_timeouts\": %u, \"settle_p95_ms\": %.2f,\n"
        " \"backspaces\": %u, \"tabs_visible_before_commit\": %u, \"edit_p99_ms\": %.2f, \"commit_p99_ms\": %.2f}\n",
        label.c_str(), keys, sentences, firstHits, sentences ? double(firstHits) / sentences : 0.0,
        paceMicros, pendingKeys, percentile(latency, 0.5), percentile(latency, 0.95), percentile(latency, 0.99),
        latency.empty() ? 0.0 : *std::max_element(latency.begin(), latency.end()),
        pollsSent, pollsAnswered, pollsApplied, pollsDropped, frameOrder.c_str(), settleMillis, settleTimeouts,
        percentile(settleWait, .95), backspaces, tabsBeforeCommit, percentile(editLatency, .99), percentile(commitLatency, .99));
    std::fputs(json, stdout);
    if (!output.empty()) { std::ofstream(output) << json; }
    return 0;
}
