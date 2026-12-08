// Build from the macos directory.
// xcrun clang++ -std=c++20 -O2 tools/bench/polyphone_replay.cpp src/macos/EngineClient.cpp -o build/polyphone_replay
// Run build/polyphone_replay SOCKET against a private cassotis-engine --serve
// with both dictionaries and --user-dictionary ''.
#include "../../src/macos/EngineClient.hpp"

#include <algorithm>
#include <cstdio>
#include <sstream>

using namespace cassotis;

struct Sample {
    const char *pinyin, *simplified, *traditional;
    uint8_t scheme = 0;
};

// Spaces separate clicks. A partial selection must preserve the remaining input.
constexpr uint8_t xiaohe = 2;
const Sample samples[] = {
    {"dan", "单", "單"}, {"shan", "单", "單"}, {"chan", "单", "單"},
    {"dandu", "单独", "單獨"}, {"shanxian", "单县", "單縣"}, {"chanyu", "单于", "單于"},
    {"shanxian", "单 县", "單 縣"}, {"daoheng", "道 行", "道 行"},
    {"chongqing", "重 庆", "重 慶"}, {"yinyue", "音 乐", "音 樂"},
    {"shandu", "单 独", "單 獨"}, {"chandu", "单 独", "單 獨"},
    {"danmantou", "单 馒头", "單 饅頭"}, {"shanmantou", "单 馒头", "單 饅頭"},
    {"chanmantou", "单 馒头", "單 饅頭"}, {"shan'mantou", "单 馒头", "單 饅頭"},
    {"chanye", "单 阏", "單 閼"}, {"yinhang", "银 行", "銀 行"},
    {"chongqing", "重庆", "重慶"}, {"yinyue", "音乐", "音樂"},
    {"cenci", "参 差", "參 差"}, {"xia", "厦", "廈"}, {"e", "哦", "哦"},
    {"hngmantou", "哼 馒头", "哼 饅頭"}, {"ngma", "嗯 马", "嗯 馬"},
    {"hng'mantou", "哼 馒头", "哼 饅頭"}, {"n'ma", "嗯 马", "嗯 馬"},
    {"zheima", "这 马", "這 馬"}, {"teima", "忒 马", "忒 馬"},
    // These characters can occur past the first 256 candidates in a short composition.
    {"yiqiu", "荑 球", "荑 球"}, {"yi'qiu", "荑 球", "荑 球"}, {"xima", "蹊 马", "蹊 馬"},
    {"duo'ma", "㤞 马", "㤞 馬"},
    {"ujxm", "单 县", "單 縣", xiaohe}, {"ijyu", "单于", "單于", xiaohe},
    {"vwma", "这 马", "這 馬", xiaohe}, {"yiqq", "荑 球", "荑 球", xiaohe},
};

void selectCandidate(EngineClient &client, Result &result, const std::string &word) {
    for (;;) {
        auto item = std::find_if(result.candidates.begin(), result.candidates.end(),
            [&](const Candidate &candidate) { return candidate.text == word; });
        if (item != result.candidates.end()) {
            // Click the original presentation after the outstanding model poll
            // has run in the helper but before the panel has received its reply.
            if (result.pending) client.sendPoll();
            result = client.candidateAction(result.candidateRevision, result.page,
                int32_t(item - result.candidates.begin()), false, result.query, *item);
            if (!result.handled) throw std::runtime_error("visible candidate click was lost: " + word);
            return;
        }
        int nextPage = result.page + 1;
        if (nextPage >= result.pages) throw std::runtime_error("missing candidate " + word);
        Key down;
        down.special = 14;  // Page Down
        result = client.key(down);
        if (result.page != nextPage) throw std::runtime_error("could not advance candidate page");
    }
}

int main(int argc, char **argv) {
    EngineClient client;
    if (argc != 2 || !client.connect(argv[1])) {
        std::fprintf(stderr, "Usage: polyphone_replay SOCKET (a running test helper)\n");
        return 2;
    }
    client.active(true);
    auto state = client.state();
    state.pageSize = 9;
    for (bool traditional : {false, true}) {
        state.dictionary = traditional;
        state.scheme = 0;
        client.setState(state);
        for (const Sample &sample : samples) {
            try {
                client.reset();
                client.surrounding("", 0);
                if (state.scheme != sample.scheme) {
                    state.scheme = sample.scheme;
                    client.setState(state);
                }
                Result result;
                for (char letter : std::string(sample.pinyin)) {
                    Key key;
                    key.text.assign(1, letter);
                    result = client.key(key);
                }
                std::istringstream selections(traditional ? sample.traditional : sample.simplified);
                std::string word, expected;
                while (selections >> word) {
                    expected += word;
                    selectCandidate(client, result, word);
                }
                if (result.commit != expected || !result.preedit.empty())
                    throw std::runtime_error("expected " + expected + ", committed " + result.commit);
            } catch (const std::exception &error) {
                std::fprintf(stderr, "%s %s: %s\n", traditional ? "tc" : "sc", sample.pinyin, error.what());
                return 1;
            }
        }
    }
    std::puts("Simplified and traditional polyphone selections passed.");
}
