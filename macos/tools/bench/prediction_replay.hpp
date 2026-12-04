// --prediction-replay N exercises the real wire protocol. Run against an isolated
// helper and a temporary user dictionary: ordinary pinyin selection learns.
#pragma once
#include "../../src/macos/EngineClient.hpp"
#include <algorithm>
#include <chrono>
#include <cstdio>

namespace prediction_replay {
using namespace cassotis;
inline void check(bool value, const char *message) {
    if (!value) throw std::runtime_error(message);
}

struct Editor {
    EngineClient client;
    uint64_t epoch = 1, sequence = 1;
    std::string body;
    Result shown;

    void reset() {
        ++epoch;
        body.clear();
        shown = {};
        client.reset();
        client.surrounding("", 0);
    }
    void type(const std::string &pinyin) {
        for (char ch : pinyin) {
            Key key; key.text.assign(1, ch);
            ++sequence;
            shown = client.key(key);
            check(shown.handled && shown.commit.empty(), "letter was dropped or committed");
        }
    }
    Result selectWord(const std::string &word) {
        auto item = std::find_if(shown.candidates.begin(), shown.candidates.end(),
            [&](const Candidate &c) { return c.text == word; });
        check(item != shown.candidates.end(), "missing pinyin candidate");
        auto result = client.candidateAction(shown.candidateRevision, shown.page,
            int32_t(item - shown.candidates.begin()), false, shown.query, *item);
        check(result.commit == word, "pinyin selection mismatch");
        body += result.commit;
        ++sequence;
        return result;
    }
    Result observe(const Result &result) {
        check(result.predictionToken != 0, "missing commit observation token");
        return client.observePrediction(result.predictionToken, epoch, sequence, body);
    }
    Result choose(const std::string &word) {
        const auto snapshot = shown;
        auto item = std::find_if(snapshot.candidates.begin(), snapshot.candidates.end(),
            [&](const Candidate &c) { return c.text == word; });
        if (item == snapshot.candidates.end()) {
            std::string available;
            for (const auto &candidate : snapshot.candidates) available += " " + candidate.text;
            throw std::runtime_error("after " + body + ", missing " + word + " among:" + available);
        }
        int slot = int(item - snapshot.candidates.begin());
        auto result = client.choosePrediction(snapshot.predictionToken, epoch, ++sequence,
            snapshot.candidateRevision, slot, word);
        check(result.predictionMode == PredictionMode::Append && result.commit == word, "append failed");
        check(client.choosePrediction(snapshot.predictionToken, epoch, sequence, snapshot.candidateRevision,
            slot, word).commit.empty(), "duplicate selection committed");
        body += result.commit;
        shown = observe(result);
        return result;
    }
};

inline double millis(std::chrono::steady_clock::duration value) {
    return std::chrono::duration<double, std::milli>(value).count();
}
inline double p95(std::vector<double> values) {
    std::sort(values.begin(), values.end());
    return values.at((values.size() - 1) * 95 / 100);
}
} // namespace prediction_replay

inline int runPredictionReplay(const std::string &socket, unsigned runs) {
    using namespace prediction_replay;
    using Clock = std::chrono::steady_clock;
    Editor e;
    try {
        check(e.client.connect(socket), "could not connect to the test helper");
        const State original = e.client.state();
        check(original.predictionCapable, "helper lacks prediction");
        e.client.active(true);
        auto settings = original;
        settings.dictionary = 0; settings.mode = 0; settings.scheme = 0;
        settings.predictionEnabled = true;
        e.client.setState(settings);
        check(e.client.state(false).predictionEnabled, "preference was not saved");
        std::vector<double> times, total;
        for (unsigned n = 0; n < runs; ++n) {
            e.reset(); e.type("nuli");
            auto start = Clock::now();
            auto commit = e.selectWord("努力");
            auto observed = Clock::now();
            e.shown = e.observe(commit);
            times.push_back(millis(Clock::now() - observed));
            total.push_back(millis(Clock::now() - start));
            check(e.shown.predictionMode == PredictionMode::List && e.shown.selected == -1 &&
                e.shown.candidates.size() == 5 && e.shown.candidates[0].text == "学习", "wrong first snapshot");
            if (n) continue;
            auto snapshot = e.shown;
            check(!e.observe(commit).handled, "observation token reused");
            check(!e.client.choosePrediction(snapshot.predictionToken, e.epoch + 1, e.sequence + 1,
                snapshot.candidateRevision, 0, "学习").handled, "cross-document selection");
            check(!e.client.choosePrediction(snapshot.predictionToken, e.epoch, e.sequence + 1,
                snapshot.candidateRevision, 0, "工作").handled, "mismatched slot accepted");
            e.choose("学习"); e.choose("方法");
            check(e.body == "努力学习方法", "continuous append mismatch");
            e.reset(); e.type("nuli"); e.shown = e.observe(e.selectWord("努力"));
            auto old = e.shown;
            e.type("m");
            check(e.shown.preedit == "m", "first letter lost or duplicated");
            e.client.cancelPrediction(old.predictionToken, e.epoch, e.sequence);
            check(!e.client.choosePrediction(old.predictionToken, e.epoch, e.sequence,
                old.candidateRevision, 0, "学习").handled, "stale selection was accepted");
            e.type("ingtian"); e.selectWord("明天");
            check(e.body == "努力明天", "manual input mismatch");
            e.reset(); e.type("nihao"); e.shown = e.observe(e.selectWord("你好"));
            check(e.shown.candidates.empty(), "single-character suffix escaped filter");
            e.reset(); e.type("yaopin"); e.shown = e.observe(e.selectWord("药品"));
            e.choose("监督");
            check(e.shown.candidates.size() == 5 && e.shown.candidates.front().text == "管理局",
                "two-word anchor did not precede the one-word fallback");
            e.choose("管理");
            check(!e.shown.candidates.empty() && e.shown.candidates.front().text == "委员会",
                "long anchor lost priority after a second selection");
            e.choose("委员会");
            check(e.body == "药品监督管理委员会", "multiword chain mismatch");
            e.reset(); e.type("zhonghua"); e.shown = e.observe(e.selectWord("中华"));
            e.choose("人民共和国");
            check(!e.shown.candidates.empty() && e.shown.candidates.front().text == "成立",
                "the segment path of a multiword suffix was lost");
        }
        settings.predictionEnabled = false;
        e.client.setState(settings);
        e.reset(); e.type("nuli");
        check(e.selectWord("努力").predictionToken == 0, "disabled setting generated a token");
        e.client.setState(original);
        std::printf("{\"runs\":%u,\"observe_p95_ms\":%.3f,\"select_to_list_p95_ms\":%.3f,"
            "\"chain\":\"努力学习方法\",\"manual\":\"努力明天\"}\n", runs, p95(times), p95(total));
        return 0;
    } catch (const std::exception &error) {
        std::fprintf(stderr, "prediction replay: %s\n", error.what());
        return 1;
    }
}
