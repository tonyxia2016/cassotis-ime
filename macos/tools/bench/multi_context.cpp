// Exercise two real connections to a disposable, model-ready helper.
#include "../../src/macos/EngineClient.hpp"
#include <chrono>
#include <cstdio>
#include <stdexcept>
#include <thread>
using namespace cassotis;
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;
static Result input(EngineClient& c, std::string text) {
    Result r;
    for (char ch : text) { Key k; k.text.assign(1,ch); r=c.key(k); }
    return r;
}
static void settle(EngineClient& a, Result& ra, EngineClient& b, Result& rb) {
    const auto until = Clock::now()+3s;
    while ((ra.pending || rb.pending) && Clock::now()<until) {
        for (auto [c,r] : {std::pair{&a,&ra},std::pair{&b,&rb}}) {
            if (!r->pending) continue;
            if (!c->pollOutstanding()) c->sendPoll();
            Result next;
            if (c->takePoll(next,3) && next.handled) *r=next;
        }
        std::this_thread::sleep_for(1ms);
    }
    if (ra.pending || rb.pending) throw std::runtime_error("poll never settled");
}
int main(int argc,char** argv) {
    EngineClient a,b;
    if(argc!=2 || !a.connect(argv[1]) || !b.connect(argv[1])) return 2;
    a.active(true); b.active(true);
    for(int i=0;i<50;++i) {
        a.reset(); b.reset();
        auto ra=input(a,"nuli");
        if(ra.pending) a.sendPoll();
        auto rb=input(b,"mingtian");
        if(rb.pending) b.sendPoll();
        // Reuse the same displayed query with a new input generation.
        Key erase; erase.special=1; a.key(erase); ra=input(a,"i");
        settle(a,ra,b,rb);
        Key space; space.special=5;
        if (a.key(space).commit!="努力" || b.key(space).commit!="明天") return 1;
    }
    std::puts("50 interleaved pairs settled and committed to the correct hosts");
}
