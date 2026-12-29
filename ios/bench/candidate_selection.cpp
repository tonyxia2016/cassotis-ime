// Run against the mobile embedded engine built for macOS. Arguments are the
// keyboard's resource directory (including dict_sc.db) and an empty data directory.
/*
  From ios/, after building the macos engine and setting up resources:
    xcrun clang++ -std=c++17 -O2 -arch arm64 -mmacosx-version-min=11.0 -I../macos/src/embed \
      bench/candidate_selection.cpp client/EngineClient.cpp -Wl,-force_load,build/macos/libcassotis_core.a \
      -lsqlite3 -liconv -framework CoreML -framework Foundation -o build/candidate_selection
    mkdir -p build/selection-data && build/candidate_selection build/res build/selection-data
*/
#include "../client/EngineClient.hpp"
#include "cassotis_core.h"
#include <algorithm>
#include <cstdio>
#include <stdexcept>

using namespace cassotis;

struct Touch {
    uint64_t revision;
    int32_t page, slot;
    std::string query;
    Candidate word;
};

static Result type(EngineClient &client, const std::string &text) {
    Result result;
    for (char letter : text) {
        Key key;
        key.text.assign(1, letter);
        result = client.key(key);
    }
    return result;
}

static Touch findWord(EngineClient &client, const Result &display, const std::string &text) {
    for (int32_t page = display.page; page < display.pages; ++page) {
        auto words = display.candidates;
        if (page != display.page) {
            auto read = client.candidatePages(display.candidateRevision, page, 1);
            if (!read.handled || read.candidatePages.empty()) break;
            words = read.candidatePages.front().candidates;
        }
        auto item = std::find_if(words.begin(), words.end(),
            [&](const Candidate &word) { return word.text == text; });
        if (item != words.end())
            return {display.candidateRevision, page, int32_t(item - words.begin()), display.query, *item};
    }
    throw std::runtime_error("missing candidate " + text);
}

static Result release(EngineClient &client, const Touch &down) {
    return client.candidateAction(down.revision, down.page, down.slot, false, down.query, down.word);
}

static void check(bool passed, const char *message) {
    if (!passed) throw std::runtime_error(message);
}

int main(int argc, char **argv) {
    if (argc != 3) {
        std::fprintf(stderr, "Usage: candidate_selection RESOURCE_DIR DATA_DIR\n");
        return 2;
    }
    try {
        EngineClient client;
        std::string error;
        cassotis_core_set_option("char_lm_deferred", 1);
        if (!client.connect(std::string(argv[1]) + "/dict_sc.db", "", argv[1], argv[2], error))
            throw std::runtime_error(error);
        client.active(true);
        auto state = client.state();
        state.pageSize = 9;
        client.setState(state);
        const auto ambiguous = type(client, "yue");
        const auto balance = findWord(client, ambiguous, "余额");
        check(ambiguous.candidates.front().text == "月" && balance.page == 0 &&
              balance.word.comment.empty(), "yue must offer both the character and the whole word");
        if (ambiguous.pending) client.poll();
        auto selected = release(client, balance);
        check(selected.handled && selected.commit == "余额" && selected.preedit.empty(),
              "selecting the two-syllable word must consume the entire input");
        client.reset();
        const auto alternatives = type(client, "lian");
        const auto offshore = findWord(client, alternatives, "离岸");
        check(offshore.page > 0 && release(client, offshore).commit == "离岸",
              "additional split words must remain selectable on scrolled pages");
        client.reset();
        const auto display = type(client, "shanxian");
        const auto first = findWord(client, display, "单");
        check(first.page > display.page, "fixture did not exercise a scrolled page");
        if (display.pending) client.poll();
        auto partial = release(client, first);
        check(partial.handled && partial.preedit == "单xian", "scrolled tap lost after poll");

        const auto second = findWord(client, partial, "县");
        if (partial.pending) client.poll();
        auto committed = release(client, second);
        check(committed.handled && committed.preedit.empty() && committed.commit == "单县",
              "second tap lost after poll");
        check(!release(client, second).handled, "old tap committed twice");

        const auto retyped = type(client, "shanxian");
        check(!release(client, first).handled, "previous composition accepted a tap");
        auto unpublished = first;
        unpublished.revision = retyped.candidateRevision;
        check(!release(client, unpublished).handled, "unpublished scrolled row accepted a tap");
        std::puts("Mobile scrolled selection, rerank, duplicate and stale touch checks passed.");
    } catch (const std::exception &error) {
        std::fprintf(stderr, "%s\n", error.what());
        return 1;
    }
}
